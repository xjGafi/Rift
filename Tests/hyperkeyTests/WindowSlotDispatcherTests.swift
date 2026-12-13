import CoreGraphics
import XCTest
@testable import Rift

final class WindowSlotDispatcherTests: XCTestCase {
    private var dispatcher = WindowSlotDispatcher()

    private func route(
        _ code: CGKeyCode, down: Bool = true, repeating: Bool = false,
        caps: Bool = true, shift: Bool = false
    ) -> WindowSlotDispatcher.Decision {
        dispatcher.route(
            keyCode: code, isKeyDown: down, isAutorepeat: repeating,
            isCapsLockDown: caps, isPhysicalShiftDown: shift
        )
    }

    func testNumberRowWithAndWithoutPhysicalShift() {
        let codes: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, code) in codes.enumerated() {
            XCTAssertEqual(route(code), .focus(index + 1))
            XCTAssertEqual(route(code, down: false), .swallow)
            XCTAssertEqual(route(code, shift: true), .bind(index + 1))
            XCTAssertEqual(route(code, down: false), .swallow)
        }
    }

    func testRepeatsAndDuplicateHIDDownsDoNotRetrigger() {
        XCTAssertEqual(route(18), .focus(1))
        XCTAssertEqual(route(18, repeating: true, shift: true), .swallow)
        XCTAssertEqual(route(18, shift: true), .swallow)
        XCTAssertEqual(route(18, repeating: true, caps: false), .swallow)
        XCTAssertEqual(route(18, down: false, caps: false), .swallow)
        XCTAssertEqual(route(18), .focus(1))
    }

    func testReleasingCapsFirstPreservesEachPendingReleaseOnce() {
        XCTAssertEqual(route(19, shift: true), .bind(2))
        XCTAssertEqual(route(20), .focus(3))
        for code: CGKeyCode in [20, 19] {
            XCTAssertEqual(route(code, down: false, caps: false), .swallow)
            XCTAssertEqual(route(code, down: false, caps: false), .pass)
        }
    }

    func testDigitHeldBeforeCapsKeepsItsRelease() {
        XCTAssertEqual(route(18, caps: false, shift: true), .pass)
        XCTAssertEqual(route(18, repeating: true), .swallow)
        XCTAssertEqual(route(18, down: false), .pass)
    }

    func testZeroIsLastAndUsesOnlyTheNumberRow() {
        XCTAssertEqual(WindowSlotDispatcher.slotOrder, [1, 2, 3, 4, 5, 6, 7, 8, 9, 0])
        XCTAssertEqual(HIDKeyTable.virtualKeyCode(forUsage: 0x27), 29)
        XCTAssertEqual(route(29, caps: false), .pass)
        XCTAssertEqual(route(29, down: false, caps: false), .pass)
        XCTAssertEqual(route(29, shift: true), .bind(0))
        XCTAssertEqual(route(29, repeating: true), .swallow)
        XCTAssertEqual(route(29, down: false, caps: false), .swallow)
        XCTAssertEqual(route(29), .focus(0))
        XCTAssertEqual(route(29, down: false), .swallow)
    }

    func testLettersAndKeypadPassThrough() {
        for code: CGKeyCode in [0, 82, 83] {
            XCTAssertEqual(route(code, shift: true), .pass)
            XCTAssertEqual(route(code, repeating: true), .pass)
            XCTAssertEqual(route(code, down: false), .pass)
        }
    }
}

final class CapsLockStateTests: XCTestCase {
    func testEscapeRequiresSingleUnusedPressAndEnabledOption() {
        var state = CapsLockState()
        XCTAssertFalse(state.update(pressed: false, escapeOnTap: true))
        XCTAssertFalse(state.update(pressed: true, escapeOnTap: true))
        XCTAssertTrue(state.isDown)
        XCTAssertTrue(state.update(pressed: false, escapeOnTap: true))
        XCTAssertFalse(state.isDown)
        XCTAssertFalse(state.update(pressed: false, escapeOnTap: true))
        XCTAssertFalse(state.update(pressed: true, escapeOnTap: false))
        XCTAssertFalse(state.update(pressed: false, escapeOnTap: false))
    }

    func testRepeatedCapsDownDoesNotForgetCombination() {
        var state = CapsLockState()
        XCTAssertFalse(state.update(pressed: true, escapeOnTap: true))
        state.noteOtherKey()
        XCTAssertFalse(state.update(pressed: true, escapeOnTap: true))
        XCTAssertFalse(state.update(pressed: false, escapeOnTap: true))
        XCTAssertFalse(state.update(pressed: true, escapeOnTap: true))
        XCTAssertTrue(state.update(pressed: false, escapeOnTap: true))
    }
}
