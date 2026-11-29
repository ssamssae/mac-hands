import Foundation
import MacHandsCore
import XCTest

/// type_secret through the server: the value reaches the backend and nothing else — not the
/// answer, not an error, not the action log. Secret files sit in a temporary folder passed as the secret root.
final class TypeSecretServerTests: XCTestCase {
    private var dir: URL!
    private var secrets: URL!
    private var logURL: URL!
    private var backend: FakeBackend!
    private var server: MCPServer!
    /// 17 characters; never in an answer or the log, nor its length in an answer.
    private let secret = "Zk7-secret value!"

    override func setUpWithError() throws {
        dir = try makeTempDir()
        secrets = dir.appendingPathComponent("secrets")
        try FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        logURL = dir.appendingPathComponent("log/actions.log")
        backend = FakeBackend()
        backend.focusedRole = "AXSecureTextField"
        server = makeServer(guardRail: AllowAllGuard())
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeServer(guardRail: any ToolGuard, lock: ActionLock? = nil) -> MCPServer {
        MCPServer(backend: backend, guardRail: guardRail, lock: lock, log: ActionLog(url: logURL),
                  secretRoots: [secrets.path])
    }

    private func secretFile(_ name: String, _ text: String, mode: Int = 0o600, in folder: URL? = nil) throws -> String {
        let url = (folder ?? secrets).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    /// One `tools/call`: (isError, first text, the whole reply line).
    private func call(_ arguments: [String: Any], tool: String = "type_secret", on server: MCPServer? = nil)
        throws -> (isError: Bool, text: String, raw: String) {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                      "params": ["name": tool, "arguments": arguments]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let raw = try XCTUnwrap((server ?? self.server).handle(line: line))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let result = try XCTUnwrap(root["result"] as? [String: Any], raw)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return ((result["isError"] as? Bool) ?? false, content.compactMap { $0["text"] as? String }.first ?? "", raw)
    }

    /// The reply holds neither the secret nor its length.
    private func assertNoLeak(_ raw: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(raw.contains(secret), raw, file: file, line: line)
        XCTAssertFalse(raw.contains(String(secret.count)), raw, file: file, line: line)
    }

    private func logEntries() throws -> [[String: Any]] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        XCTAssertFalse(text.contains(secret), text)
        return try text.split(separator: "\n").map {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testTypesTheFileValueAndAnswersWithoutIt() throws {
        let plain = try secretFile("login.txt", secret + "\n")
        let typed = try call(["app": "Notes", "source": plain])
        XCTAssertFalse(typed.isError, typed.text)
        XCTAssertEqual(typed.text, #"{"ok":true,"typed":true}"#)
        assertNoLeak(typed.raw)
        XCTAssertEqual(backend.typedSecret, secret, "the file value, minus its newline, reached the backend")

        let json = try secretFile("account.json", "{\"user\":\"someone\",\"password\":\"\(secret)\"}")
        let fromJSON = try call(["app": "Notes", "source": json, "key": "password"])
        XCTAssertEqual(fromJSON.text, #"{"ok":true,"typed":true}"#)
        assertNoLeak(fromJSON.raw)
        XCTAssertEqual(backend.typedSecret, secret)

        let entries = try logEntries()
        XCTAssertEqual(entries.count, 2)
        for (entry, (source, key)) in zip(entries, [(plain, nil), (json, "password")] as [(String, String?)]) {
            XCTAssertEqual(Set(entry.keys), ["ts", "tool", "app", "ok", "error", "chars", "source", "key"])
            XCTAssertEqual(entry["tool"] as? String, "type_secret")
            XCTAssertEqual(entry["app"] as? String, "Notes")
            XCTAssertEqual(entry["ok"] as? Bool, true)
            XCTAssertTrue(entry["chars"] is NSNull, "no length for a secret")
            XCTAssertEqual(entry["source"] as? String, source)
            XCTAssertEqual(entry["key"] as? String, key)
            if key == nil { XCTAssertTrue(entry["key"] is NSNull) }
        }
    }

    func testRefusesAFieldThatIsNotAPasswordFieldBeforeReadingTheFile() throws {
        let path = try secretFile("login.txt", secret)
        for role in ["AXTextField", "AXTextArea", nil] as [String?] {
            backend.focusedRole = role
            let refused = try call(["app": "Notes", "source": path])
            XCTAssertTrue(refused.isError, String(describing: role))
            XCTAssertTrue(refused.text.hasPrefix("not_password_field"), refused.text)
            assertNoLeak(refused.raw)
        }
        XCTAssertEqual(backend.secretReads, 0, "the file is not read when the target is wrong")
        XCTAssertNil(backend.typedSecret)
        XCTAssertEqual(try logEntries().map { $0["error"] as? String }, Array(repeating: "not_password_field", count: 3))
    }

    func testFileErrorsSayOnlyTheRule() throws {
        let other = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: other) }
        let cases: [([String: Any], String)] = [
            (["source": try secretFile("loose.txt", secret, mode: 0o644)], "secret_permissions"),
            (["source": try secretFile("away.txt", secret, in: other)], "secret_outside_root"),
            (["source": try secretFile("two.txt", secret + "\n" + secret)], "secret_multiline"),
            (["source": try secretFile("a.json", "{\"password\":\"\(secret)\"}"), "key": "pin"], "secret_key_missing"),
            (["source": secrets.path + "/missing.txt"], "secret_unreadable"),
        ]
        for (arguments, code) in cases {
            let refused = try call(arguments.merging(["app": "Notes"]) { $1 })
            XCTAssertTrue(refused.isError, code)
            XCTAssertTrue(refused.text.hasPrefix(code + ":"), "\(code) ← \(refused.text)")
            assertNoLeak(refused.raw)
        }
        XCTAssertNil(backend.typedSecret)
        XCTAssertEqual(try logEntries().map { $0["error"] as? String }, cases.map { $0.1 })
    }

    func testTakesNoTextArgument() throws {
        let path = try secretFile("login.txt", secret)
        let cases: [[String: Any]] = [
            ["app": "Notes", "source": path, "text": secret],
            ["app": "Notes", "source": path, "value": secret],
            ["app": "Notes", "text": secret],
            ["app": "Notes", "source": "login.txt"],
            ["app": "Notes", "source": path, "key": "password"],
            ["app": "Notes", "source": secrets.path + "/a.json"],
            ["app": "Notes", "source": 7],
        ]
        for arguments in cases {
            let refused = try call(arguments)
            XCTAssertTrue(refused.isError)
            XCTAssertTrue(refused.text.hasPrefix("bad_args"), refused.text)
            XCTAssertFalse(refused.raw.contains(secret), refused.raw)
        }
        XCTAssertEqual(backend.secretReads, 0)
        XCTAssertEqual(try logEntries().count, 0, "a call that fails validation is not logged")
    }

    func testTypeTextStillRefusesPasswordFields() throws {
        let refused = try call(["app": "Notes", "text": "abc"], tool: "type_text")
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.hasPrefix("secure_input"), refused.text)
        backend.focusedRole = "AXTextField"
        XCTAssertFalse(try call(["app": "Notes", "text": "abc"], tool: "type_text").isError)
    }

    // Allow list, hard deny, stop switch and the one-action lock apply as for type_text, before the file is read.
    func testGuardsApplyBeforeTheFileIsRead() throws {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notes")
        let keychain = AppRef(bundleID: "com.apple.keychainaccess", name: "Keychain Access")
        let mail = AppRef(bundleID: "com.apple.mail", name: "Mail")
        let resolver = FixedResolver(map: ["notes": [notes], "keychain access": [keychain], "mail": [mail]])
        let stop = dir.appendingPathComponent("STOP")
        let lockPath = dir.appendingPathComponent("lock")
        let guarded = makeServer(guardRail: Policy(allow: ["Notes", "Keychain Access"], stopFile: stop, resolver: resolver),
                                 lock: ActionLock(path: lockPath))
        let path = try secretFile("login.txt", secret)

        XCTAssertTrue(try call(["app": "Keychain Access", "source": path], on: guarded).text.hasPrefix("hard_denied"))
        XCTAssertTrue(try call(["app": "Mail", "source": path], on: guarded).text.hasPrefix("not_allowed"))
        XCTAssertTrue(try call(["app": "Safari", "source": path], on: guarded).text.hasPrefix("app_not_running"))
        FileManager.default.createFile(atPath: stop.path, contents: nil)
        XCTAssertTrue(try call(["app": "Notes", "source": path], on: guarded).text.hasPrefix("stopped"))
        try FileManager.default.removeItem(at: stop)

        let other = open(lockPath.path, O_CREAT | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(other, 0)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(try call(["app": "Notes", "source": path], on: guarded).text.hasPrefix("busy"))
        flock(other, LOCK_UN)
        close(other)
        XCTAssertEqual(backend.secretReads, 0, "no guard let the file be read")

        let typed = try call(["app": "Notes", "source": path], on: guarded)
        XCTAssertFalse(typed.isError, typed.text)
        XCTAssertEqual(backend.secretReads, 1)
    }

    func testToolListSaysPathOnlyAndPasswordFieldOnly() throws {
        let reply = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        let tools = try XCTUnwrap((root["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "type_secret" })
        let description = try XCTUnwrap(tool["description"] as? String)
        for phrase in ["only the file's path", "password field", "never returned or logged"] {
            XCTAssertTrue(description.contains(phrase), phrase)
        }
        let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertEqual(Set(properties.keys), ["app", "source", "key"], "no text argument")
        XCTAssertEqual(schema["required"] as? [String], ["app", "source"])
    }
}
