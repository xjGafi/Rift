import AppKit
import ApplicationServices
import Foundation

@main
struct RiftApp {
    static func main() {
        // Handle --uninstall flag
        if CommandLine.arguments.contains("--uninstall") {
            HIDMapping.clearMapping()
            fputs("Rift: CapsLock mapping cleared.\n", stderr)
            return
        }

        // Handle --version flag
        if CommandLine.arguments.contains("--version") {
            print("Rift \(Constants.version)")
            return
        }

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Constants.bundleID)
        guard !running.contains(where: { $0.processIdentifier != getpid() }) else { return }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = AppDelegate()
        app.delegate = delegate

        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var warningMenuItem: NSMenuItem!
    private var hidMappingOK = false
    private var monitoring = false
    private var permissionTask: Task<Void, Never>?
    private var signals: [DispatchSourceSignal] = []
    private var slotItems: [NSMenuItem] = []
    private let escapeKey = "escapeOnTap"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: escapeKey) == nil {
            for domain in ["local.capstab.CapsTab", "com.feedthejim.hyperkey"] {
                if let saved = defaults.persistentDomain(forName: domain)?[escapeKey] as? Bool {
                    defaults.set(saved, forKey: escapeKey)
                    break
                }
            }
        }
        let savedEscape = defaults.bool(forKey: escapeKey)
        escapeOnTap = savedEscape
        WindowBinder.shared.onHUD = { HUDOverlay.shared.show($0) }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.toolTip = "Rift v\(Constants.version)"
            let icon = Bundle.main.image(forResource: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "capslock.fill", accessibilityDescription: "Rift")
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = true
            icon?.accessibilityDescription = "Rift"
            button.image = icon
        }

        let menu = NSMenu()
        menu.delegate = self
        // Keep empty slots disabled even though they share the focus action.
        menu.autoenablesItems = false
        for slot in WindowSlotDispatcher.slotOrder {
            let item = NSMenuItem(title: "\(slot): (空)", action: #selector(focusSlot(_:)), keyEquivalent: "")
            item.target = self
            item.tag = slot
            item.isEnabled = false
            slotItems.append(item)
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let clearItem = NSMenuItem(title: "清空所有绑定", action: #selector(clearSlots(_:)), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)
        menu.addItem(.separator())

        // CapsLock -> Escape toggle
        let escapeItem = NSMenuItem(
            title: "单按 CapsLock 触发 Esc",
            action: #selector(toggleEscape(_:)),
            keyEquivalent: ""
        )
        escapeItem.target = self
        escapeItem.state = savedEscape ? .on : .off
        menu.addItem(escapeItem)

        // Launch at Login toggle
        let launchItem = NSMenuItem(
            title: "开机自启",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = isLaunchAgentInstalled() ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(NSMenuItem.separator())

        // Warning (hidden unless something is wrong)
        warningMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        warningMenuItem.target = self
        warningMenuItem.action = #selector(resolveWarning(_:))
        warningMenuItem.isHidden = true
        menu.addItem(warningMenuItem)

        // Quit
        let quitItem = NSMenuItem(
            title: "退出",
            action: #selector(quitApp(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
        permissionTask = Task { @MainActor in
            Accessibility.promptIfNeeded()
            while !Task.isCancelled && !monitoring {
                startIfTrusted()
                if !monitoring { try? await Task.sleep(for: .seconds(1)) }
            }
        }
    }

    private func startIfTrusted() {
        guard !monitoring, AXIsProcessTrusted(), EventTap.start() else { return }
        monitoring = true
        hidMappingOK = HIDMapping.applyCapsLockToF18()
        KeyboardMonitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTask?.cancel()
        if monitoring { HIDMapping.clearMapping() }
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        let slots = WindowBinder.shared.slots
        for item in slotItems {
            let slot = item.tag
            guard let window = slots[slot] else {
                item.title = "\(slot): (空)"
                item.isEnabled = false
                continue
            }
            item.title = "\(slot): \(window.appName)"
            item.isEnabled = true
        }

        let trusted = AXIsProcessTrusted()
        warningMenuItem.isHidden = trusted && monitoring && hidMappingOK
        warningMenuItem.title = !trusted ? "请开启辅助功能权限" :
            (monitoring ? "重试 CapsLock 映射" : "重试键盘监听")
    }

    // MARK: - Actions

    @objc private func didWake(_ notification: Notification) {
        guard monitoring, AXIsProcessTrusted() else { return }
        hidMappingOK = HIDMapping.applyCapsLockToF18()
    }

    @objc private func resolveWarning(_ sender: NSMenuItem) {
        if !AXIsProcessTrusted() {
            Accessibility.openSettings()
        } else if !monitoring {
            startIfTrusted()
        } else {
            hidMappingOK = HIDMapping.applyCapsLockToF18()
        }
    }

    @objc private func focusSlot(_ sender: NSMenuItem) {
        WindowBinder.shared.focus(slot: sender.tag)
    }

    @objc private func clearSlots(_ sender: NSMenuItem) {
        WindowBinder.shared.clearAll()
    }

    @objc private func toggleEscape(_ sender: NSMenuItem) {
        let newValue = sender.state != .on
        escapeOnTap = newValue
        sender.state = newValue ? .on : .off
        UserDefaults.standard.set(newValue, forKey: escapeKey)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let plistName = "\(Constants.bundleID).plist"
        let launchAgentsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents")
        let plistPath = launchAgentsDir.appendingPathComponent(plistName)
        let uid = getuid()

        if sender.state == .on {
            // Unload
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["bootout", "gui/\(uid)/\(Constants.bundleID)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()

            try? FileManager.default.removeItem(at: plistPath)
            sender.state = .off
        } else {
            // Install and load
            try? FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)

            let execPath = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
            let plistContent = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
              "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>\(Constants.bundleID)</string>
                <key>ProgramArguments</key>
                <array>
                    <string>\(execPath)</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <dict>
                    <key>SuccessfulExit</key>
                    <false/>
                    <key>Crashed</key>
                    <true/>
                </dict>
                <key>ProcessType</key>
                <string>Interactive</string>
                <key>StandardOutPath</key>
                <string>/tmp/Rift.out.log</string>
                <key>StandardErrorPath</key>
                <string>/tmp/Rift.err.log</string>
                <key>LimitLoadToSessionType</key>
                <string>Aqua</string>
            </dict>
            </plist>
            """

            do {
                try plistContent.write(to: plistPath, atomically: true, encoding: .utf8)
            } catch {
                fputs("Rift: failed to write LaunchAgent plist: \(error)\n", stderr)
                return
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["bootstrap", "gui/\(uid)", plistPath.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    sender.state = .on
                } else {
                    fputs("Rift: launchctl bootstrap failed (status \(process.terminationStatus))\n", stderr)
                }
            } catch {
                fputs("Rift: failed to run launchctl: \(error)\n", stderr)
            }
        }
    }

    @objc private func quitApp(_ sender: NSMenuItem) {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Helpers

    private func isLaunchAgentInstalled() -> Bool {
        let plistPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Constants.bundleID).plist")
        return FileManager.default.fileExists(atPath: plistPath.path)
    }
}
