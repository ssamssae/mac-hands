import Foundation

/// Which process owns the front window right now.
public protocol FrontmostSource {
    func frontmostPID() -> pid_t
}

/// Makes `targetPID` the front app: when it is not front, `activate` once and wait up to `wait` seconds.
/// Still not front (another app took the front, e.g. a bot window) → `front_app_changed`; nothing is posted.
public func ensureFront(
    targetPID: pid_t,
    activate: () -> Void,
    source: FrontmostSource,
    wait: Double = 1.0,
    sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
) throws {
    if source.frontmostPID() == targetPID {
        return
    }
    activate()
    let step = 0.05
    var waited = 0.0
    while source.frontmostPID() != targetPID {
        guard waited + step <= wait + 1e-9 else {
            throw ToolError(code: "front_app_changed", message: "another app is in front; nothing was done")
        }
        sleep(step)
        waited += step
    }
}

/// Front-app check right before one event.
public func checkFront(targetPID: pid_t, source: FrontmostSource) throws {
    guard source.frontmostPID() == targetPID else {
        throw ToolError(code: "front_app_changed", message: "another app came to the front; the rest was not sent")
    }
}

/// Posts events in order, checking the front app before each one; stops at the first change.
public func postGuarded(targetPID: pid_t, source: FrontmostSource, _ events: [() -> Void]) throws {
    for event in events {
        try checkFront(targetPID: targetPID, source: source)
        event()
    }
}
