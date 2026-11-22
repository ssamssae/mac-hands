import Foundation
import MacHandsCore
import XCTest

/// Fixed answers for app-name lookups (keys are lowercased names or bundle ids).
struct FixedResolver: AppResolver {
    let map: [String: [AppRef]]

    func resolve(_ app: String) -> [AppRef] {
        map[app.lowercased()] ?? []
    }
}

func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mac-hands-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs `body` and returns the ToolError code it threw, or nil when it did not throw.
func errorCode(_ body: () throws -> Void) -> String? {
    do {
        try body()
        return nil
    } catch let error as ToolError {
        return error.code
    } catch {
        return "unexpected: \(error)"
    }
}

/// Calls one tool through the server and returns (isError, first text).
func callTool(_ server: MCPServer, _ name: String, _ arguments: String) throws -> (Bool, String) {
    let reply = try XCTUnwrap(server.handle(line: """
    {"jsonrpc":"2.0","id":99,"method":"tools/call","params":{"name":"\(name)","arguments":\(arguments)}}
    """))
    let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    let result = try XCTUnwrap(root["result"] as? [String: Any])
    let content = try XCTUnwrap(result["content"] as? [[String: Any]])
    let text = content.compactMap { $0["text"] as? String }.first ?? ""
    return ((result["isError"] as? Bool) ?? false, text)
}
