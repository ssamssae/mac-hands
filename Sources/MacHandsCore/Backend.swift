import Foundation

public enum ToolContent: Equatable, Sendable {
    case text(String)
    case imagePNG(Data)
}

/// Failure returned to the client as `isError` text `"<code>: <message>"`.
/// Codes: not_allowed, hard_denied, app_not_running, stale_snapshot,
/// point_outside_target, front_app_changed, secure_input, busy, stopped,
/// timeout, bad_args, permission_required, no_window, needs_cursor, focus_unchanged,
/// not_password_field, not_typed and the `secret_*` codes of `SecretFileReader` (type_secret).
public struct ToolError: Error, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct Observation: Equatable, Sendable {
    public let snapshot: Int
    public let imagePNG: Data
    public let width: Int
    public let height: Int
    public let elementsJSON: String
    public let ocrUsed: Bool
    /// Titles of all windows of the app, in `window` index order.
    public let windowTitles: [String]

    public init(
        snapshot: Int,
        imagePNG: Data,
        width: Int,
        height: Int,
        elementsJSON: String,
        ocrUsed: Bool,
        windowTitles: [String] = []
    ) {
        self.snapshot = snapshot
        self.imagePNG = imagePNG
        self.width = width
        self.height = height
        self.elementsJSON = elementsJSON
        self.ocrUsed = ocrUsed
        self.windowTitles = windowTitles
    }
}

public enum MouseButton: String, Equatable, Sendable {
    case left
    case right
}

/// Virtual key plus modifier flags. Combo strings are checked for type here and parsed later.
public struct KeyCombo: Equatable, Sendable {
    public var keyCode: UInt16
    public var flags: UInt64

    public init(keyCode: UInt16, flags: UInt64) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// What `press` / `click` know after sending the action (review I-5).
public enum ActionOutcome: Equatable, Sendable {
    /// The app answered that it was done.
    case done
    /// Sent, but the app did not answer in time. A menu or dialog the action opened keeps the app from
    /// answering, so it may well have happened: a retry could press twice.
    case unconfirmed

    /// Tool result text.
    public var text: String {
        switch self {
        case .done:
            return "ok"
        case .unconfirmed:
            return "sent, result unknown: the app did not answer in time (a menu or dialog may have opened); observe to check before trying again"
        }
    }
}

/// The outcome of an accessibility action from its `AXError` raw value: 0 success; -25204
/// `kAXErrorCannotComplete` = sent, no answer in time; -25202 `kAXErrorInvalidUIElement` = element gone.
public func actionOutcome(axError: Int32, action: String) throws -> ActionOutcome {
    switch axError {
    case 0:
        return .done
    case -25204:
        return .unconfirmed
    case -25202:
        throw ToolError(code: "stale_snapshot", message: "that element is gone; observe again")
    default:
        throw ToolError(code: "bad_args", message: "element cannot do \(action) (AX error \(axError))")
    }
}

public protocol Backend {
    func openApp(_ app: String) throws -> String
    func observe(app: String, window: Int, maxElements: Int) throws -> Observation
    /// Make window `window` the app's main and focused window without bringing the app to the front.
    func focusWindow(app: String, window: Int) throws -> String
    func press(app: String, elementID: Int, snapshot: Int) throws -> ActionOutcome
    func click(app: String, x: Double, y: Double, button: MouseButton, count: Int, snapshot: Int) throws -> ActionOutcome
    func typeText(app: String, text: String) throws
    /// Type a secret into the focused password field. `secret` reads the file; call it only after the target
    /// checks passed, and release the value as soon as it is typed.
    func typeSecret(app: String, secret: () throws -> SecretValue) throws
    func key(app: String, combo: KeyCombo) throws
    func scroll(app: String, amount: Int) throws
    func waitForText(app: String, text: String, appear: Bool, timeout: Double) throws -> String
}

public protocol ToolGuard {
    func check(tool: String, app: String?) throws
}
