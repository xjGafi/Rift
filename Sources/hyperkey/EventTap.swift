import CoreGraphics
import Foundation

nonisolated(unsafe) private var eventTapPort: CFMachPort?
nonisolated(unsafe) private var slotDispatcher = WindowSlotDispatcher()

enum EventTap {
    /// Create and start the CGEventTap. Call on the main thread.
    /// The tap runs via the main CFRunLoop (driven by NSApplication).
    static func start() -> Bool {
        if eventTapPort != nil { return true }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Constants.eventMask,
            callback: eventTapCallback,
            userInfo: nil
        ) else {
            fputs("Rift: failed to create event tap. Check accessibility permissions.\n", stderr)
            return false
        }

        eventTapPort = tap

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        return true
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {

    // Re-enable tap if system disabled it (happens under heavy load)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let port = eventTapPort {
            CGEvent.tapEnable(tap: port, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }

    // Skip events injected by the HID seizure path (avoid feedback loops)
    if event.getIntegerValueField(Constants.injectedEventField) == Constants.injectedEventMarker {
        return Unmanaged.passUnretained(event)
    }

    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

    // hidutil maps CapsLock to F18. Keep flagsChanged as a fallback.
    if keyCode == Constants.f18KeyCode && (type == .keyDown || type == .keyUp) {
        handleCapsLock(pressed: type == .keyDown)
        return nil
    }
    if type == .flagsChanged && keyCode == Constants.capsLockKeyCode {
        handleCapsLock(pressed: event.flags.contains(Constants.capsLockFlag))
        return nil
    }

    capsLock.noteOtherKey()
    if type == .keyDown || type == .keyUp {
        let decision = slotDispatcher.route(
            keyCode: CGKeyCode(truncatingIfNeeded: keyCode), isKeyDown: type == .keyDown,
            isAutorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            isCapsLockDown: capsLock.isDown, isPhysicalShiftDown: event.flags.contains(.maskShift)
        )
        if decision.consume() { return nil }
    }

    return Unmanaged.passUnretained(event)
}

private func handleCapsLock(pressed: Bool) {
    guard capsLock.update(pressed: pressed, escapeOnTap: escapeOnTap) else { return }
    let src = CGEventSource(stateID: .hidSystemState)
    if let down = CGEvent(keyboardEventSource: src, virtualKey: Constants.escKeyCode, keyDown: true),
       let up = CGEvent(keyboardEventSource: src, virtualKey: Constants.escKeyCode, keyDown: false) {
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
