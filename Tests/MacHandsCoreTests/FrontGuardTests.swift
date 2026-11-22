import Foundation
import MacHandsCore
import XCTest

final class FrontGuardTests: XCTestCase {
    private final class FakeFront: FrontmostSource {
        var current: pid_t
        init(_ current: pid_t) { self.current = current }
        func frontmostPID() -> pid_t { current }
    }

    // Another automation can bring its own app to the front at any moment (seen: every 20 s).
    func testInputRefusedWhenFrontAppChanges() {
        let front = FakeFront(5)
        var activated = false
        var slept = 0.0
        let code = errorCode {
            try ensureFront(targetPID: 7, activate: { activated = true; front.current = 9 }, source: front, wait: 1.0,
                            sleep: { slept += $0 })
        }
        XCTAssertEqual(code, "front_app_changed")
        XCTAssertTrue(activated)
        XCTAssertLessThanOrEqual(slept, 1.0 + 1e-9)
    }

    func testEnsureFrontPassesWhenTargetFront() throws {
        let front = FakeFront(7)
        var activated = false
        try ensureFront(targetPID: 7, activate: { activated = true }, source: front, sleep: { _ in })
        XCTAssertFalse(activated)

        let behind = FakeFront(5)
        try ensureFront(targetPID: 7, activate: { behind.current = 7 }, source: behind, sleep: { _ in })
        XCTAssertEqual(behind.current, 7)
    }

    func testEventsStopWhenFocusStolenMidway() {
        let front = FakeFront(7)
        var posted = 0
        let code = errorCode {
            try postGuarded(targetPID: 7, source: front, [
                { posted += 1; front.current = 9 },
                { posted += 1 },
            ])
        }
        XCTAssertEqual(code, "front_app_changed")
        XCTAssertEqual(posted, 1)
    }

    // docs/design.md: optional outside lock file (another automation's flock).
    func testActionLockHoldsExternalLockToo() throws {
        let dir = try makeTempDir()
        let own = dir.appendingPathComponent("lock")
        let outside = dir.appendingPathComponent("action.lock")
        let holder = open(outside.path, O_CREAT | O_RDWR, 0o600)
        defer { close(holder) }
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        let lock = ActionLock(paths: [own, outside])
        XCTAssertEqual(errorCode { try lock.withLock { } }, "busy")
        flock(holder, LOCK_UN)
        XCTAssertEqual(try lock.withLock { 42 }, 42)
        // The own lock was released after the failed attempt.
        XCTAssertEqual(try ActionLock(path: own).withLock { 1 }, 1)
    }

    // Review I-7: observe and wait_for_text (up to 30 s) only look. They hold mac-hands' own lock but not the
    // outside lock, so another automation is not kept busy meanwhile.
    func testLookOnlyToolsSkipTheExternalLock() throws {
        for tool in ["observe", "wait_for_text"] {
            XCTAssertFalse(holdsExternalLock(tool: tool), tool)
        }
        for tool in ["open_app", "press", "click", "type_text", "key", "scroll"] {
            XCTAssertTrue(holdsExternalLock(tool: tool), tool)
        }
        let dir = try makeTempDir()
        let own = dir.appendingPathComponent("lock")
        let outside = dir.appendingPathComponent("action.lock")
        let server = MCPServer(backend: FakeBackend(), guardRail: AllowAllGuard(),
                               lock: ActionLock(paths: [own], external: [outside]))
        let holder = open(outside.path, O_CREAT | O_RDWR, 0o600)
        defer { close(holder) }
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        let observed = try callTool(server, "observe", #"{"app":"Notes"}"#)
        XCTAssertFalse(observed.0, observed.1)
        let waited = try callTool(server, "wait_for_text", #"{"app":"Notes","text":"x","appear":false}"#)
        XCTAssertFalse(waited.0, waited.1)
        let scrolled = try callTool(server, "scroll", #"{"app":"Notes","amount":3}"#)
        XCTAssertTrue(scrolled.0)
        XCTAssertTrue(scrolled.1.hasPrefix("busy"), scrolled.1)
        flock(holder, LOCK_UN)
        // The own lock still covers looking.
        let busy = try ActionLock(path: own).withLock { try callTool(server, "observe", #"{"app":"Notes"}"#) }
        XCTAssertTrue(busy.1.hasPrefix("busy"), busy.1)
    }
}
