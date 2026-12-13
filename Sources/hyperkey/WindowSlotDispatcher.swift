import CoreGraphics
import Dispatch

struct WindowSlotDispatcher {
    enum Decision: Equatable, Sendable {
        case pass, swallow, bind(Int), focus(Int)
    }

    // Keep menu order and keyboard routing aligned with the physical number row.
    private static let numberRow: [(code: CGKeyCode, slot: Int)] = [
        (18, 1), (19, 2), (20, 3), (21, 4), (23, 5),
        (22, 6), (26, 7), (28, 8), (25, 9), (29, 0)
    ]
    static let slotOrder = numberRow.map { $0.slot }
    private static let slots = Dictionary(uniqueKeysWithValues: numberRow.map { ($0.code, $0.slot) })
    private var swallowedKeyCodes: Set<CGKeyCode> = []

    mutating func route(
        keyCode: CGKeyCode, isKeyDown: Bool, isAutorepeat: Bool,
        isCapsLockDown: Bool, isPhysicalShiftDown: Bool
    ) -> Decision {
        guard let slot = Self.slots[keyCode] else { return .pass }
        if !isKeyDown {
            return swallowedKeyCodes.remove(keyCode) == nil ? .pass : .swallow
        }
        // HID may deliver duplicate downs without an autorepeat flag.
        if swallowedKeyCodes.contains(keyCode) { return .swallow }
        guard isCapsLockDown else { return .pass }
        // A repeat alone does not own the corresponding key-up.
        guard !isAutorepeat else { return .swallow }
        swallowedKeyCodes.insert(keyCode)
        return isPhysicalShiftDown ? .bind(slot) : .focus(slot)
    }
}

extension WindowSlotDispatcher.Decision {
    /// Called on the main run loop. Defer all AX work until after the callback.
    func consume() -> Bool {
        switch self {
        case .pass: return false
        case .swallow: break
        case .bind(let slot):
            DispatchQueue.main.async { WindowBinder.shared.bind(slot: slot) }
        case .focus(let slot):
            DispatchQueue.main.async { WindowBinder.shared.focus(slot: slot) }
        }
        return true
    }
}
