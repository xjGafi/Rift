import AppKit
import ApplicationServices
import XCTest
@testable import Rift

@MainActor
final class WindowBinderTests: XCTestCase {
    private func window(_ name: String, id: CGWindowID? = nil, title: String = "") -> BoundWindow {
        BoundWindow(pid: -1, axElement: AXUIElementCreateSystemWide(), windowID: id,
                    bundleID: "test." + name, bundleURL: nil, appName: name, title: title)
    }

    func testPersistenceAcrossRestartsAndClear() async throws {
        let suite = "RiftTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var current = window("Example", id: 7, title: "Private window")
        let first = WindowBinder(defaults: defaults, focusedWindow: { current })
        for slot in WindowSlotDispatcher.slotOrder { first.bind(slot: slot) }
        current = window("Other", id: 9)
        first.bind(slot: 0)

        var attempts = 0
        let second = WindowBinder(defaults: defaults, focusedWindow: { nil }, reopen: { _, _ in
            attempts += 1
            return nil
        })
        XCTAssertEqual(second.slots.count, 10)
        XCTAssertEqual(second.slots[0]?.appName, "Other")
        XCTAssertEqual(second.slots[1]?.windowID, 7)
        XCTAssertEqual(attempts, 0)
        let encoded = try JSONEncoder().encode(second.slots)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("Private window"))
        second.focus(slot: 0)
        await second.pending[0]?.value
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(WindowBinder(defaults: defaults).slots[0]?.appName, "Other")
        second.clearAll()
        XCTAssertTrue(WindowBinder(defaults: defaults).slots.isEmpty)
    }

    func testWindowIDOnlyMatchesSameLaunchAndTitleMustBeUnique() async {
        let date = Date()
        let original = window("Editor", id: 2, title: "Document")
        let saved = SavedBinding(original, launchDate: date)
        let renamed = window("Editor", id: 2, title: "Other")
        let restored = window("Editor", id: 5, title: "Document")
        let candidates = [renamed, restored]
        XCTAssertEqual(saved.match(in: candidates, launchedAt: date)?.windowID, 2)
        XCTAssertEqual(saved.match(in: candidates, launchedAt: date.addingTimeInterval(10))?.windowID, 5)
        XCTAssertNil(saved.match(in: [original, restored], launchedAt: nil))
        XCTAssertNil(saved.match(in: [renamed], launchedAt: nil))
    }

    func testZeroBindsAndClearsLikeOtherSlots() async {
        let target = window("Example")
        let binder = WindowBinder(focusedWindow: { target })
        binder.bind(slot: 0)
        binder.bind(slot: 10)
        XCTAssertEqual(binder.slots[0]?.appName, "Example")
        XCTAssertNil(binder.slots[10])
        binder.clearAll()
        XCTAssertNil(binder.slots[0])
    }

    func testClosedWindowRetriesAndReattaches() async {
        let old = window("agy")
        let new = window("agy", id: 44)
        var attempts = 0
        let binder = WindowBinder(focusedWindow: { old }, reopen: { bound, _ in
            XCTAssertEqual(bound.bundleID, "test.agy")
            attempts += 1
            return attempts == 1 ? nil : new
        })
        binder.bind(slot: 2)
        binder.focus(slot: 2)
        binder.focus(slot: 2)
        await binder.pending[2]?.value
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(binder.slots[2]?.appName, "agy")
        binder.focus(slot: 2)
        await binder.pending[2]?.value
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(binder.slots[2]?.windowID, 44)
    }

    func testOnlyNewLaunchShowsLaunchHUD() async {
        let target = window("Safari")
        var events: [WindowBinder.HUDEvent] = []
        var running = false
        let binder = WindowBinder(focusedWindow: { target }, reopen: { _, onLaunch in
            if !running { onLaunch() }
            running = true
            return target
        })
        binder.onHUD = { events.append($0) }
        binder.bind(slot: 1)
        for _ in 0..<2 {
            binder.focus(slot: 1)
            await binder.pending[1]?.value
        }
        XCTAssertEqual(events, [.bound(slot: 1, appName: "Safari"), .launched(slot: 1, appName: "Safari")])
    }

    func testClearAndRebindCancelPendingLaunch() async {
        let old = window("agy")
        var current = old
        let binder = WindowBinder(focusedWindow: { current }, reopen: { _, _ in
            await Task.yield()
            return old
        })
        binder.bind(slot: 2)
        binder.bind(slot: 3)
        binder.focus(slot: 2)
        binder.focus(slot: 3)
        let requests = Array(binder.pending.values)
        binder.clearAll()
        current = window("other")
        binder.bind(slot: 2)
        for request in requests { await request.value }
        XCTAssertEqual(binder.slots[2]?.appName, "other")
        XCTAssertNil(binder.slots[3])
    }
}
