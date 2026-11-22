import Foundation
import MacHandsCore
import XCTest

/// A fake accessibility tree. Elements are names that keep their identity while their texts change, like
/// AXUIElement references, so the press side can walk again from a stored element.
private struct FakeUI {
    private struct Element {
        var role: String
        var title: String
        var description: String
        var value: String?
    }

    private var elements: [String: Element] = [:]
    private var children: [String: [String]] = [:]

    mutating func add(_ name: String, _ role: String, title: String = "", description: String = "",
                      value: String? = nil, under parent: String? = nil) {
        elements[name] = Element(role: role, title: title, description: description, value: value)
        if let parent { children[parent, default: []].append(name) }
    }

    mutating func setValue(_ name: String, _ value: String) {
        elements[name]?.value = value
    }

    func kids(_ name: String) -> [String] {
        children[name] ?? []
    }

    func line(_ name: String) -> String {
        guard let element = elements[name] else { return "" }
        return contextLine(role: element.role, title: element.title, description: element.description, value: element.value)
    }

    func hasText(_ name: String) -> Bool {
        guard let element = elements[name] else { return false }
        return showsText(role: element.role, title: element.title, description: element.description, value: element.value)
    }
}

/// What `observe` keeps (same steps as `NativeBackend.observe`): walked names and their contexts.
private struct FakeSnapshot {
    let names: [String]
    let contexts: [ElementContexts]

    /// `roots` = the window, then open menus. `limit` = max_elements + 1, as observe walks.
    init(_ ui: FakeUI, roots: [String], limit: Int = 301) {
        let walk = walkTree(roots: roots, limit: limit, children: ui.kids)
        names = walk.nodes
        contexts = elementContexts(walk.nodes.indices.map { index in
            ContextNode(parent: walk.parents[index], depth: walk.depths[index],
                        line: ui.line(walk.nodes[index]), hasText: ui.hasText(walk.nodes[index]))
        }, walkCut: walk.cut)
    }

    /// The near context (nearest root with text that tells rows apart).
    func context(of name: String) -> ElementContext {
        contexts[names.firstIndex(of: name)!].near
    }

    /// The floor context (grandparent root).
    func floor(of name: String) -> ElementContext {
        contexts[names.firstIndex(of: name)!].floor
    }

    /// The press-side check against the UI as it is now (same call as `NativeBackend.checkedElement`).
    func stillMatches(_ name: String, now: FakeUI) -> Bool {
        contextsStillMatch(contexts[names.firstIndex(of: name)!], walked: names, children: now.kids, line: now.line)
    }
}

final class FingerprintTests: XCTestCase {
    func testFingerprintIgnoresSubPointJitter() {
        func print(y: Double) -> ElementFingerprint {
            ElementFingerprint(role: "AXButton", title: "Delete", description: "",
                               frame: WindowFrame(x: 300.4, y: y, width: 60, height: 20))
        }
        XCTAssertEqual(print(y: 100.2), print(y: 100.4))
        XCTAssertNotEqual(print(y: 100.2), print(y: 140))
    }
}

final class ElementContextTests: XCTestCase {
    /// window "Notes" → list → `rows` × row group → [static text "Item n", button "Delete"] (web / custom lists).
    private func flatList(rows: Int) -> FakeUI {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Notes")
        ui.add("list", "AXList", under: "window")
        for n in 1...rows {
            ui.add("row\(n)", "AXGroup", under: "list")
            ui.add("text\(n)", "AXStaticText", value: "Item \(n)", under: "row\(n)")
            ui.add("delete\(n)", "AXButton", title: "Delete", under: "row\(n)")
        }
        return ui
    }

    // Review C2 (AppKit table): a reused row keeps the button object, title and frame; typed text is not context.
    func testReusedTableRowIsStaleButTypedTextIsNot() {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Mail")
        ui.add("row", "AXRow", under: "window")
        ui.add("nameCell", "AXCell", under: "row")
        ui.add("name", "AXStaticText", value: "Draft A", under: "nameCell")
        ui.add("actionCell", "AXCell", under: "row")
        ui.add("delete", "AXButton", title: "Delete", under: "actionCell")
        ui.add("memo", "AXTextField", under: "actionCell")
        let snap = FakeSnapshot(ui, roots: ["window"])
        var typed = ui
        typed.setValue("memo", "hello")
        XCTAssertTrue(snap.stillMatches("delete", now: typed))
        var reused = ui
        reused.setValue("name", "Invoice B")
        XCTAssertFalse(snap.stillMatches("delete", now: reused))
    }

    // Review I-2 scenario 1: the grandparent is the list, whose first 40 lines end before row 15.
    func testFlatListRowWithChangedTextIsStale() {
        let ui = flatList(rows: 20)
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertTrue(snap.stillMatches("delete15", now: ui))
        var changed = ui
        changed.setValue("text15", "Item 99")
        XCTAssertFalse(snap.stillMatches("delete15", now: changed))
        XCTAssertTrue(snap.stillMatches("delete3", now: changed))
    }

    // Review I-2 scenario 2: row → cell → group → button; the grandparent (cell) misses the name cell.
    func testDeepWrappedButtonSeesNeighbourCellName() {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Files")
        ui.add("table", "AXTable", under: "window")
        for n in 1...3 {
            ui.add("row\(n)", "AXRow", under: "table")
            ui.add("nameCell\(n)", "AXCell", under: "row\(n)")
            ui.add("name\(n)", "AXStaticText", value: "File \(n)", under: "nameCell\(n)")
            ui.add("actionCell\(n)", "AXCell", under: "row\(n)")
            ui.add("group\(n)", "AXGroup", under: "actionCell\(n)")
            ui.add("delete\(n)", "AXButton", title: "Delete", under: "group\(n)")
        }
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(snap.names[snap.context(of: "delete2").root], "row2")
        var changed = ui
        changed.setValue("name2", "Other file")
        XCTAssertFalse(snap.stillMatches("delete2", now: changed))
        XCTAssertTrue(snap.stillMatches("delete1", now: changed))
    }

    // Review I-1a: an open context menu is walked after the window and its root has no parent in the walk.
    func testOpenMenuItemIsNotStale() {
        var ui = flatList(rows: 3)
        ui.add("menu", "AXMenu")
        ui.add("menuDelete", "AXMenuItem", title: "Delete", under: "menu")
        ui.add("menuArchive", "AXMenuItem", title: "Archive", under: "menu")
        let snap = FakeSnapshot(ui, roots: ["window", "menu"])
        let context = snap.context(of: "menuDelete")
        XCTAssertEqual(snap.names[context.root], "menu")
        XCTAssertEqual(context.rootDepth, 0)
        XCTAssertTrue(snap.stillMatches("menuDelete", now: ui))
        var behind = ui
        behind.setValue("text1", "Item 99")
        XCTAssertTrue(snap.stillMatches("menuDelete", now: behind))
    }

    // Review I-1b: observe walks 15 levels below the window; press must not read deeper from a deep root.
    func testElementNearDepthLimitIsNotStale() {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Web")
        var parent = "window"
        for depth in 1...12 {
            ui.add("g\(depth)", "AXGroup", under: parent)
            parent = "g\(depth)"
        }
        ui.add("row", "AXGroup", under: parent)
        ui.add("label", "AXStaticText", value: "Name", under: "row")
        ui.add("open", "AXButton", title: "Open", under: "row")
        ui.add("icon", "AXImage", under: "open")
        ui.add("badge", "AXImage", description: "new", under: "icon")
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertTrue(snap.names.contains("icon"))
        XCTAssertFalse(snap.names.contains("badge"))
        XCTAssertEqual(snap.context(of: "open").rootDepth, 13)
        XCTAssertTrue(snap.stillMatches("open", now: ui))
        XCTAssertTrue(snap.stillMatches("icon", now: ui))
    }

    // Review I-1b: max_elements 300 cuts the walk inside the panel; press reads the full 40 lines from it.
    func testElementAtCutWalkEndIsNotStale() {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Inbox")
        ui.add("list", "AXList", under: "window")
        for n in 1...280 {
            ui.add("mail\(n)", "AXStaticText", value: "Mail \(n)", under: "list")
        }
        ui.add("panel", "AXGroup", under: "window")
        ui.add("toolbar", "AXToolbar", under: "panel")
        ui.add("send", "AXButton", title: "Send", under: "toolbar")
        ui.add("drafts", "AXList", under: "panel")
        for n in 1...50 {
            ui.add("draft\(n)", "AXStaticText", value: "Draft \(n)", under: "drafts")
        }
        let snap = FakeSnapshot(ui, roots: ["window"], limit: 301)
        XCTAssertEqual(snap.names.count, 301)
        XCTAssertEqual(snap.names.firstIndex(of: "send"), 284)
        let context = snap.context(of: "send")
        XCTAssertEqual(snap.names[context.root], "panel")
        XCTAssertTrue(context.cut)
        XCTAssertTrue(snap.stillMatches("send", now: ui))
        var changed = ui
        changed.setValue("draft2", "Other")
        XCTAssertFalse(snap.stillMatches("send", now: changed))
    }

    // Review I-2 rule: nearest ancestor (≤ 4 up) with text outside the element's own subtree that occurs once in
    // the walk, else grandparent.
    func testContextRootRule() {
        var ui = FakeUI()
        ui.add("window", "AXWindow")
        var parent = "window"
        for depth in 1...5 {
            ui.add("g\(depth)", "AXGroup", under: parent)
            parent = "g\(depth)"
        }
        ui.add("go", "AXButton", title: "Go", under: "g5")
        ui.add("goLabel", "AXStaticText", value: "Go", under: "go")
        // No text within 4 levels (the button's own label does not count) → grandparent g4.
        let bare = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(bare.names[bare.context(of: "go").root], "g4")
        XCTAssertEqual(bare.context(of: "go").rootDepth, 4)
        XCTAssertEqual(bare.names[bare.context(of: "goLabel").root], "go")
        XCTAssertEqual(bare.context(of: "window").root, 0)
        ui.add("hint", "AXStaticText", value: "hint", under: "g3")
        let hinted = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(hinted.names[hinted.context(of: "go").root], "g3")
        XCTAssertEqual(hinted.context(of: "go").lines, ["g3", "g4", "g5", "go", "goLabel", "hint"].map(ui.line))

        let list = flatList(rows: 20)
        let snap = FakeSnapshot(list, roots: ["window"])
        let windowContext = snap.context(of: "list")
        XCTAssertEqual(windowContext.root, 0)
        XCTAssertEqual(windowContext.lines, snap.names.prefix(40).map(list.line))
        XCTAssertFalse(windowContext.cut)
    }

    /// window "Notes" → list → one row per name → [static text name, group → [Reply, Delete]].
    /// `webButtons`: each button has no title and shows its label as a static text child, as web views do.
    private func actionList(_ names: [String], webButtons: Bool = false) -> FakeUI {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Notes")
        ui.add("list", "AXList", under: "window")
        for (offset, name) in names.enumerated() {
            let n = offset + 1
            ui.add("row\(n)", "AXGroup", under: "list")
            ui.add("name\(n)", "AXStaticText", value: name, under: "row\(n)")
            ui.add("actions\(n)", "AXGroup", under: "row\(n)")
            for action in ["Reply", "Delete"] {
                let button = "\(action.lowercased())\(n)"
                if webButtons {
                    ui.add(button, "AXButton", under: "actions\(n)")
                    ui.add("\(button)Label", "AXStaticText", value: action, under: button)
                } else {
                    ui.add(button, "AXButton", title: action, under: "actions\(n)")
                }
            }
        }
        return ui
    }

    /// 20 action rows; rows 15 and 3 get another name. Only their Delete buttons may be stale.
    private func assertOnlyRenamedRowsStale(webButtons: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let ui = actionList((1...20).map { "Item \($0)" }, webButtons: webButtons)
        let snap = FakeSnapshot(ui, roots: ["window"])
        var renamed = ui
        renamed.setValue("name15", "Item 99")
        renamed.setValue("name3", "Item 98")
        for n in 1...20 {
            XCTAssertTrue(snap.stillMatches("delete\(n)", now: ui), "row \(n) as observed", file: file, line: line)
            XCTAssertEqual(snap.stillMatches("delete\(n)", now: renamed), ![3, 15].contains(n), "row \(n)",
                           file: file, line: line)
        }
    }

    // Round 1 block: Reply's title sits beside Delete on every row; it must not make the action group the root.
    func testRowActionButtonsAreStaleOnlyOnRenamedRows() {
        assertOnlyRenamedRowsStale(webButtons: false)
    }

    // Round 1 block, web buttons: the Reply label is a static text child of its button.
    func testWebRowActionButtonsAreStaleOnlyOnRenamedRows() {
        assertOnlyRenamedRowsStale(webButtons: true)
    }

    // Round 1 block, deep wrapping: row → [name cell → name, action cell → group → [Reply, Delete]].
    func testDeepWrappedRowActionsSeeNeighbourCellName() {
        var ui = FakeUI()
        ui.add("window", "AXWindow", title: "Files")
        ui.add("table", "AXTable", under: "window")
        for n in 1...3 {
            ui.add("row\(n)", "AXRow", under: "table")
            ui.add("nameCell\(n)", "AXCell", under: "row\(n)")
            ui.add("name\(n)", "AXStaticText", value: "File \(n)", under: "nameCell\(n)")
            ui.add("actionCell\(n)", "AXCell", under: "row\(n)")
            ui.add("group\(n)", "AXGroup", under: "actionCell\(n)")
            ui.add("reply\(n)", "AXButton", title: "Reply", under: "group\(n)")
            ui.add("delete\(n)", "AXButton", title: "Delete", under: "group\(n)")
        }
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(snap.names[snap.context(of: "delete2").root], "row2")
        var changed = ui
        changed.setValue("name2", "Other file")
        XCTAssertFalse(snap.stillMatches("delete2", now: changed))
        XCTAssertTrue(snap.stillMatches("delete1", now: changed))
        XCTAssertTrue(snap.stillMatches("delete3", now: changed))
    }

    // Round 1 floor: two rows named "Untitled" have no text that tells them apart, so the near root is the list,
    // whose first 40 lines end at row 8. The old grandparent root (the row) still sees the row change.
    func testSameNamedRowsAreCaughtByTheFloor() {
        var names = (1...20).map { "Item \($0)" }
        names[14] = "Untitled"
        names[15] = "Untitled"
        let ui = actionList(names)
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(snap.names[snap.context(of: "delete15").root], "list")
        XCTAssertEqual(snap.names[snap.floor(of: "delete15").root], "row15")
        XCTAssertTrue(snap.stillMatches("delete15", now: ui))
        var changed = ui
        changed.setValue("name15", "Budget")
        XCTAssertFalse(snap.stillMatches("delete15", now: changed))
        XCTAssertTrue(snap.stillMatches("delete16", now: changed))
    }

    // Round 1 floor: on a one-row list Reply is unique, so the near root is the action group; the row is the floor.
    func testOneRowListIsStaleWhenItsNameChanges() {
        let ui = actionList(["Item 1"])
        let snap = FakeSnapshot(ui, roots: ["window"])
        XCTAssertEqual(snap.names[snap.context(of: "delete1").root], "actions1")
        XCTAssertEqual(snap.names[snap.floor(of: "delete1").root], "row1")
        XCTAssertTrue(snap.stillMatches("delete1", now: ui))
        var changed = ui
        changed.setValue("name1", "Item 2")
        XCTAssertFalse(snap.stillMatches("delete1", now: changed))
    }

    // Round 1: press reads each stored root once; near and floor on the same root are read once.
    func testPressReadsEachRootOnce() {
        func reads(_ ui: FakeUI, _ name: String) -> Int {
            let snap = FakeSnapshot(ui, roots: ["window"])
            var count = 0
            XCTAssertTrue(contextsStillMatch(snap.contexts[snap.names.firstIndex(of: name)!], walked: snap.names,
                                             children: ui.kids, line: { count += 1; return ui.line($0) }))
            return count
        }
        // Both roots = row1: row1, name1, actions1, reply1, delete1.
        XCTAssertEqual(reads(actionList(["Item 1", "Item 2"]), "delete1"), 5)
        // Near = actions1 (3 lines), floor = row1 (5 lines).
        XCTAssertEqual(reads(actionList(["Item 1"]), "delete1"), 8)
    }
}
