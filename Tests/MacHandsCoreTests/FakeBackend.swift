import Foundation
import MacHandsCore

public final class FakeBackend: Backend {
    public var forcedError: ToolError?
    public private(set) var lastSnapshot: [String: Int] = [:]
    public var imagePNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ])

    public init() {}

    public func openApp(_ app: String) throws -> String {
        try failIfForced()
        return app
    }

    public func observe(app: String, window: Int, maxElements: Int) throws -> Observation {
        try failIfForced()
        _ = (window, maxElements)
        let next = (lastSnapshot[app] ?? 0) + 1
        lastSnapshot[app] = next
        return Observation(
            snapshot: next,
            imagePNG: imagePNG,
            width: 2,
            height: 2,
            elementsJSON: "[]",
            ocrUsed: false,
            windowTitles: ["Fake window", "Second"]
        )
    }

    public private(set) var lastFocusWindow: Int?

    public func focusWindow(app: String, window: Int) throws -> String {
        try failIfForced()
        _ = app
        lastFocusWindow = window
        return #"{"window":0}"#
    }

    /// What `press` and `click` answer once the snapshot matches.
    public var outcome = ActionOutcome.done

    public func press(app: String, elementID: Int, snapshot: Int) throws -> ActionOutcome {
        try failIfForced()
        _ = elementID
        guard lastSnapshot[app] == snapshot else {
            throw ToolError(
                code: "stale_snapshot",
                message: "snapshot does not match the latest observe"
            )
        }
        return outcome
    }

    public func click(
        app: String,
        x: Double,
        y: Double,
        button: MouseButton,
        count: Int,
        snapshot: Int
    ) throws -> ActionOutcome {
        try failIfForced()
        _ = (x, y, button, count)
        guard lastSnapshot[app] == snapshot else {
            throw ToolError(
                code: "stale_snapshot",
                message: "snapshot does not match the latest observe"
            )
        }
        return outcome
    }

    /// Role of the element with keyboard focus (`AX.role` form); nil = cannot be read.
    public var focusedRole: String? = "AXTextField"

    public func typeText(app: String, text: String) throws {
        try failIfForced()
        try checkTypingTarget(focusedRole: focusedRole)
        _ = (app, text.utf16.count)
    }

    /// How often `typeSecret` read its file, and what it typed (tests only: proves the right value went in).
    public private(set) var secretReads = 0
    public private(set) var typedSecret: String?

    public func typeSecret(app: String, secret read: () throws -> SecretValue) throws {
        try failIfForced()
        _ = app
        try checkSecretTarget(focusedRole: focusedRole)
        secretReads += 1
        typedSecret = try read().withString { $0 }
    }

    public private(set) var lastKey: KeyCombo?

    public func key(app: String, combo: KeyCombo) throws {
        try failIfForced()
        _ = app
        lastKey = combo
    }

    public func scroll(app: String, amount: Int) throws {
        try failIfForced()
        _ = (app, amount)
    }

    public func waitForText(
        app: String,
        text: String,
        appear: Bool,
        timeout: Double
    ) throws -> String {
        try failIfForced()
        _ = (app, text.utf16.count, timeout)
        return appear ? "found" : "gone"
    }

    private func failIfForced() throws {
        if let forcedError {
            throw forcedError
        }
    }
}
