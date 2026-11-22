import Foundation
import MacHandsCore
import XCTest

final class KeySpecTests: XCTestCase {
    func testParseCmdK() throws {
        let combo = try parseKeyCombo("cmd+k")
        XCTAssertEqual(combo.keyCode, 40)
        XCTAssertNotEqual(combo.flags & KeyFlags.command, 0)
        XCTAssertEqual(combo.flags & KeyFlags.shift, 0)
        let shifted = try parseKeyCombo("Shift+Cmd+Z")
        XCTAssertEqual(shifted.keyCode, 6)
        XCTAssertEqual(shifted.flags, KeyFlags.command | KeyFlags.shift)
    }

    func testParseReturnEsc() throws {
        XCTAssertEqual(try parseKeyCombo("return"), KeyCombo(keyCode: 36, flags: 0))
        XCTAssertEqual(try parseKeyCombo("enter").keyCode, 36)
        XCTAssertEqual(try parseKeyCombo("esc"), KeyCombo(keyCode: 53, flags: 0))
        XCTAssertEqual(try parseKeyCombo("escape").keyCode, 53)
        XCTAssertEqual(try parseKeyCombo("delete").keyCode, 51)
        XCTAssertEqual(try parseKeyCombo("f12").keyCode, 111)
    }

    func testParseRejectsUnknownToken() {
        for bad in ["", "cmd+foo", "cmd", "a+b", "cmd++k", "hyper+k"] {
            XCTAssertEqual(errorCode { _ = try parseKeyCombo(bad) }, "bad_args", bad)
        }
    }

    func testServerKeyToolParsesCombo() throws {
        let backend = FakeBackend()
        let server = MCPServer(backend: backend, guardRail: AllowAllGuard())
        let (isError, text) = try callTool(server, "key", #"{"app":"Telegram","combo":"cmd+zz"}"#)
        XCTAssertTrue(isError)
        XCTAssertTrue(text.hasPrefix("bad_args"), text)
        let ok = try callTool(server, "key", #"{"app":"Telegram","combo":"cmd+k"}"#)
        XCTAssertFalse(ok.0)
        XCTAssertEqual(backend.lastKey, KeyCombo(keyCode: 40, flags: KeyFlags.command))
    }
}

final class ClipboardComboTests: XCTestCase {
    // Design rule: no clipboard read/write anywhere (another automation may be using the clipboard).
    func testClipboardCombosRefused() throws {
        for combo in ["cmd+c", "cmd+x", "cmd+v", "cmd+shift+v", "cmd+option+shift+v"] {
            XCTAssertTrue(touchesClipboard(try parseKeyCombo(combo)), combo)
        }
        for combo in ["v", "cmd+k", "ctrl+v", "cmd+a", "return"] {
            XCTAssertFalse(touchesClipboard(try parseKeyCombo(combo)), combo)
        }
    }
}
