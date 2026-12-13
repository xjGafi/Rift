// Both keyboard callbacks run on the main run loop.
nonisolated(unsafe) var capsLock = CapsLockState()
nonisolated(unsafe) var escapeOnTap = false

struct CapsLockState {
    private(set) var isDown = false
    private var usedAsModifier = false

    /// Returns true only on release of an unused CapsLock press with Escape enabled.
    mutating func update(pressed: Bool, escapeOnTap: Bool) -> Bool {
        guard pressed != isDown else { return false }
        let sendEscape = !pressed && !usedAsModifier && escapeOnTap
        isDown = pressed
        usedAsModifier = false
        return sendEscape
    }

    mutating func noteOtherKey() {
        if isDown { usedAsModifier = true }
    }
}
