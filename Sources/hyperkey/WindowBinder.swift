import AppKit
import ApplicationServices
import Darwin
import CryptoKit

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
        return nil
    }
    return value
}

struct BoundWindow {
    let pid: pid_t
    let axElement: AXUIElement
    let windowID: CGWindowID?
    let bundleID: String?
    let bundleURL: URL?
    let appName: String
    let title: String

    @MainActor
    fileprivate var liveApplication: NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == bundleID,
              attribute(axElement, kAXRoleAttribute) != nil else { return nil }
        return app
    }

    fileprivate func matches(_ other: BoundWindow) -> Bool {
        guard pid == other.pid else { return false }
        if let windowID, let otherID = other.windowID { return windowID == otherID }
        return CFEqual(axElement, other.axElement)
    }
}

// AX elements are process-local. Store only the app and hints for finding its window.
struct SavedBinding: Codable {
    let bundleID: String?
    let bundleURL: URL?
    let appName: String
    let windowID: CGWindowID?
    let launchDate: Date?
    private let titleDigest: Data?

    init(_ window: BoundWindow, launchDate: Date?) {
        bundleID = window.bundleID
        bundleURL = window.bundleURL
        appName = window.appName
        windowID = window.windowID
        self.launchDate = launchDate
        titleDigest = Self.digest(window.title)
    }

    private static func digest(_ title: String) -> Data? {
        title.isEmpty ? nil : Data(SHA256.hash(data: Data(title.utf8)))
    }

    func match(in windows: [BoundWindow], launchedAt date: Date?) -> BoundWindow? {
        // Window IDs can be reused after logout or an application relaunch.
        if let launchDate, launchDate == date, let windowID,
           let exact = windows.first(where: { $0.windowID == windowID }) {
            return exact
        }
        guard let titleDigest else { return nil }
        let matches = windows.filter { Self.digest($0.title) == titleDigest }
        return matches.count == 1 ? matches.first : nil
    }
}

@MainActor
final class WindowBinder {
    static let shared = WindowBinder(defaults: .standard)
    private static let storageKey = "windowBindings.v1"

    enum HUDEvent: Equatable {
        case bound(slot: Int, appName: String)
        case launched(slot: Int, appName: String)
        case empty(slot: Int)
        case openFailed(slot: Int, appName: String)
    }

    var onHUD: ((HUDEvent) -> Void)?
    private(set) var slots: [Int: SavedBinding] = [:]
    private var liveWindows: [Int: BoundWindow] = [:]
    private let defaults: UserDefaults?
    private var lastWindow: BoundWindow?

    private(set) var pending: [Int: Task<Void, Never>] = [:]
    private let focusedWindow: @MainActor () -> BoundWindow?
    typealias Reopen = @MainActor (SavedBinding, @MainActor () -> Void) async -> BoundWindow?
    private let reopen: Reopen

    init(
        defaults: UserDefaults? = nil,
        focusedWindow: @escaping @MainActor () -> BoundWindow? = {
            NSWorkspace.shared.frontmostApplication.flatMap { WindowBinder.snapshot(of: $0) }
        },
        reopen: @escaping Reopen = WindowBinder.openApplication
    ) {
        self.focusedWindow = focusedWindow
        self.reopen = reopen
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([Int: SavedBinding].self, from: data) {
            slots = saved.filter { WindowSlotDispatcher.slotOrder.contains($0.key) }
        }
    }

    private func remember(_ window: BoundWindow, slot: Int) {
        liveWindows[slot] = window
        let date = NSRunningApplication(processIdentifier: window.pid)?.launchDate
        slots[slot] = SavedBinding(window, launchDate: date)
        if let defaults, let data = try? JSONEncoder().encode(slots) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    func clearAll() {
        for request in pending.values { request.cancel() }
        pending.removeAll()
        slots.removeAll()
        liveWindows.removeAll()
        defaults?.removeObject(forKey: Self.storageKey)
        lastWindow = nil
    }

    func bind(slot: Int) {
        guard WindowSlotDispatcher.slotOrder.contains(slot), let window = focusedWindow() else { return }
        pending.removeValue(forKey: slot)?.cancel()
        remember(window, slot: slot)
        onHUD?(.bound(slot: slot, appName: window.appName))
    }

    func focus(slot: Int) {
        guard let saved = slots[slot] else {
            onHUD?(.empty(slot: slot))
            return
        }
        guard pending[slot] == nil else { return }
        let current = focusedWindow()
        let cached = liveWindows[slot]
        let owner = cached?.liveApplication
        let restored = owner == nil ? Self.findWindow(saved) : nil
        guard let bound = restored ?? cached, let owner = owner ?? restored?.liveApplication else {
            // Keep the slot even if the application cannot open a window yet.
            pending[slot] = Task { @MainActor [weak self, reopen] in
                guard !Task.isCancelled else { return }
                let replacement = await reopen(saved) {
                    guard !Task.isCancelled else { return }
                    self?.onHUD?(.launched(slot: slot, appName: saved.appName))
                }
                guard !Task.isCancelled, let self else { return }
                pending[slot] = nil
                guard let replacement else {
                    onHUD?(.openFailed(slot: slot, appName: saved.appName))
                    return
                }
                remember(replacement, slot: slot)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == replacement.pid {
                    lastWindow = current
                }
            }
            return
        }

        if restored != nil { remember(bound, slot: slot) }
        let target: BoundWindow
        let app: NSRunningApplication
        if let current, current.matches(bound) {
            guard let previous = lastWindow, !previous.matches(current),
                  let previousApp = previous.liveApplication else {
                AXUIElementSetAttributeValue(current.axElement, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                return
            }
            target = previous
            app = previousApp
        } else {
            target = bound
            app = owner
        }

        lastWindow = current
        Self.activate(target, app: app)
    }

    private static func activate(_ target: BoundWindow, app: NSRunningApplication) {
        let element = target.axElement
        if attribute(element, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        if #available(macOS 14, *) {
            app.activate(options: [])
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        if let id = target.windowID {
            SpaceFocus.shared?.activate(pid: target.pid, windowID: id)
        }
    }

    private static func findWindow(_ saved: SavedBinding) -> BoundWindow? {
        guard let id = saved.bundleID else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
        for app in apps where !app.isTerminated {
            if let match = matchingWindow(saved, in: app) { return match }
        }
        return nil
    }

    private static func matchingWindow(_ saved: SavedBinding, in app: NSRunningApplication) -> BoundWindow? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return saved.match(in: windows.map { snapshot(of: app, element: $0) }, launchedAt: app.launchDate)
    }

    private static func openApplication(
        _ bound: SavedBinding, onLaunch: @MainActor () -> Void
    ) async -> BoundWindow? {
        let workspace = NSWorkspace.shared
        let original = bound.bundleURL.flatMap { url -> URL? in
            guard let bundle = Bundle(url: url), bundle.bundleIdentifier == bound.bundleID,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
        guard let url = original ?? bound.bundleID.flatMap({ workspace.urlForApplication(withBundleIdentifier: $0) })
        else { return nil }

        // Launch Services also sends a reopen request to a running app with no windows.
        let runningPIDs = Set(workspace.runningApplications.map { $0.processIdentifier })
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        guard let app = try? await workspace.openApplication(at: url, configuration: config),
              app.bundleIdentifier == bound.bundleID else { return nil }

        if !runningPIDs.contains(app.processIdentifier) { onLaunch() }

        // Launch completion can precede creation of the first AX window.
        for _ in 0..<50 {
            guard !Task.isCancelled, !app.isTerminated else { return nil }
            if let preferred = matchingWindow(bound, in: app) {
                activate(preferred, app: app)
                return preferred
            }
            if let window = snapshot(of: app) { return window }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
        }
        return nil
    }

    private static func snapshot(of app: NSRunningApplication) -> BoundWindow? {
        guard !app.isTerminated else { return nil }
        let pid = app.processIdentifier
        guard let value = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return snapshot(of: app, element: value as! AXUIElement)
    }

    private static func snapshot(of app: NSRunningApplication, element: AXUIElement) -> BoundWindow {
        BoundWindow(
            pid: app.processIdentifier, axElement: element, windowID: SpaceFocus.shared?.windowID(element),
            bundleID: app.bundleIdentifier, bundleURL: app.bundleURL,
            appName: app.localizedName ?? app.bundleIdentifier ?? "",
            title: attribute(element, kAXTitleAttribute) as? String ?? ""
        )
    }
}

// Resolve the entire optional path once. Keep the frameworks loaded while using their symbols.
@MainActor
private final class SpaceFocus {
    static let shared = SpaceFocus()

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias GetProcess = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias Post = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private let getWindow: GetWindow
    private let getProcess: GetProcess
    private let setFront: SetFront
    private let post: Post

    private init?() {
        guard let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let window = dlsym(services, "_AXUIElementGetWindow"),
              let process = dlsym(services, "GetProcessForPID"),
              let front = dlsym(sky, "_SLPSSetFrontProcessWithOptions"),
              let record = dlsym(sky, "SLPSPostEventRecordTo") else { return nil }
        getWindow = unsafeBitCast(window, to: GetWindow.self)
        getProcess = unsafeBitCast(process, to: GetProcess.self)
        setFront = unsafeBitCast(front, to: SetFront.self)
        post = unsafeBitCast(record, to: Post.self)
    }

    func windowID(_ element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    func activate(pid: pid_t, windowID: CGWindowID) {
        var process = ProcessSerialNumber()
        guard getProcess(pid, &process) == 0,
              setFront(&process, windowID, 0x200) == .success else { return }

        // SkyLight make-key record. Use off-screen coordinates for both halves
        // of the activation pair (see yabai, window_manager_make_key_window).
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[4] = 0xf8
        record[0x3a] = 0x10
        record.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: windowID, toByteOffset: 0x3c, as: CGWindowID.self)
            for offset in stride(from: 0x14, through: 0x2c, by: 8) {
                bytes.storeBytes(of: UInt32(0xc12e8480), toByteOffset: offset, as: UInt32.self)
            }
        }
        for kind: UInt8 in [1, 2] {
            record[8] = kind
            _ = post(&process, &record)
        }
    }
}
