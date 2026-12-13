import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

/// Current modifier flags from seized external keyboards.
nonisolated(unsafe) private var currentModifierFlags: UInt64 = 0

nonisolated(unsafe) private var slotDispatcher = WindowSlotDispatcher()
nonisolated(unsafe) private var leftShiftDown = false
nonisolated(unsafe) private var rightShiftDown = false

/// Monitors and seizes external keyboard HID devices.
///
/// On macOS 26+, CGEventTap no longer receives events from external keyboards.
/// This module seizes external keyboards via IOKit HID, intercepts all input,
/// and re-injects key events as CGEvents unless consumed by a shortcut.
/// Built-in keyboards are left to the CGEventTap path in EventTap.swift.
enum KeyboardMonitor {
    private nonisolated(unsafe) static var manager: IOHIDManager?

    static func start() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceConnectedCallback, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, deviceRemovedCallback, nil)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        self.manager = manager
    }
}

// MARK: - Device Classification

private func isBuiltIn(_ device: IOHIDDevice) -> Bool {
    if let builtIn = IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber,
       builtIn.boolValue
    {
        return true
    }
    if let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String,
       transport == "SPI" || transport == "BuiltIn"
    {
        return true
    }
    return false
}

private func productName(_ device: IOHIDDevice) -> String {
    IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "unknown"
}

// MARK: - Device Connect/Disconnect Callbacks

private func deviceConnectedCallback(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ device: IOHIDDevice
) {
    let name = productName(device)

    if isBuiltIn(device) {
        fputs("Rift: built-in keyboard (\(name)), using CGEventTap path\n", stderr)
        HIDMapping.applyCapsLockToF18()
        return
    }

    // External keyboard: seize for exclusive access, then register input callback.
    // Only inject events from devices we successfully seize. If seizure fails
    // (e.g. duplicate HID interface for the same physical keyboard), skip it
    // to avoid double input.
    let seizeResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    if seizeResult == kIOReturnSuccess {
        IOHIDDeviceRegisterInputValueCallback(device, hidInputCallback, nil)
        fputs("Rift: seized external keyboard (\(name))\n", stderr)
    } else {
        fputs("Rift: skipping \(name) (could not seize, error \(seizeResult))\n", stderr)
    }
}

private func deviceRemovedCallback(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ device: IOHIDDevice
) {
    let name = productName(device)
    fputs("Rift: keyboard disconnected (\(name))\n", stderr)

    // Clear state to prevent stuck modifiers
    capsLock = CapsLockState()
    currentModifierFlags = 0
    leftShiftDown = false
    rightShiftDown = false
    slotDispatcher = WindowSlotDispatcher()
}

// MARK: - HID Input Callback

private func hidInputCallback(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ value: IOHIDValue
) {
    let element = IOHIDValueGetElement(value)
    let usagePage = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    let pressed = IOHIDValueGetIntegerValue(value) != 0

    // Only handle Keyboard/Keypad page (0x07)
    guard usagePage == 0x07 else { return }
    // Skip reserved/invalid usages and rollover sentinel
    guard usage >= 0x04 && usage <= 0xE7 else { return }

    // Some devices report F18 because hidutil has already remapped CapsLock.
    if usage == 0x39 || usage == 0x6D {
        if capsLock.update(pressed: pressed, escapeOnTap: escapeOnTap) {
            injectKey(keyCode: Constants.escKeyCode, keyDown: true)
            injectKey(keyCode: Constants.escKeyCode, keyDown: false)
        }
        return
    }

    capsLock.noteOtherKey()
    // Modifier keys (0xE0-0xE7)
    if let flag = HIDKeyTable.modifierFlag(forUsage: usage) {
        if usage == 0xE1 { leftShiftDown = pressed }
        if usage == 0xE5 { rightShiftDown = pressed }
        if pressed || (flag == .maskShift && (leftShiftDown || rightShiftDown)) {
            currentModifierFlags |= flag.rawValue
        } else {
            currentModifierFlags &= ~flag.rawValue
        }
        if let keyCode = HIDKeyTable.virtualKeyCode(forUsage: usage) {
            injectFlagsChanged(keyCode: keyCode)
        }
        return
    }

    if let keyCode = HIDKeyTable.virtualKeyCode(forUsage: usage) {
        let decision = slotDispatcher.route(
            keyCode: keyCode, isKeyDown: pressed, isAutorepeat: false,
            isCapsLockDown: capsLock.isDown, isPhysicalShiftDown: leftShiftDown || rightShiftDown
        )
        if decision.consume() { return }
        injectKey(keyCode: keyCode, keyDown: pressed)
    }
}

// MARK: - CGEvent Injection

private func injectKey(keyCode: UInt16, keyDown: Bool) {
    let src = CGEventSource(stateID: .hidSystemState)
    guard let event = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: keyDown) else { return }

    event.flags = CGEventFlags(rawValue: currentModifierFlags)

    // Tag so EventTap's callback skips this event
    event.setIntegerValueField(Constants.injectedEventField, value: Constants.injectedEventMarker)
    event.post(tap: .cghidEventTap)
}

private func injectFlagsChanged(keyCode: UInt16) {
    let src = CGEventSource(stateID: .hidSystemState)
    guard let event = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) else { return }
    event.type = .flagsChanged

    event.flags = CGEventFlags(rawValue: currentModifierFlags)

    event.setIntegerValueField(Constants.injectedEventField, value: Constants.injectedEventMarker)
    event.post(tap: .cghidEventTap)
}
