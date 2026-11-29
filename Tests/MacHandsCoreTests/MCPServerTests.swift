import Foundation
import MacHandsCore
import XCTest

final class MCPServerTests: XCTestCase {
    private var backend: FakeBackend!
    private var server: MCPServer!

    override func setUp() {
        super.setUp()
        backend = FakeBackend()
        server = MCPServer(backend: backend, guardRail: AllowAllGuard())
    }

    func testInitializeReturnsToolsCapability() throws {
        let requested = "2025-06-18"
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\(requested)","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}
        """))
        let result = try resultObject(reply)
        XCTAssertEqual(result["protocolVersion"] as? String, requested)
        let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
        XCTAssertNotNil(capabilities["tools"])
        let serverInfo = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(serverInfo["name"] as? String, "mac-hands")
    }

    func testInitializedNotificationHasNoReply() {
        let reply = server.handle(line: """
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        """)
        XCTAssertNil(reply)
    }

    func testToolsListHasTenTools() throws {
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":1,"method":"tools/list"}
        """))
        let result = try resultObject(reply)
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, [
            "open_app",
            "observe",
            "focus_window",
            "press",
            "click",
            "type_text",
            "type_secret",
            "key",
            "scroll",
            "wait_for_text",
        ])
    }

    func testFocusWindowPassesWindowIndex() throws {
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"focus_window","arguments":{"app":"Telegram","window":3}}}
        """))
        let result = try resultObject(reply)
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertEqual(backend.lastFocusWindow, 3)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, #"{"window":0}"#)

        for args in [#"{"app":"Telegram","window":-1}"#, #"{"app":"Telegram"}"#] {
            let bad = try XCTUnwrap(server.handle(line: """
            {"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"focus_window","arguments":\(args)}}
            """))
            let badResult = try resultObject(bad)
            XCTAssertEqual(badResult["isError"] as? Bool, true, args)
            let text = try XCTUnwrap((badResult["content"] as? [[String: Any]])?.first?["text"] as? String)
            XCTAssertTrue(text.hasPrefix("bad_args"), text)
        }
    }

    func testObserveReturnsImageAndText() throws {
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"observe","arguments":{"app":"Notes"}}}
        """))
        let result = try resultObject(reply)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "image")
        XCTAssertEqual(content[0]["mimeType"] as? String, "image/png")
        XCTAssertEqual(content[1]["type"] as? String, "text")
        let text = try XCTUnwrap(content[1]["text"] as? String)
        XCTAssertTrue(text.contains(#""snapshot":"#))
        // Review I5: every window of the app is listed so Claude can pick one.
        XCTAssertTrue(text.contains(#""windows":["Fake window","Second"]"#), text)
    }

    func testUnknownToolAndBadArgsReturnErrors() throws {
        let unknown = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"not_a_tool","arguments":{"app":"Notes"}}}
        """))
        let unknownObject = try jsonObject(unknown)
        let error = try XCTUnwrap(unknownObject["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32602)

        let bad = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"open_app","arguments":{}}}
        """))
        let badResult = try resultObject(bad)
        XCTAssertEqual(badResult["isError"] as? Bool, true)
        let content = try XCTUnwrap(badResult["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(text.hasPrefix("bad_args"))
    }

    func testBackendToolErrorBecomesIsErrorResult() throws {
        backend.forcedError = ToolError(
            code: "front_app_changed",
            message: "front app changed before the action"
        )
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"open_app","arguments":{"app":"Notes"}}}
        """))
        let result = try resultObject(reply)
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(text.hasPrefix("front_app_changed"))
    }

    func testPressWithStaleSnapshotFails() throws {
        let observed = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"observe","arguments":{"app":"Notes"}}}
        """))
        let observedResult = try resultObject(observed)
        XCTAssertEqual(observedResult["isError"] as? Bool, false)

        let pressed = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"press","arguments":{"app":"Notes","element_id":1,"snapshot":999}}}
        """))
        let pressResult = try resultObject(pressed)
        XCTAssertEqual(pressResult["isError"] as? Bool, true)
        let content = try XCTUnwrap(pressResult["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(text.hasPrefix("stale_snapshot"))
    }

    // Review I-5: an action the app did not confirm in time is not an error (retrying could press twice);
    // the answer says to observe first.
    func testUnconfirmedActionIsNotAnError() throws {
        backend.outcome = .unconfirmed
        XCTAssertFalse(try callTool(server, "observe", #"{"app":"Notes"}"#).0)
        for (tool, arguments) in [("press", #"{"app":"Notes","element_id":0,"snapshot":1}"#),
                                  ("click", #"{"app":"Notes","x":1,"y":1,"button":"right","snapshot":1}"#)] {
            let (isError, text) = try callTool(server, tool, arguments)
            XCTAssertFalse(isError, tool)
            XCTAssertTrue(text.hasPrefix("sent"), "\(tool): \(text)")
            XCTAssertTrue(text.contains("observe"), "\(tool): \(text)")
        }
        backend.outcome = .done
        XCTAssertEqual(try callTool(server, "press", #"{"app":"Notes","element_id":0,"snapshot":1}"#).1, "ok")
    }

    func testPingReturnsEmptyResult() throws {
        let reply = try XCTUnwrap(server.handle(line: """
        {"jsonrpc":"2.0","id":7,"method":"ping"}
        """))
        let result = try resultObject(reply)
        XCTAssertTrue(result.isEmpty)
    }
}

public struct AllowAllGuard: ToolGuard {
    public init() {}

    public func check(tool: String, app: String?) throws {
        _ = (tool, app)
    }
}

private func jsonObject(_ line: String) throws -> [String: Any] {
    XCTAssertFalse(line.contains("\n"))
    XCTAssertFalse(line.contains("\r"))
    let data = try XCTUnwrap(line.data(using: .utf8))
    let object = try JSONSerialization.jsonObject(with: data)
    return try XCTUnwrap(object as? [String: Any])
}

private func resultObject(_ line: String) throws -> [String: Any] {
    let root = try jsonObject(line)
    XCTAssertEqual(root["jsonrpc"] as? String, "2.0")
    XCTAssertNil(root["error"])
    return try XCTUnwrap(root["result"] as? [String: Any])
}
