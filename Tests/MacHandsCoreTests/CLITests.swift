import Foundation
import XCTest

final class CLITests: XCTestCase {
    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("mac-hands")
    }

    private func run(_ arguments: [String], stdin: String = "") throws -> (code: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }

    func testCLIWithoutAllowAppRefusesToStart() throws {
        let result = try run([])
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.err.contains("--allow-app"))
        XCTAssertEqual(result.out, "")
    }

    func testCLIListsToolsOverStdio() throws {
        let log = try makeTempDir().appendingPathComponent("actions.log")
        let result = try run(["--allow-app", "Telegram", "--log", log.path],
                             stdin: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n")
        XCTAssertEqual(result.code, 0)
        let lines = result.out.split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains(#""observe""#))
    }

    func testCLIAcceptsAllowCursorFlag() throws {
        let log = try makeTempDir().appendingPathComponent("actions.log")
        let result = try run(["--allow-app", "Telegram", "--allow-cursor", "--log", log.path],
                             stdin: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n")
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.out.split(separator: "\n").count, 1)
    }

    // type_secret folders: --secret-root may repeat; a relative folder is refused at start.
    func testCLIAcceptsSecretRootFlag() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("actions.log")
        let result = try run(["--allow-app", "Telegram", "--secret-root", dir.path, "--secret-root", dir.path, "--log", log.path],
                             stdin: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n")
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.out.contains(#""type_secret""#))
        let relative = try run(["--allow-app", "Telegram", "--secret-root", "secrets"])
        XCTAssertEqual(relative.code, 2)
        XCTAssertTrue(relative.err.contains("--secret-root"))
        XCTAssertEqual(relative.out, "")
    }

    // Review C1: NSWorkspace's app list only refreshes while the main run loop runs. An app started
    // after the server must still be found (shows a small local test window for a few seconds).
    func testCLISeesAppLaunchedAfterStart() throws {
        let log = try makeTempDir().appendingPathComponent("actions.log")
        let server = Process()
        server.executableURL = binary
        server.arguments = ["--allow-app", "mac-hands-fixture", "--log", log.path]
        let input = Pipe(), output = Pipe()
        server.standardInput = input
        server.standardOutput = output
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { try? input.fileHandleForWriting.close(); server.waitUntilExit() }
        var buffer = Data()
        func observe() -> String {
            input.fileHandleForWriting.write(Data((#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"observe","arguments":{"app":"mac-hands-fixture","max_elements":5}}}"# + "\n").utf8))
            while !buffer.contains(0x0A) {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { return "" }
                buffer.append(chunk)
            }
            let end = buffer.firstIndex(of: 0x0A)!
            let line = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeSubrange(...end)
            return line
        }
        let first = observe()
        try XCTSkipIf(!first.contains("app_not_running"), "a mac-hands-fixture is already running: \(first.prefix(120))")
        let fixture = Process()
        fixture.executableURL = binary.deletingLastPathComponent().appendingPathComponent("mac-hands-fixture")
        try fixture.run()
        defer { fixture.terminate() }
        var reply = ""
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.5)
            reply = observe()
            if !reply.contains("app_not_running") { break }
        }
        XCTAssertFalse(reply.contains("app_not_running"), reply)
    }
}
