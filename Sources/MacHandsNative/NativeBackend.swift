import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import MacHandsCore

/// The real Mac: accessibility + ScreenCaptureKit + Vision + CGEvent. Used from one thread (the stdio thread).
///
/// Background mode (default): never moves the real cursor and never changes the front app. press = AXPress,
/// click = an accessibility action on the element under the point, type/key = events posted to the app's own
/// queue, scroll = the scroll bar's accessibility value. What needs a real cursor answers `needs_cursor`.
/// `allowCursor: true` (CLI `--allow-cursor`) adds real-cursor clicks and wheel scrolls for those cases.
public final class NativeBackend: Backend {
    /// What the last `observe` of an app saw. `press`/`click` must quote this generation.
    struct Snapshot {
        let generation: Int
        let pid: pid_t
        let window: AXUIElement
        let elements: [AXUIElement]
        let items: [ElementItem]
        let fingerprints: [ElementFingerprint]
        let contexts: [ElementContexts]
        let scale: ShotScale
    }

    let apps = NativeApps()
    private let allowCursor: Bool
    private let front = LiveFrontmost()
    private var generation = 0
    private(set) var lastSnapshot: [String: Snapshot] = [:]
    /// Longest accessibility walk per observe, whatever `max_elements` asks for.
    static let walkCap = 2000
    /// Longest wait for one accessibility answer, in seconds (review I-5, I-7). An app in a menu or dialog loop
    /// does not answer, and every unanswered call costs this long while the lock is held.
    static let messagingTimeout: Float = 1.5

    public init(allowCursor: Bool = false) {
        self.allowCursor = allowCursor
        // Set on the system-wide element it covers every element of every app for this process; set on an app
        // element it would cover only that one reference, not the windows and buttons read from it.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout)
        // Opens this process's window-server connection. Without it ScreenCaptureKit aborts with
        // `CGS_REQUIRE_INIT` in a command-line process (live check 2026-11-17).
        _ = CGMainDisplayID()
        warmUpTextRecognition()
    }

    // MARK: Eyes

    public func openApp(_ app: String) throws -> String {
        try requireAccessibility()
        let (process, windows) = try apps.open(app)
        return jsonText([
            "app": process.localizedName ?? app,
            "bundle_id": process.bundleIdentifier ?? "",
            "pid": Int(process.processIdentifier),
            "windows": windows,
        ])
    }

    public func observe(app: String, window: Int, maxElements: Int) throws -> Observation {
        try requireAccessibility()
        let process = try apps.single(app)
        let pid = process.processIdentifier
        let windows = AX.windows(pid)
        guard !windows.isEmpty else {
            throw ToolError(code: "no_window", message: "app has no open window")
        }
        guard window < windows.count else {
            throw ToolError(code: "bad_args", message: "window must be < \(windows.count)")
        }
        guard let frame = AX.frame(windows[window]), frame.width > 0, frame.height > 0 else {
            throw ToolError(code: "no_window", message: "window has no size")
        }
        let shot = try Capture.window(pid: pid, frame: frame)
        let scale = ShotScale(pixelWidth: shot.width, pixelHeight: shot.height, frame: frame)
        let limit = min(maxElements, Self.walkCap) + 1
        // Open context menus are separate from the window; list them after it (review I4).
        var reads: [AX.Read] = []
        let tree = AX.walkTree([windows[window]] + AX.openMenus(pid), limit: limit) { reads.append(AX.read($0)) }
        let items = AX.items(reads, scale: scale)
        generation += 1
        lastSnapshot[key(process)] = Snapshot(generation: generation, pid: pid, window: windows[window],
                                              elements: tree.nodes, items: items, fingerprints: reads.map(AX.fingerprint),
                                              contexts: AX.contexts(tree, reads), scale: scale)
        return Observation(
            snapshot: generation,
            imagePNG: shot.png,
            width: shot.width,
            height: shot.height,
            elementsJSON: encodeElements(items, max: maxElements, cut: tree.cut),
            ocrUsed: false,
            windowTitles: windows.map { AX.string($0, kAXTitleAttribute) }
        )
    }

    /// Raise window `window` inside its app (`AXRaise`) and mark it main, so the app's keyboard focus moves there
    /// without activating the app: the front app and the cursor stay as they were (live check 2026-11-21,
    /// Telegram chat list window behind Claude). Answers the window's new index — indices follow window order.
    public func focusWindow(app: String, window: Int) throws -> String {
        try requireAccessibility()
        let process = try apps.single(app)
        let pid = process.processIdentifier
        let windows = AX.windows(pid)
        guard !windows.isEmpty else {
            throw ToolError(code: "no_window", message: "app has no open window")
        }
        guard window < windows.count else {
            throw ToolError(code: "bad_args", message: "window must be < \(windows.count)")
        }
        let target = windows[window]
        let frontBefore = front.frontmostPID()
        AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        let appElement = AXUIElementCreateApplication(pid)
        var focused = false
        let deadline = Date().addingTimeInterval(1.0)
        repeat {
            if let now = element(appElement, kAXFocusedWindowAttribute), CFEqual(now, target) {
                focused = true
                break
            }
            usleep(100_000)
        } while Date() < deadline
        try checkFocusMove(targetFocused: focused, frontBefore: frontBefore, frontAfter: front.frontmostPID())
        let index = AX.windows(pid).firstIndex { CFEqual($0, target) } ?? 0
        return jsonText(["window": index, "title": AX.string(target, kAXTitleAttribute)])
    }

    /// Polls every 0.5 s (`waitForSighting`): accessibility texts first, then Vision text recognition of the
    /// observed window, else of every window (`lookForText`). Capture and recognition get only the time left,
    /// so the wait ends near `timeout`.
    public func waitForText(app: String, text: String, appear: Bool, timeout: Double) throws -> String {
        try requireAccessibility()
        return try waitForSighting(appear: appear, timeout: timeout) { budget in
            try look(try apps.single(app), text: text, budget: budget)
        }
    }

    private func look(_ process: NSRunningApplication, text: String, budget: Double) throws -> TextSighting {
        let pid = process.processIdentifier
        let deadline = Date().addingTimeInterval(budget)
        return try lookForText(
            windows: AX.windowList(pid),
            observed: lastSnapshot[key(process)].flatMap { $0.pid == pid ? $0.window : nil },
            same: { CFEqual($0, $1) },
            inAccessibility: { windows in containsText((windows + AX.openMenus(pid)).flatMap { AX.texts($0) }, text) },
            recognize: { window in try recognized(text, pid: pid, window: window, deadline: deadline) }
        )
    }

    /// Vision text recognition of one window, within `deadline`.
    private func recognized(_ text: String, pid: pid_t, window: AXUIElement, deadline: Date) throws -> TextSighting {
        // A window that cannot be captured (minimized, another space, no frame) proves nothing: unknown,
        // never "gone" (review I3).
        guard let frame = AX.frame(window), frame.width > 0, frame.height > 0 else {
            return .unknown
        }
        do {
            let shot = try Capture.window(pid: pid, frame: frame, timeout: max(deadline.timeIntervalSinceNow, 0.1))
            let png = shot.png
            let lines = try runBlocking(timeout: max(deadline.timeIntervalSinceNow, 0.1), what: "screen text recognition") {
                try recognizeText(png)
            }
            return containsText(lines, text) ? .seen("ocr") : .notSeen
        } catch let error as ToolError where error.code == "timeout" || error.code == "no_window" {
            return .unknown
        }
    }

    // MARK: Hands

    /// AXPress on an element of the given snapshot, after checking it still looks and sits as observed
    /// (review C2). No cursor, no front change.
    public func press(app: String, elementID: Int, snapshot: Int) throws -> ActionOutcome {
        try requireAccessibility()
        let snap = try current(try apps.single(app), snapshot)
        let element = try checkedElement(snap, elementID)
        return try perform(element, kAXPressAction)
    }

    public func click(app: String, x: Double, y: Double, button: MouseButton, count: Int, snapshot: Int) throws -> ActionOutcome {
        try requireAccessibility()
        let process = try apps.single(app)
        let snap = try current(process, snapshot)
        let (sx, sy) = try toScreenPoint(x: x, y: y, snap.scale)
        let point = CGPoint(x: sx, y: sy)
        if !allowCursor {
            return try backgroundClick(snap, x: x, y: y, at: point, button: button, count: count)
        }
        let pid = process.processIdentifier
        try ensureFront(targetPID: pid, activate: { activateApp(pid, window: snap.window) }, source: front)
        try requireOwner(pid, window: snap.window, at: point)
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = button == .right
            ? (.rightMouseDown, .rightMouseUp, .right)
            : (.leftMouseDown, .leftMouseUp, .left)
        var events: [() -> Void] = [Events.mouse(.mouseMoved, at: point, button: .left)]
        for n in 1...min(count, 3) {
            events.append(Events.mouse(down, at: point, button: cgButton, clickState: Int64(n)))
            events.append(Events.mouse(up, at: point, button: cgButton, clickState: Int64(n)))
        }
        try postGuarded(targetPID: pid, source: front, events)
        return .done
    }

    /// The smallest enabled element under the point (or its nearest ancestor that can do it): left = AXPress, or
    /// focus for a text input; right = AXShowMenu. Only when the app's own hit-test at `point` (screen points, no
    /// cursor) agrees that this element is on top there (review I-3). Anything else needs the real cursor.
    private func backgroundClick(_ snap: Snapshot, x: Double, y: Double, at point: CGPoint, button: MouseButton,
                                 count: Int) throws -> ActionOutcome {
        guard count == 1 else {
            throw needsCursor("a double click")
        }
        guard let id = pickElement(x: x, y: y, items: snap.items) else {
            throw needsCursor("a point with no enabled accessibility element")
        }
        _ = try checkedElement(snap, id)
        var hit: AXUIElement?
        let answered = AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(snap.pid), Float(point.x),
                                                        Float(point.y), &hit) == .success
        guard hitTestAgrees(hit: answered ? hit : nil, picked: snap.elements[id], parent: AX.parent,
                            same: { CFEqual($0, $1) }) else {
            throw needsCursor("this spot (the app shows something else on top of the element there)")
        }
        var candidate: AXUIElement? = snap.elements[id]
        var hops = 0
        while let element = candidate, hops <= 3 {
            let actions = actionNames(element)
            if button == .right, actions.contains(kAXShowMenuAction) {
                return try perform(element, kAXShowMenuAction)
            }
            if button == .left {
                // A password field may be focused too (for type_secret); focusing types nothing.
                if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"].contains(AX.role(element)) {
                    guard AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
                        throw needsCursor("this text field")
                    }
                    return .done
                }
                if actions.contains(kAXPressAction) {
                    return try perform(element, kAXPressAction)
                }
            }
            if CFEqual(element, snap.window) { break }
            candidate = AX.parent(element)
            hops += 1
        }
        throw needsCursor("this spot (nothing there can be pressed through accessibility)")
    }

    /// Only into a text input of the observed window (`requireTypingTarget`, checked again before every chunk).
    /// Tries `AXSelectedText`; when it took effect (success, or the value changed to hold the text even with an
    /// error code, as Telegram does) it stops there — typing again could send the text twice (review I6).
    /// Else Unicode key events to the app's own queue. Never uses the clipboard, never takes the front.
    public func typeText(app: String, text: String) throws {
        try requireAccessibility()
        try refuseSecureInput()
        let process = try apps.single(app)
        if let focused = try requireTypingTarget(process) {
            let before = AX.attr(focused, kAXValueAttribute) as? String
            let set = AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, text as CFString) == .success
            if set { return }   // no waiting when the call itself says it worked
            if axInsertTookEffect(setSucceeded: false, before: before, after: settledValue(focused, before: before), text: text) {
                return
            }
        }
        for chunk in unicodeChunks(text) {
            _ = try requireTypingTarget(process)
            AppEvents.unicode(process.processIdentifier, chunk)
        }
    }

    /// Only into the focused password field of the observed window (`requirePasswordTarget`); the file is read
    /// after that check and the same field is checked again before every chunk. Secure keyboard input is not
    /// refused here: a focused password field turns it on. The field's value is never read: whether the secret went
    /// in is judged from its caret and character count only (`secretInsert`), never from the app's answer — a macOS
    /// password field answers success to AXSelectedText and inserts nothing (live check 2026-11-29). AXSelectedText
    /// only where it is settable, then key events to the app's own queue only when the field did not change, once
    /// (`secretNextStep`); not in → `not_typed`. Never uses the clipboard, never takes the front, never logs or
    /// returns the value.
    public func typeSecret(app: String, secret read: () throws -> SecretValue) throws {
        try requireAccessibility()
        let process = try apps.single(app)
        let field = try requirePasswordTarget(process, same: nil)
        try checkSecretMarksReadable(marks(field))
        let secret = try read()
        try secret.withString { value in
            let length = value.utf16.count
            var before = marks(field)
            try checkSecretMarksReadable(before)
            var keysTried = false
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success,
               settable.boolValue {
                AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, value as CFString)
            } else {
                try typeKeys(value, process, field)
                keysTried = true
            }
            while true {
                let after = settledMarks(field, before: before, length: length, wait: keysTried ? 1_000_000 : 300_000)
                switch secretNextStep(secretInsert(before: before, after: after, length: length), keysTried: keysTried) {
                case .done:
                    return
                case .fail(let error):
                    throw error
                case .typeKeys:
                    before = after
                    try typeKeys(value, process, field)
                    keysTried = true
                }
            }
        }
    }

    /// Unicode key events to the app's own queue, the same password field checked before every chunk.
    private func typeKeys(_ value: String, _ process: NSRunningApplication, _ field: AXUIElement) throws {
        for chunk in unicodeChunks(value) {
            _ = try requirePasswordTarget(process, same: field)
            AppEvents.unicode(process.processIdentifier, chunk)
        }
    }

    /// Caret, selection length and character count of a field — never its value.
    private func marks(_ field: AXUIElement) -> PasswordFieldMarks {
        var caret: Int?
        var selected: Int?
        if let value = AX.attr(field, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &range) {
                caret = range.location
                selected = range.length
            }
        }
        return PasswordFieldMarks(count: AX.attr(field, kAXNumberOfCharactersAttribute) as? Int, caret: caret, selected: selected)
    }

    /// The marks once the secret shows as typed, or after `wait` microseconds: apps apply an insertion a moment later.
    private func settledMarks(_ field: AXUIElement, before: PasswordFieldMarks, length: Int, wait: Int) -> PasswordFieldMarks {
        var now = marks(field)
        var waited = 0
        while secretInsert(before: before, after: now, length: length) != .typed && waited < wait {
            usleep(50_000)
            waited += 50_000
            now = marks(field)
        }
        return now
    }

    /// The value after an AXSelectedText set: some apps apply it a moment later, so wait up to 0.3 s for a change.
    private func settledValue(_ element: AXUIElement, before: String?) -> String? {
        var after = AX.attr(element, kAXValueAttribute) as? String
        var waited = 0
        while after == before && waited < 300_000 {
            usleep(50_000)
            waited += 50_000
            after = AX.attr(element, kAXValueAttribute) as? String
        }
        return after
    }

    /// One key chord to the app's own queue, only while its keyboard focus is in the observed window (review C-1).
    /// Copy/cut/paste refused; printable keys only into a text input, never a password field (review I2, I-4).
    public func key(app: String, combo: KeyCombo) throws {
        try requireAccessibility()
        if touchesClipboard(combo) {
            throw ToolError(code: "bad_args", message: "copy, cut and paste keys are refused (no clipboard use)")
        }
        let process = try apps.single(app)
        let pid = process.processIdentifier
        if isPrintableKey(combo) {
            _ = try requireTypingTarget(process)
        } else {
            try requireKeyboardWindow(process, focused: focusedElement(pid))
        }
        AppEvents.key(pid, combo.keyCode, down: true, flags: combo.flags)
        AppEvents.key(pid, combo.keyCode, down: false, flags: combo.flags)
    }

    /// Background: page up/down actions on the largest scroll area of the observed (else first) window,
    /// `amount` pixels → whole pages, positive = up. Without such an area: real wheel with `--allow-cursor`,
    /// else needs_cursor.
    public func scroll(app: String, amount: Int) throws {
        try requireAccessibility()
        let process = try apps.single(app)
        let pid = process.processIdentifier
        let snap = lastSnapshot[key(process)].flatMap { $0.pid == pid ? $0 : nil }
        guard let window = snap?.window ?? AX.windows(pid).first, let frame = AX.frame(window),
              frame.width > 0, frame.height > 0 else {
            throw ToolError(code: "no_window", message: "app has no open window")
        }
        if scrollByPages(in: window, amount: amount) {
            return
        }
        guard allowCursor else {
            throw needsCursor("this window (no accessible scroll bar)")
        }
        let centre = CGPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        try ensureFront(targetPID: pid, activate: { activateApp(pid, window: window) }, source: front)
        try requireOwner(pid, window: window, at: centre)
        try postGuarded(targetPID: pid, source: front, [
            Events.mouse(.mouseMoved, at: centre, button: .left),
            Events.scroll(amount, at: centre),
        ])
    }

    /// Live check 2026-11-17 (back window): setting the scroll bar value answered success but did not move,
    /// wheel events sent to the app did nothing, and the page actions moved while answering an error code.
    /// So the page actions are used and the answer code is ignored; the caller re-observes to see the result.
    private func scrollByPages(in window: AXUIElement, amount: Int) -> Bool {
        let down = "AXScrollDownByPage", up = "AXScrollUpByPage"
        let areas = AX.walk(window, limit: 800).filter {
            AX.string($0, kAXRoleAttribute) == "AXScrollArea" && Set(actionNames($0)).isSuperset(of: [down, up])
        }
        let sized = areas.compactMap { area -> (AXUIElement, WindowFrame)? in AX.frame(area).map { (area, $0) } }
        guard let (area, visible) = sized.max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height }) else {
            return false
        }
        let pages = scrollPages(amount: amount, visible: visible.height)
        for _ in 0..<abs(pages) {
            AXUIElementPerformAction(area, (pages > 0 ? up : down) as CFString)
        }
        return true
    }

    // MARK: Helpers

    /// The snapshot `generation` of this app, still for the same process and the same window frame.
    private func current(_ process: NSRunningApplication, _ generation: Int) throws -> Snapshot {
        guard let snap = lastSnapshot[key(process)], snap.generation == generation,
              snap.pid == process.processIdentifier else {
            throw ToolError(code: "stale_snapshot", message: "snapshot \(generation) is not the latest observe of this app")
        }
        guard let frame = AX.frame(snap.window),
              abs(frame.x - snap.scale.frame.x) < 2, abs(frame.y - snap.scale.frame.y) < 2,
              abs(frame.width - snap.scale.frame.width) < 2, abs(frame.height - snap.scale.frame.height) < 2 else {
            throw ToolError(code: "stale_snapshot", message: "the window moved, resized or closed since observe")
        }
        return snap
    }

    /// Element `id` of the snapshot if it still looks and sits as observed and both its contexts, read again from
    /// their stored roots, are unchanged (review I-1); else `stale_snapshot`.
    private func checkedElement(_ snap: Snapshot, _ id: Int) throws -> AXUIElement {
        guard id >= 0, id < snap.elements.count else {
            throw ToolError(code: "bad_args", message: "element_id is not in snapshot \(snap.generation)")
        }
        guard AX.fingerprint(AX.read(snap.elements[id])) == snap.fingerprints[id],
              contextsStillMatch(snap.contexts[id], walked: snap.elements, children: AX.children,
                                 line: { AX.read($0).line }) else {
            throw ToolError(code: "stale_snapshot", message: "that element or the items around it changed; observe again")
        }
        return snap.elements[id]
    }

    private func perform(_ element: AXUIElement, _ action: String) throws -> ActionOutcome {
        try actionOutcome(axError: AXUIElementPerformAction(element, action as CFString).rawValue, action: action)
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    private func focusedElement(_ pid: pid_t) -> AXUIElement? {
        element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }

    private func element(_ owner: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = AX.attr(owner, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Where typed characters would land: no secure keyboard input, keyboard focus in the observed window,
    /// focused element a text input. Returns the focused element (nil when it cannot be read).
    private func requireTypingTarget(_ process: NSRunningApplication) throws -> AXUIElement? {
        try refuseSecureInput()
        let focused = focusedElement(process.processIdentifier)
        try requireKeyboardWindow(process, focused: focused)
        try checkTypingTarget(focusedRole: focused.map(AX.role))
        return focused
    }

    /// Where a secret may be typed: keyboard focus in the observed window, focused element a password field
    /// (`checkSecretTarget`; unreadable focus refused) and, once typing started, still the same field.
    private func requirePasswordTarget(_ process: NSRunningApplication, same field: AXUIElement?) throws -> AXUIElement {
        let focused = focusedElement(process.processIdentifier)
        try requireKeyboardWindow(process, focused: focused)
        try checkSecretTarget(focusedRole: focused.map(AX.role))
        guard let focused, field.map({ CFEqual($0, focused) }) ?? true else {
            throw ToolError(code: "not_password_field",
                            message: "keyboard focus left the password field while typing; the rest was not typed")
        }
        return focused
    }

    /// The focused element's window and the app's focused window (main window only when neither can be read)
    /// must be the window of the last observe (review C-1).
    private func requireKeyboardWindow(_ process: NSRunningApplication, focused: AXUIElement?) throws {
        let pid = process.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        var focusWindows = [focused.flatMap { element($0, kAXWindowAttribute) },
                            element(app, kAXFocusedWindowAttribute)].compactMap { $0 }
        if focusWindows.isEmpty, let main = element(app, kAXMainWindowAttribute) {
            focusWindows.append(main)
        }
        let observed = lastSnapshot[key(process)].flatMap { $0.pid == pid ? $0.window : nil }
        try checkKeyboardWindow(focusWindows: focusWindows, observed: observed, windowCount: AX.windows(pid).count,
                                same: { CFEqual($0, $1) })
    }

    private func needsCursor(_ what: String) -> ToolError {
        ToolError(code: "needs_cursor",
                  message: "\(what) needs the real cursor; mac-hands leaves your cursor alone unless started with --allow-cursor")
    }

    func key(_ process: NSRunningApplication) -> String {
        (process.bundleIdentifier ?? "pid-\(process.processIdentifier)").lowercased()
    }

    private func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw ToolError(code: "permission_required", message: "Accessibility permission is off for this program")
        }
    }

    private func refuseSecureInput() throws {
        if IsSecureEventInputEnabled() {
            throw ToolError(code: "secure_input", message: "secure keyboard input is on: a password field is active in some app (maybe the one in front); nothing is typed until it ends")
        }
    }

    private func jsonText(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
