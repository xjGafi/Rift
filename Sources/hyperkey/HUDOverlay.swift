import AppKit

@MainActor
final class HUDOverlay {
    static let shared = HUDOverlay()

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false
    )
    private let background = NSVisualEffectView()
    private let badge = NSView()
    private let number = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private var dismissal: Task<Void, Error>?

    private init() {
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none

        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        panel.contentView = background

        badge.wantsLayer = true
        badge.layer?.cornerRadius = 6
        background.addSubview(badge)
        number.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        number.alignment = .center
        badge.addSubview(number)

        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.usesSingleLineMode = true
        label.alignment = .center
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingMiddle
        background.addSubview(label)
    }

    func show(_ event: WindowBinder.HUDEvent) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return }

        dismissal?.cancel()
        let slot: Int
        switch event {
        case .bound(let index, let appName):
            slot = index
            label.stringValue = "\(appName) 已绑定"
        case .launched(let index, let appName):
            slot = index
            label.stringValue = "\(appName) 启动"
        case .empty(let index):
            slot = index
            label.stringValue = "未绑定"
        case .openFailed(let index, let appName):
            slot = index
            label.stringValue = "\(appName) 窗口打开失败"
        }
        number.stringValue = String(slot)

        let area = screen.visibleFrame
        let height: CGFloat = 42
        let badgeSize: CGFloat = 24
        let labelX: CGFloat = 9 + badgeSize + 8
        // Allow for the text cell's insets and fractional glyph advances.
        let textWidth = ceil(max(label.attributedStringValue.size().width, label.intrinsicContentSize.width)) + 8
        let width = min(labelX + textWidth + 12, 360, area.width * 0.9)
        panel.setFrame(NSRect(
            x: round(area.midX - width / 2), y: round(area.minY + area.height * 0.25 - height / 2),
            width: width, height: height
        ), display: false)
        badge.frame = NSRect(x: 9, y: 9, width: badgeSize, height: badgeSize)
        background.effectiveAppearance.performAsCurrentDrawingAppearance {
            badge.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
        }
        let numberHeight = ceil(number.intrinsicContentSize.height)
        number.frame = NSRect(x: 0, y: round((badgeSize - numberHeight) / 2), width: badgeSize, height: numberHeight)
        let textHeight = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: labelX, y: round((height - textHeight) / 2),
                             width: width - labelX - 12, height: textHeight)
        // Mask the behind-window blur as well as the visible background.
        background.maskImage = NSImage(size: panel.frame.size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
            return true
        }
        panel.invalidateShadow()
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        // Keep the delay and fade in one cancellable task so a stale fade cannot hide a new HUD.
        dismissal = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(800))
            for step in 1...10 {
                try await Task.sleep(for: .milliseconds(16))
                try Task.checkCancellation()
                panel.alphaValue = 1 - CGFloat(step) / 10
            }
            panel.orderOut(nil)
        }
    }
}
