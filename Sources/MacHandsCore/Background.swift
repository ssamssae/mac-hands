import Foundation

/// What an element looked like at `observe`, checked again right before `press` / a background click.
/// Its surroundings are checked separately (`ElementContext`).
public struct ElementFingerprint: Equatable, Sendable {
    public let role: String
    public let title: String
    public let description: String
    public let x: Int
    public let y: Int
    public let w: Int
    public let h: Int

    /// `frame` in screen points, rounded to whole points.
    public init(role: String, title: String, description: String, frame: WindowFrame) {
        self.role = role
        self.title = title
        self.description = description
        x = Int(frame.x.rounded())
        y = Int(frame.y.rounded())
        w = Int(frame.width.rounded())
        h = Int(frame.height.rounded())
    }
}

/// One element as a context line. Values count only for static text: text typed into an input
/// must not make the Send button next to it stale.
public func contextLine(role: String, title: String, description: String, value: String?) -> String {
    "\(role)|\(title)|\(description)|\(role == "AXStaticText" ? value ?? "" : "")"
}

/// Text that tells items apart: a title, a description or the value of static text.
public func showsText(role: String, title: String, description: String, value: String?) -> Bool {
    !title.isEmpty || !description.isEmpty || (role == "AXStaticText" && !(value ?? "").isEmpty)
}

/// Levels below its root that a walk reads (observe and press use the same).
public let walkMaxDepth = 15
/// Longest time one accessibility walk of the app may take, in seconds (review I-7).
public let walkSeconds: Double = 5
/// Most context lines per element.
public let contextLimit = 40

/// A depth-first walk of one or more roots (a window, then the app's open menus) sharing one element budget.
public struct TreeWalk<Node> {
    public var nodes: [Node] = []
    /// Walk index of each node's parent; nil for a root.
    public var parents: [Int?] = []
    /// Levels below its root.
    public var depths: [Int] = []
    /// Nodes were left out because the budget ran out (not because of the depth limit).
    public var cut = false
}

/// The one walk of observe and press: at most `limit` nodes, at most `maxDepth` levels below each root.
/// `taken` sees each node as the walk takes it. Once `timeUp()` answers true no more nodes are taken and the
/// walk is cut, like an element budget that ran out (review I-7).
public func walkTree<Node>(roots: [Node], limit: Int, maxDepth: Int = walkMaxDepth, timeUp: () -> Bool = { false },
                           taken: (Node) -> Void = { _ in }, children: (Node) -> [Node]) -> TreeWalk<Node> {
    var walk = TreeWalk<Node>()
    func visit(_ node: Node, _ depth: Int, _ parent: Int?) {
        guard depth <= maxDepth else { return }
        guard walk.nodes.count < limit, !timeUp() else {
            walk.cut = true
            return
        }
        let index = walk.nodes.count
        walk.nodes.append(node)
        walk.parents.append(parent)
        walk.depths.append(depth)
        taken(node)
        for child in children(node) {
            visit(child, depth + 1, index)
        }
    }
    for root in roots {
        visit(root, 0, nil)
    }
    return walk
}

/// One walked element: parent walk index, levels below its root, context line, `showsText`.
public struct ContextNode: Equatable, Sendable {
    public let parent: Int?
    public let depth: Int
    public let line: String
    public let hasText: Bool

    public init(parent: Int?, depth: Int, line: String, hasText: Bool) {
        self.parent = parent
        self.depth = depth
        self.line = line
        self.hasText = hasText
    }
}

/// The texts around an element at observe (review C2), and where they came from, so `press` can read them
/// again from the root alone (review I-1).
public struct ElementContext: Equatable, Sendable {
    /// Walk index of the context root.
    public let root: Int
    /// Levels of the root below its walk root (window or menu).
    public let rootDepth: Int
    /// The root's subtree in walk order, at most `contextLimit` lines.
    public let lines: [String]
    /// The observe walk ran out of budget inside this subtree: `lines` may be only its first part.
    public let cut: Bool
}

/// Both contexts of an element. Press reads both again; either changed = stale.
public struct ElementContexts: Equatable, Sendable {
    /// Root = nearest ancestor with text that tells rows apart (review I-2).
    public let near: ElementContext
    /// Root = grandparent ?? parent ?? the element (the rule before review I-2), so `near` never catches less.
    public let floor: ElementContext

    /// The contexts press reads again: one when both have the same root.
    public var toCheck: [ElementContext] { near.root == floor.root ? [near] : [near, floor] }
}

/// Contexts of every element of a walk (`nodes` in walk order, `walkCut` = the walk's `cut`). The near root is
/// the nearest ancestor, at most 4 levels up, whose first `contextLimit` lines hold text outside the element's
/// own subtree that occurs once in the whole walk (window and menus); else the grandparent. Text repeated in
/// the walk, like a Reply label on every row, does not tell rows apart.
public func elementContexts(_ nodes: [ContextNode], walkCut: Bool) -> [ElementContexts] {
    func parent(_ index: Int) -> Int? {
        nodes[index].parent.flatMap { (0..<index).contains($0) ? $0 : nil }
    }
    // A subtree is a run in walk order; end[i] = one past its last index.
    var end = nodes.indices.map { $0 + 1 }
    for index in nodes.indices.reversed() {
        if let up = parent(index) {
            end[up] = max(end[up], end[index])
        }
    }
    func head(_ root: Int) -> Range<Int> {
        root..<min(end[root], root + contextLimit)
    }
    func context(_ root: Int) -> ElementContext {
        let lines = head(root).map { nodes[$0].line }
        return ElementContext(root: root, rootDepth: nodes[root].depth, lines: lines,
                              cut: walkCut && end[root] == nodes.count && lines.count < contextLimit)
    }
    var occurrences: [String: Int] = [:]
    for node in nodes where node.hasText {
        occurrences[node.line, default: 0] += 1
    }
    let telling = nodes.map { $0.hasText && occurrences[$0.line] == 1 }
    return nodes.indices.map { index in
        let own = index..<end[index]
        var near: Int?
        var ancestor = parent(index)
        for _ in 0..<4 {
            guard let candidate = ancestor else { break }
            if head(candidate).contains(where: { telling[$0] && !own.contains($0) }) {
                near = candidate
                break
            }
            ancestor = parent(candidate)
        }
        let floor = parent(index).flatMap(parent) ?? parent(index) ?? index
        return ElementContexts(near: context(near ?? floor), floor: context(floor))
    }
}

/// Press side (review I-1): walk again from the stored root only — the depth observe reached below it, no
/// parent attribute — and compare with observe's lines (only their first part when observe's walk was cut).
public func contextStillMatches<Node>(_ observed: ElementContext, root: Node, children: (Node) -> [Node],
                                      line: (Node) -> String) -> Bool {
    let now = walkTree(roots: [root], limit: contextLimit, maxDepth: walkMaxDepth - observed.rootDepth,
                       children: children).nodes.map(line)
    return observed.cut ? now.starts(with: observed.lines) : now == observed.lines
}

/// Press side for both contexts: each read again from its stored root in the observe walk (`walked`).
public func contextsStillMatch<Node>(_ observed: ElementContexts, walked: [Node], children: (Node) -> [Node],
                                     line: (Node) -> String) -> Bool {
    observed.toCheck.allSatisfy {
        contextStillMatches($0, root: walked[$0.root], children: children, line: line)
    }
}

/// The smallest enabled element (by area) whose box contains the screenshot pixel, or nil. Disabled elements
/// are never picked (review I-3).
public func pickElement(x: Double, y: Double, items: [ElementItem]) -> Int? {
    items
        .filter { $0.enabled && $0.w > 0 && $0.h > 0 && x >= $0.x && y >= $0.y && x < $0.x + $0.w && y < $0.y + $0.h }
        .min { ($0.w * $0.h, -$0.id) < ($1.w * $1.h, -$1.id) }?
        .id
}

/// Background click (review I-3): the smallest box under the point may lie under something else (a sheet's
/// button over a list row). The app's own hit-test at that point (`hit`, nil = no answer) must be the picked
/// element, one of its ancestors or one of its descendants; anything else is on top of it.
public func hitTestAgrees<Node>(hit: Node?, picked: Node, parent: (Node) -> Node?, same: (Node, Node) -> Bool) -> Bool {
    guard let hit else { return false }
    func reaches(from start: Node, _ target: Node) -> Bool {
        var node: Node? = start
        for _ in 0..<64 {
            guard let current = node else { return false }
            if same(current, target) { return true }
            node = parent(current)
        }
        return false
    }
    return reaches(from: hit, picked) || reaches(from: picked, hit)
}

/// Pages to scroll for `amount` pixels (positive = up, like the wheel): nearest whole page, at least one
/// for any non-zero amount, at most 20.
public func scrollPages(amount: Int, visible: Double) -> Int {
    guard amount != 0 else { return 0 }
    let pages = visible > 0 ? Int((Double(abs(amount)) / visible).rounded()) : 1
    return Swift.min(20, Swift.max(1, pages)) * (amount > 0 ? 1 : -1)
}

/// Keys posted to an app go to the window that has its keyboard focus, which may be another window than the
/// observed one (review C-1). `focusWindows` = the focus windows that could be read (focused element's window,
/// app's focused window); all must be `observed`. Focus unreadable or no observe yet → only with one window.
public func checkKeyboardWindow<W>(focusWindows: [W], observed: W?, windowCount: Int, same: (W, W) -> Bool) throws {
    if let observed, !focusWindows.isEmpty {
        guard focusWindows.allSatisfy({ same($0, observed) }) else {
            throw ToolError(code: "stale_snapshot",
                            message: "keyboard focus is in another window of this app; call focus_window on the window you observed, then observe it again")
        }
        return
    }
    guard windowCount > 0 else {
        throw ToolError(code: "no_window", message: "app has no open window")
    }
    guard windowCount == 1 else {
        throw ToolError(code: "stale_snapshot", message: observed == nil
            ? "observe the window to type into first (this app has \(windowCount) windows)"
            : "cannot tell which window of this app has keyboard focus (it has \(windowCount) windows); nothing was sent")
    }
}

/// After `focus_window` raised a window inside its app: the app's focused window must now be that window, and
/// the front app must be the one from before (the app must not have come to the front by itself). `nil` front =
/// could not be read, then only the focus decides.
public func checkFocusMove(targetFocused: Bool, frontBefore: Int32?, frontAfter: Int32?) throws {
    if let frontBefore, let frontAfter, frontBefore != frontAfter {
        throw ToolError(code: "front_app_changed",
                        message: "the front app changed while raising the window; check the screen before going on")
    }
    guard targetFocused else {
        throw ToolError(code: "focus_unchanged",
                        message: "the app kept keyboard focus in another window; this app may need the real cursor (--allow-cursor)")
    }
}

/// Roles where typed characters become text. Elsewhere (lists, buttons) one letter can run a shortcut.
public let textInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea"]

/// Did setting AXSelectedText put the text in? Some apps insert it but still return an error
/// (Telegram for macOS: -25200, 2026-11-21); typing keys after that sends the text twice.
/// Counts as typed only when the call succeeded, or the readable value changed and now holds the text.
/// An unreadable value stays "not typed" so the key fallback keeps working there.
public func axInsertTookEffect(setSucceeded: Bool, before: String?, after: String?, text: String) -> Bool {
    if setSucceeded { return true }
    guard let before = before, let after = after else { return false }
    return after != before && after.contains(text)
}

/// The focused element must be a text input and not a password field (review I-4). `focusedRole` nil = focus
/// cannot be read: not refused here, so only the secure-input check protects password fields there.
public func checkTypingTarget(focusedRole: String?) throws {
    guard let role = focusedRole else { return }
    if role == "AXSecureTextField" {
        throw ToolError(code: "secure_input", message: "the focused field is a password field")
    }
    guard textInputRoles.contains(role) else {
        throw ToolError(code: "bad_args", message: "click a text field first")
    }
}

/// `type_secret` types only into a password field, so a secret never lands where its text shows. Unlike
/// `checkTypingTarget`, focus that cannot be read is refused.
public func checkSecretTarget(focusedRole: String?) throws {
    guard let role = focusedRole else {
        throw ToolError(code: "not_password_field", message: "cannot read which field has keyboard focus; nothing was typed")
    }
    guard role == "AXSecureTextField" else {
        throw ToolError(code: "not_password_field", message: "the focused field is not a password field; nothing was typed")
    }
}

/// What can be read of a password field without its value: `AXNumberOfCharacters` and the caret
/// (`AXSelectedTextRange` location and length), all in UTF-16 units. A macOS password field (NSSecureTextField)
/// gives the caret but no character count (live check 2026-11-29).
public struct PasswordFieldMarks: Equatable, Sendable {
    public let count: Int?
    public let caret: Int?
    public let selected: Int?

    public init(count: Int?, caret: Int?, selected: Int?) {
        self.count = count
        self.caret = caret
        self.selected = selected
    }

    /// Something to compare before and after typing.
    public var readable: Bool { count != nil || caret != nil }
}

/// Did the secret (`length` UTF-16 units) go into the password field, judged only from its marks before and after?
/// The app's answer to the insertion is not used: a macOS password field answers success to AXSelectedText and
/// inserts nothing (live check 2026-11-29). typed = the caret moved on by exactly `length` with nothing selected,
/// and/or the count grew by `length` (less a replaced selection); unchanged = nothing moved; mismatch = something
/// else changed (part of it, or the signals disagree); unknown = nothing readable on both sides.
public enum SecretInsert: Equatable, Sendable {
    case typed, unchanged, mismatch, unknown
}

public func secretInsert(before: PasswordFieldMarks, after: PasswordFieldMarks, length: Int) -> SecretInsert {
    var votes: [SecretInsert] = []
    if let start = before.caret, let end = after.caret {
        if end == start + length && (after.selected ?? 0) == 0 {
            votes.append(.typed)
        } else if end == start && after.selected == before.selected {
            votes.append(.unchanged)
        } else {
            votes.append(.mismatch)
        }
    }
    if let start = before.count, let end = after.count {
        let expected = start - (before.selected ?? 0) + length
        // A selection as long as the secret, replaced, leaves the count as it was: the count cannot tell then.
        if expected != start {
            votes.append(end == expected ? .typed : end == start ? .unchanged : .mismatch)
        }
    }
    guard let first = votes.first else { return .unknown }
    return votes.allSatisfy { $0 == first } ? first : .mismatch
}

/// What `type_secret` does after one attempt (`keysTried` = the attempt was key events). Typing twice is never
/// risked: only an unchanged field gets key events, once. Anything else that is not `typed` is `not_typed`.
public enum SecretTypingStep: Equatable, Sendable {
    case done
    case typeKeys
    case fail(ToolError)
}

public func secretNextStep(_ result: SecretInsert, keysTried: Bool) -> SecretTypingStep {
    switch result {
    case .typed:
        return .done
    case .unchanged:
        return keysTried
            ? .fail(ToolError(code: "not_typed", message: "the password field did not take the secret; nothing went in"))
            : .typeKeys
    case .mismatch:
        return .fail(ToolError(code: "not_typed",
                               message: "the password field changed, but not by the whole secret (part may have gone in); clear the field before trying again"))
    case .unknown:
        return .fail(ToolError(code: "not_typed",
                               message: "cannot tell whether the secret went in (the field's caret and character count stopped being readable); clear the field before trying again"))
    }
}

/// Before anything is typed: a field whose caret and character count cannot be read cannot confirm the secret,
/// and the value is never read, so nothing is typed.
public func checkSecretMarksReadable(_ marks: PasswordFieldMarks) throws {
    guard marks.readable else {
        throw ToolError(code: "not_typed",
                        message: "cannot read the password field's caret or character count, so typing could not be confirmed; nothing was typed")
    }
}
