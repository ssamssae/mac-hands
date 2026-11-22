import Foundation
import MacHandsCore
import XCTest

final class BackgroundInputTests: XCTestCase {
    // Review I2: one printable key per call must not spell a password.
    func testPrintableKeysAreTyping() throws {
        for combo in ["a", "shift+a", "7", "space", "option+e"] {
            XCTAssertTrue(isPrintableKey(try parseKeyCombo(combo)), combo)
        }
        for combo in ["return", "tab", "escape", "left", "cmd+a", "ctrl+a", "f5", "delete"] {
            XCTAssertFalse(isPrintableKey(try parseKeyCombo(combo)), combo)
        }
    }

    // Background click: the smallest element under the point wins (button over its window and group).
    func testPickElementChoosesSmallestUnderPoint() {
        func item(_ id: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ElementItem {
            ElementItem(id: id, role: "AXGroup", title: "", description: "", value: nil, x: x, y: y, w: w, h: h, enabled: true, focused: false)
        }
        let items = [item(0, 0, 0, 600, 400), item(1, 20, 20, 300, 200), item(2, 40, 40, 80, 30), item(3, 50, 50, 0, 0)]
        XCTAssertEqual(pickElement(x: 60, y: 55, items: items), 2)
        XCTAssertEqual(pickElement(x: 250, y: 150, items: items), 1)
        XCTAssertEqual(pickElement(x: 500, y: 300, items: items), 0)
        XCTAssertNil(pickElement(x: 700, y: 300, items: items))
    }

    // Review I-3: a disabled element is never what a background click presses; the enabled one around it is.
    func testPickElementSkipsDisabledElements() {
        func item(_ id: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double, enabled: Bool = true) -> ElementItem {
            ElementItem(id: id, role: "AXButton", title: "", description: "", value: nil, x: x, y: y, w: w, h: h, enabled: enabled, focused: false)
        }
        let items = [item(0, 0, 0, 600, 400), item(1, 40, 40, 120, 40), item(2, 50, 50, 20, 20, enabled: false)]
        XCTAssertEqual(pickElement(x: 55, y: 55, items: items), 1)
        XCTAssertNil(pickElement(x: 55, y: 55, items: [item(2, 50, 50, 20, 20, enabled: false)]))
    }

    // Review I-3: a sheet's big OK button lies over a small trash button of the list behind it. The smallest box
    // under the point is the trash button, but the app's own hit-test answers OK: something else is on top.
    func testHitTestMustAgreeWithPickedElement() {
        let parents: [String: String] = [
            "list": "window", "row": "list", "trash": "row", "trashIcon": "trash",
            "sheet": "window", "ok": "sheet", "okLabel": "ok",
        ]
        func agrees(_ hit: String?, _ picked: String) -> Bool {
            hitTestAgrees(hit: hit, picked: picked, parent: { parents[$0] }, same: ==)
        }
        XCTAssertFalse(agrees("ok", "trash"))
        XCTAssertFalse(agrees("okLabel", "trash"))
        XCTAssertFalse(agrees("sheet", "trash"))
        XCTAssertFalse(agrees(nil, "trash"), "no hit-test answer")
        XCTAssertTrue(agrees("trash", "trash"))
        XCTAssertTrue(agrees("trashIcon", "trash"), "hit = a descendant (the icon inside the button)")
        XCTAssertTrue(agrees("ok", "okLabel"), "hit = an ancestor (the button around the picked label)")
        // A parent chain that loops ends without agreeing.
        XCTAssertFalse(hitTestAgrees(hit: "a", picked: "c", parent: { ["a": "b", "b": "a"][$0] }, same: ==))
    }

    // Review I-5: AXShowMenu, or an AXPress that opens a dialog, often answers kAXErrorCannotComplete after the
    // messaging timeout while the menu or dialog is already open. That is "sent, result unknown", not a failure.
    func testCannotCompleteIsSentNotFailed() throws {
        XCTAssertEqual(try actionOutcome(axError: 0, action: "AXPress"), .done)
        XCTAssertEqual(try actionOutcome(axError: -25204, action: "AXShowMenu"), .unconfirmed)
        XCTAssertEqual(errorCode { _ = try actionOutcome(axError: -25202, action: "AXPress") }, "stale_snapshot")
        XCTAssertEqual(errorCode { _ = try actionOutcome(axError: -25206, action: "AXPress") }, "bad_args")
    }

    // Review I-7: a slow app must not keep observe (and the lock) for minutes. The walk stops when time is up,
    // every node it took was read once, and it is marked cut.
    func testWalkStopsWhenTimeIsUp() {
        final class Reads { var names: [String] = [] }
        let kids = ["window": ["a", "b"], "a": ["a1", "a2"], "b": ["b1"]]
        let reads = Reads()
        let walk = walkTree(roots: ["window"], limit: 100, timeUp: { reads.names.count >= 3 },
                            taken: { reads.names.append($0) }, children: { kids[$0] ?? [] })
        XCTAssertEqual(walk.nodes, ["window", "a", "a1"])
        XCTAssertEqual(reads.names, walk.nodes)
        XCTAssertTrue(walk.cut)

        let whole = walkTree(roots: ["window"], limit: 100, timeUp: { false }, children: { kids[$0] ?? [] })
        XCTAssertEqual(whole.nodes, ["window", "a", "a1", "a2", "b", "b1"])
        XCTAssertFalse(whole.cut)
    }

    // Background scroll: only the scroll area's page actions really move a back window (live check
    // 2026-11-17: setting the scroll bar value and wheel events to the app did nothing). Pixels → pages.
    func testScrollPagesFromPixels() {
        XCTAssertEqual(scrollPages(amount: -800, visible: 400), -2)
        XCTAssertEqual(scrollPages(amount: 120, visible: 400), 1)
        XCTAssertEqual(scrollPages(amount: -1000, visible: 400), -3)
        XCTAssertEqual(scrollPages(amount: 0, visible: 400), 0)
        XCTAssertEqual(scrollPages(amount: -50, visible: 0), -1)
        XCTAssertEqual(scrollPages(amount: -100_000, visible: 400), -20)
    }
}

final class KeyboardTargetTests: XCTestCase {
    private func checkWindow(_ focus: [Int], observed: Int?, windows: Int) throws {
        try checkKeyboardWindow(focusWindows: focus, observed: observed, windowCount: windows, same: ==)
    }

    // Review C-1: window 1 (chat A) observed, the app still sends keys to window 0 (chat B).
    func testKeysRefusedWhenFocusIsInAnotherWindow() throws {
        try checkWindow([1], observed: 1, windows: 2)
        try checkWindow([1, 1], observed: 1, windows: 2)
        XCTAssertEqual(errorCode { try self.checkWindow([0], observed: 1, windows: 2) }, "stale_snapshot")
        // Field focused in window 1, but the app's key window is still 0.
        XCTAssertEqual(errorCode { try self.checkWindow([1, 0], observed: 1, windows: 2) }, "stale_snapshot")
        XCTAssertThrowsError(try checkWindow([0], observed: 1, windows: 2)) { error in
            XCTAssertEqual(error as? ToolError, ToolError(
                code: "stale_snapshot", message: "keyboard focus is in another window of this app; call focus_window on the window you observed, then observe it again"))
        }
    }

    // 2026-11-21 live: Telegram kept keyboard focus in a chat window, so the chat list window could not take text.
    // focus_window raises the window inside the app; it must not leave the app in front or keep focus elsewhere.
    func testFocusMoveNeedsTargetFocusedAndSameFrontApp() throws {
        try checkFocusMove(targetFocused: true, frontBefore: 10, frontAfter: 10)
        XCTAssertEqual(errorCode { try checkFocusMove(targetFocused: false, frontBefore: 10, frontAfter: 10) }, "focus_unchanged")
        XCTAssertEqual(errorCode { try checkFocusMove(targetFocused: true, frontBefore: 10, frontAfter: 22) }, "front_app_changed")
        // Front app unknown before or after: only the focus decides.
        try checkFocusMove(targetFocused: true, frontBefore: nil, frontAfter: 22)
    }

    // Review C-1: an app whose focus cannot be read, or no observe yet → only with exactly one window.
    func testUnknownFocusOrNoObserveOnlyWithOneWindow() throws {
        try checkWindow([], observed: 0, windows: 1)
        try checkWindow([0], observed: nil, windows: 1)
        try checkWindow([], observed: nil, windows: 1)
        XCTAssertEqual(errorCode { try self.checkWindow([], observed: 0, windows: 2) }, "stale_snapshot")
        XCTAssertEqual(errorCode { try self.checkWindow([0], observed: nil, windows: 2) }, "stale_snapshot")
        XCTAssertEqual(errorCode { try self.checkWindow([], observed: nil, windows: 3) }, "stale_snapshot")
        XCTAssertEqual(errorCode { try self.checkWindow([], observed: nil, windows: 0) }, "no_window")
    }

    // Review I-4: letters on a list or button can run one-key shortcuts; a password field stays refused.
    func testTypingNeedsTextInputFocus() throws {
        for role in ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea"] {
            try checkTypingTarget(focusedRole: role)
        }
        for role in ["AXList", "AXButton", "AXRow", "AXTable", "AXGroup", ""] {
            XCTAssertEqual(errorCode { try checkTypingTarget(focusedRole: role) }, "bad_args", role)
        }
        XCTAssertThrowsError(try checkTypingTarget(focusedRole: "AXButton")) { error in
            XCTAssertEqual(error as? ToolError, ToolError(code: "bad_args", message: "click a text field first"))
        }
        XCTAssertEqual(errorCode { try checkTypingTarget(focusedRole: "AXSecureTextField") }, "secure_input")
    }

    // Review I-4: focus that cannot be read is not refused here; README says password refusal is not guaranteed.
    func testUnreadableFocusRoleIsLeftToSecureInputCheck() throws {
        try checkTypingTarget(focusedRole: nil)
    }
}

final class AXInsertCheckTests: XCTestCase {
    // 2026-11-21 Telegram (macOS) text area: setting AXSelectedText returned -25200 but the text was in.
    // Falling back to key events then typed it a second time.
    func testFailedCodeButValueChangedCountsAsTyped() {
        XCTAssertTrue(axInsertTookEffect(setSucceeded: false, before: "", after: "가나", text: "가나"))
        XCTAssertTrue(axInsertTookEffect(setSucceeded: false, before: "ab", after: "ab가나", text: "가나"))
    }

    func testSuccessCodeCountsAsTyped() {
        XCTAssertTrue(axInsertTookEffect(setSucceeded: true, before: nil, after: nil, text: "x"))
    }

    func testUnchangedOrUnreadableValueFallsBackToKeys() {
        XCTAssertFalse(axInsertTookEffect(setSucceeded: false, before: "", after: "", text: "가나"))
        XCTAssertFalse(axInsertTookEffect(setSucceeded: false, before: "가나", after: "가나", text: "가나"))
        XCTAssertFalse(axInsertTookEffect(setSucceeded: false, before: nil, after: nil, text: "가나"))
        XCTAssertFalse(axInsertTookEffect(setSucceeded: false, before: "", after: nil, text: "가나"))
        XCTAssertFalse(axInsertTookEffect(setSucceeded: false, before: "", after: "다른 글", text: "가나"))
    }
}
