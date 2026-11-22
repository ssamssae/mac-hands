import Foundation

/// One look at the screen for `wait_for_text`.
public enum TextSighting: Equatable, Sendable {
    /// On screen; the value says how it was found (`"ax"` or `"ocr"`).
    case seen(String)
    /// Checked and not on screen.
    case notSeen
    /// Could not tell: windows unreadable or not capturable, or text recognition still starting.
    case unknown
}

/// One look of `wait_for_text` (review I-6). `windows` nil = the app's window list could not be read (busy, in a
/// menu loop): unknown, never "gone". Accessibility texts of all windows first; then text recognition of the
/// window of the last observe while it is open, else of every window. Not seen only when every window looked at
/// was read; one that could not be (`.unknown`) makes the look unknown.
public func lookForText<W>(windows: [W]?, observed: W?, same: (W, W) -> Bool, inAccessibility: ([W]) -> Bool,
                           recognize: (W) throws -> TextSighting) rethrows -> TextSighting {
    guard let windows else {
        return .unknown
    }
    if inAccessibility(windows) {
        return .seen("ax")
    }
    let looked = observed.flatMap { observed in windows.first { same($0, observed) } }.map { [$0] } ?? windows
    var sighting = TextSighting.notSeen
    for window in looked {
        switch try recognize(window) {
        case .seen(let foundBy):
            return .seen(foundBy)
        case .unknown:
            sighting = .unknown
        case .notSeen:
            break
        }
    }
    return sighting
}

/// Looks every 0.5 s until the text appears (or, with `appear: false`, is confirmed gone) or `timeout` passes.
/// Each look gets the time left (at least 1 s), so one slow look cannot stretch the wait far past `timeout`.
public func waitForSighting(
    appear: Bool,
    timeout: Double,
    now: () -> Date = Date.init,
    sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
    look: (_ budget: Double) throws -> TextSighting
) throws -> String {
    let deadline = now().addingTimeInterval(timeout)
    while true {
        let sighting = try look(Swift.max(deadline.timeIntervalSince(now()), 1))
        switch (appear, sighting) {
        case (true, .seen(let foundBy)):
            return JSONValue.object(["status": .string("found"), "found_by": .string(foundBy)]).compactJSON()
        case (false, .notSeen):
            return JSONValue.object(["status": .string("gone")]).compactJSON()
        default:
            break
        }
        if now() >= deadline {
            let reason = sighting == .unknown
                ? "could not read the window (app busy, window not on screen, or text recognition still starting: about 30 s on first use after install); try again"
                : (appear ? "text did not appear" : "text is still on screen")
            throw ToolError(code: "timeout", message: "\(reason) (\(timeout) s)")
        }
        sleep(0.5)
    }
}
