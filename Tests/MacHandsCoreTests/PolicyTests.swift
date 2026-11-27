import Foundation
import MacHandsCore
import XCTest

final class PolicyTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try makeTempDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func policy(_ allow: [String], _ resolver: AppResolver) -> Policy {
        Policy(allow: allow, stopFile: dir.appendingPathComponent("STOP"), resolver: resolver)
    }

    private let telegram = AppRef(bundleID: "ru.keepcoder.Telegram", name: "Telegram")

    func testHardDenyBeatsAllowFlag() {
        let resolver = FixedResolver(map: ["ghostty": [AppRef(bundleID: "com.mitchellh.ghostty", name: "Ghostty")]])
        XCTAssertEqual(errorCode { try policy(["Ghostty"], resolver).check(tool: "observe", app: "Ghostty") }, "hard_denied")
        XCTAssertEqual(errorCode { try policy(["com.mitchellh.ghostty"], resolver).check(tool: "press", app: "Ghostty") }, "hard_denied")
    }

    func testOpenAppHardDeniedByNameWhenNotRunning() {
        let resolver = FixedResolver(map: [:])
        XCTAssertEqual(errorCode { try policy(["Terminal"], resolver).check(tool: "open_app", app: "Terminal") }, "hard_denied")
        XCTAssertEqual(errorCode { try policy(["com.apple.Terminal"], resolver).check(tool: "open_app", app: "com.apple.Terminal") }, "hard_denied")
    }

    func testSystemSettingsNeedsExplicitAllow() {
        let settings = AppRef(bundleID: "com.apple.systempreferences", name: "System Settings")
        let resolver = FixedResolver(map: ["system settings": [settings], "com.apple.systempreferences": [settings]])
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "observe", app: "System Settings") }, "not_allowed")
        XCTAssertNil(errorCode { try policy(["com.apple.systempreferences"], resolver).check(tool: "observe", app: "System Settings") })
        XCTAssertNil(errorCode { try policy(["System Settings"], resolver).check(tool: "press", app: "com.apple.systempreferences") })
        XCTAssertNil(errorCode { try policy(["System Settings"], FixedResolver(map: [:])).check(tool: "open_app", app: "System Settings") })
    }

    func testKeychainStillHardDenied() {
        let resolver = FixedResolver(map: ["keychain access": [AppRef(bundleID: "com.apple.keychainaccess", name: "Keychain Access")]])
        XCTAssertEqual(errorCode { try policy(["Keychain Access"], resolver).check(tool: "observe", app: "Keychain Access") }, "hard_denied")
    }

    func testNotAllowedApp() {
        let resolver = FixedResolver(map: ["finder": [AppRef(bundleID: "com.apple.finder", name: "Finder")]])
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "observe", app: "Finder") }, "not_allowed")
    }

    func testAllowedAppPassesCaseInsensitive() {
        let resolver = FixedResolver(map: ["telegram": [telegram]])
        XCTAssertNil(errorCode { try policy(["telegram"], resolver).check(tool: "observe", app: "Telegram") })
        XCTAssertNil(errorCode { try policy(["RU.KEEPCODER.TELEGRAM"], resolver).check(tool: "type_text", app: "Telegram") })
    }

    func testAppNotRunningExceptOpenApp() {
        let resolver = FixedResolver(map: [:])
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "observe", app: "Telegram") }, "app_not_running")
        XCTAssertNil(errorCode { try policy(["Telegram"], resolver).check(tool: "open_app", app: "Telegram") })
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "open_app", app: "Notes") }, "not_allowed")
    }

    func testStopFileStopsEverything() throws {
        try Data().write(to: dir.appendingPathComponent("STOP"))
        let resolver = FixedResolver(map: ["telegram": [telegram]])
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "observe", app: "Telegram") }, "stopped")
        XCTAssertEqual(errorCode { try policy(["Telegram"], resolver).check(tool: "open_app", app: "Telegram") }, "stopped")
    }

    func testAmbiguousNameIsBadArgs() {
        let resolver = FixedResolver(map: ["notes": [
            AppRef(bundleID: "com.apple.Notes", name: "Notes"),
            AppRef(bundleID: "com.example.notes", name: "Notes"),
        ]])
        XCTAssertEqual(errorCode { try policy(["Notes"], resolver).check(tool: "observe", app: "Notes") }, "bad_args")
    }

    func testLockBusyWhenHeld() throws {
        let path = dir.appendingPathComponent("lock")
        let first = ActionLock(path: path)
        let second = ActionLock(path: path)
        XCTAssertEqual(errorCode { try first.withLock { try second.withLock {} } }, "busy")
        XCTAssertEqual(try second.withLock { 7 }, 7)
    }

    func testActionLogNeverContainsText() throws {
        let url = dir.appendingPathComponent("logs/actions.log")
        let log = ActionLog(url: url)
        log.record(tool: "type_text", app: "Telegram", ok: true, error: nil, chars: 5)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"chars\":5"), text)
        XCTAssertTrue(text.contains("\"tool\":\"type_text\""), text)
        XCTAssertEqual(text.split(separator: "\n").count, 1)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testFocusWindowHoldsTheExternalLock() {
        // It changes the app's window order, so it is an action, not a look.
        XCTAssertTrue(holdsExternalLock(tool: "focus_window"))
        XCTAssertFalse(holdsExternalLock(tool: "observe"))
    }

    func testServerWrapsCallsInLockAndLog() throws {
        let logURL = dir.appendingPathComponent("actions.log")
        let lockURL = dir.appendingPathComponent("lock")
        let server = MCPServer(
            backend: FakeBackend(),
            guardRail: AllowAllGuard(),
            lock: ActionLock(path: lockURL),
            log: ActionLog(url: logURL)
        )
        let (isError, _) = try callTool(server, "type_text", #"{"app":"Telegram","text":"비밀 글자"}"#)
        XCTAssertFalse(isError)
        let logged = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(logged.contains("비밀"), logged)
        XCTAssertTrue(logged.contains("\"chars\":5"), logged)

        let holder = ActionLock(path: lockURL)
        let busy = try holder.withLock { try callTool(server, "scroll", #"{"app":"Telegram","amount":3}"#) }
        XCTAssertTrue(busy.0)
        XCTAssertTrue(busy.1.hasPrefix("busy"), busy.1)
        XCTAssertTrue(try String(contentsOf: logURL, encoding: .utf8).contains("\"error\":\"busy\""))
    }
}
