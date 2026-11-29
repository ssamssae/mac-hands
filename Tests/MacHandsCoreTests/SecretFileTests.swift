import Foundation
import MacHandsCore
import XCTest

/// type_secret file rules. Secret files live in temporary folders passed as roots; the real
/// ~/.claude/secrets is never read.
final class SecretFileTests: XCTestCase {
    private var root: URL!
    private var outside: URL!
    /// 16 characters; no error message may hold it or its length.
    private let secret = "Tq9-pass word!ok"

    override func setUpWithError() throws {
        root = try makeTempDir()
        outside = try makeTempDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: outside)
    }

    private var reader: SecretFileReader { SecretFileReader(roots: [root.path]) }

    private func write(_ name: String, _ text: String, mode: Int = 0o600, in dir: URL? = nil) throws -> String {
        try write(name, Data(text.utf8), mode: mode, in: dir)
    }

    private func write(_ name: String, _ data: Data, mode: Int = 0o600, in dir: URL? = nil) throws -> String {
        let url = (dir ?? root).appendingPathComponent(name)
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    private func value(_ path: String, key: String? = nil, reader: SecretFileReader? = nil) throws -> String {
        try (reader ?? self.reader).read(source: path, key: key).withString { $0 }
    }

    /// The error code; fails when the message holds the secret or its length.
    private func refusal(_ path: String, key: String? = nil, reader: SecretFileReader? = nil,
                         file: StaticString = #filePath, line: UInt = #line) -> String? {
        do {
            _ = try (reader ?? self.reader).read(source: path, key: key)
            return nil
        } catch let error as ToolError {
            for leak in [secret, String(secret.count), String(secret.utf8.count)] {
                XCTAssertFalse(error.message.contains(leak), "\(error.code) message leaks: \(error.message)", file: file, line: line)
            }
            return error.code
        } catch {
            return "unexpected: \(error)"
        }
    }

    func testPlainFileLosesOneTrailingNewlineOnly() throws {
        XCTAssertEqual(try value(write("a.txt", secret)), secret)
        XCTAssertEqual(try value(write("b.txt", secret + "\n")), secret)
        XCTAssertEqual(try value(write("c.txt", secret + "\r\n")), secret)
        XCTAssertEqual(try value(write("d", " " + secret + " ")), " " + secret + " ", "spaces are kept")
        XCTAssertEqual(try value(write("e.txt", "비밀 ✅ " + secret + "\n")), "비밀 ✅ " + secret)
        XCTAssertEqual(try value(write("f.txt", secret, mode: 0o400)), secret, "read-only for the owner is fine")
    }

    func testLineBreaksControlCharactersAndEmptyValuesAreRefused() throws {
        XCTAssertEqual(refusal(try write("a", secret + "\n" + secret)), "secret_multiline")
        XCTAssertEqual(refusal(try write("b", secret + "\r" + secret)), "secret_multiline")
        XCTAssertEqual(refusal(try write("c", secret + "\n\n")), "secret_multiline", "only one trailing newline is removed")
        XCTAssertEqual(refusal(try write("d", secret + "\t" + secret)), "secret_control_char")
        XCTAssertEqual(refusal(try write("e", "")), "secret_empty")
        XCTAssertEqual(refusal(try write("f", "\n")), "secret_empty")
        XCTAssertEqual(refusal(try write("g", "\r\n")), "secret_empty")
        XCTAssertEqual(refusal(try write("h", Data([0x61, 0xFF, 0x62]))), "secret_unreadable", "not UTF-8")
    }

    func testOnlyFilesInsideARootAreRead() throws {
        let away = try write("x", secret, in: outside)
        XCTAssertEqual(refusal(away), "secret_outside_root")
        XCTAssertEqual(refusal(root.path + "/../" + outside.lastPathComponent + "/x"), "secret_outside_root", "'..' out of the root")
        // A missing file outside says outside: the answer never tells whether a file exists elsewhere.
        XCTAssertEqual(refusal(outside.path + "/missing"), "secret_outside_root")
        XCTAssertEqual(refusal(root.path + "/missing"), "secret_unreadable")
        XCTAssertEqual(refusal(root.path), "secret_outside_root", "the root itself is not a file inside it")
        let inside = try write("y", secret)
        XCTAssertEqual(refusal(inside, reader: SecretFileReader(roots: [])), "secret_outside_root", "no roots, nothing read")
        XCTAssertEqual(refusal("relative/y"), "bad_args")
        // A root reached through a link works (macOS temporary folders sit behind /var → /private/var too).
        let linkedRoot = outside.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(atPath: linkedRoot.path, withDestinationPath: root.path)
        XCTAssertEqual(try value(linkedRoot.path + "/y", reader: SecretFileReader(roots: [linkedRoot.path])), secret)
        XCTAssertEqual(try value(inside, reader: SecretFileReader(roots: [linkedRoot.path])), secret)
    }

    func testSymbolicLinksAreRefused() throws {
        let target = try write("real", secret)
        let link = root.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        XCTAssertEqual(refusal(link), "secret_symlink")
        let leaving = root.appendingPathComponent("leaving").path
        try FileManager.default.createSymbolicLink(atPath: leaving, withDestinationPath: try write("x", secret, in: outside))
        XCTAssertEqual(refusal(leaving), "secret_outside_root")
    }

    func testOnlyRegularFilesOfThisUserReadableByTheOwnerOnly() throws {
        for mode in [0o644, 0o640, 0o604, 0o620, 0o602, 0o660] {
            XCTAssertEqual(refusal(try write("m\(mode)", secret, mode: mode)), "secret_permissions", String(mode, radix: 8))
        }
        let mine = try write("mine", secret)
        XCTAssertEqual(refusal(mine, reader: SecretFileReader(roots: [root.path], uid: getuid() + 1)), "secret_owner",
                       "a file of another user (simulated: changing the owner needs root)")
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertEqual(refusal(folder.path), "secret_not_file")
        let fifo = root.appendingPathComponent("fifo").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertEqual(refusal(fifo), "secret_not_file", "a pipe is refused without opening it")
    }

    func testSizeLimitIs64KB() throws {
        XCTAssertEqual(refusal(try write("big", String(repeating: "a", count: SecretFileReader.maxBytes + 1))), "secret_too_large")
        XCTAssertEqual(try value(write("edge", String(repeating: "a", count: SecretFileReader.maxBytes))).count,
                       SecretFileReader.maxBytes)
    }

    func testJSONFieldMustBeANonEmptyString() throws {
        let path = try write("account.json", #"""
        {"password":"\#(secret)","pin":1234,"blank":"","nested":{"password":"x"},"multi":"a\nb","yes":true}
        """#)
        XCTAssertEqual(try value(path, key: "password"), secret)
        XCTAssertEqual(refusal(path, key: "missing"), "secret_key_missing")
        XCTAssertEqual(refusal(path, key: "pin"), "secret_not_string")
        XCTAssertEqual(refusal(path, key: "yes"), "secret_not_string")
        XCTAssertEqual(refusal(path, key: "nested"), "secret_not_string")
        XCTAssertEqual(refusal(path, key: "blank"), "secret_empty")
        XCTAssertEqual(refusal(path, key: "multi"), "secret_multiline")
        XCTAssertEqual(refusal(path), "bad_args", "a .json source needs key")
        XCTAssertEqual(refusal(path, key: ""), "bad_args")
        XCTAssertEqual(refusal(try write("list.json", "[\"\(secret)\"]"), key: "password"), "secret_unreadable")
        XCTAssertEqual(refusal(try write("broken.json", "{\"password\":\"\(secret)"), key: "password"), "secret_unreadable")
        XCTAssertEqual(try value(write("UPPER.JSON", "{\"password\":\"\(secret)\"}"), key: "password"), secret)
    }

    func testKeyIsOnlyForJSONFiles() throws {
        XCTAssertEqual(refusal(try write("plain.txt", secret), key: "password"), "bad_args")
        XCTAssertEqual(refusal(try write("plain", secret), key: "password"), "bad_args")
    }

    func testSecretValueNeverPrints() throws {
        let read = try reader.read(source: try write("p", secret), key: nil)
        XCTAssertEqual("\(read)", "<secret>")
        XCTAssertEqual(String(describing: read), "<secret>")
        XCTAssertEqual(String(reflecting: read), "<secret>")
        XCTAssertTrue(Mirror(reflecting: read).children.isEmpty)
        var dumped = ""
        dump(read, to: &dumped)
        XCTAssertFalse(dumped.contains(secret), dumped)
    }

    func testSecretGoesOnlyIntoAPasswordField() {
        XCTAssertNil(errorCode { try checkSecretTarget(focusedRole: "AXSecureTextField") })
        for role in ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea", "AXButton"] {
            XCTAssertEqual(errorCode { try checkSecretTarget(focusedRole: role) }, "not_password_field", role)
        }
        XCTAssertEqual(errorCode { try checkSecretTarget(focusedRole: nil) }, "not_password_field", "unreadable focus")
        // type_text and printable keys keep refusing password fields.
        XCTAssertEqual(errorCode { try checkTypingTarget(focusedRole: "AXSecureTextField") }, "secure_input")
    }

    // Live check 2026-11-29: a macOS password field answered success to AXSelectedText and took nothing, so the
    // answer is not used at all; only the caret / character count decide. It exposes the caret, not the count.
    func testSecretInsertIsJudgedFromCaretAndCountOnly() {
        func marks(_ count: Int?, _ caret: Int?, _ selected: Int? = 0) -> PasswordFieldMarks {
            PasswordFieldMarks(count: count, caret: caret, selected: selected)
        }
        let length = 16
        // Caret only (NSSecureTextField).
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, 16), length: length), .typed)
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, 0), length: length), .unchanged,
                       "a 'success' answer with nothing moved is not typed")
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, 5), length: length), .mismatch, "part of it")
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, 32), length: length), .mismatch, "twice")
        XCTAssertEqual(secretInsert(before: marks(nil, 0, 4), after: marks(nil, 16, 0), length: length), .typed,
                       "a selection was replaced")
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, 16, 2), length: length), .mismatch)
        // Count only.
        XCTAssertEqual(secretInsert(before: marks(0, nil, nil), after: marks(16, nil, nil), length: length), .typed)
        XCTAssertEqual(secretInsert(before: marks(3, nil, nil), after: marks(3, nil, nil), length: length), .unchanged)
        XCTAssertEqual(secretInsert(before: marks(3, nil, nil), after: marks(10, nil, nil), length: length), .mismatch)
        // Both: they must agree.
        XCTAssertEqual(secretInsert(before: marks(0, 0), after: marks(16, 16), length: length), .typed)
        XCTAssertEqual(secretInsert(before: marks(0, 0), after: marks(16, 0), length: length), .mismatch)
        XCTAssertEqual(secretInsert(before: marks(4, 0, 4), after: marks(16, 16, 0), length: length), .typed)
        // A replaced selection as long as the secret leaves the count alone: the caret decides.
        XCTAssertEqual(secretInsert(before: marks(16, 0, 16), after: marks(16, 16, 0), length: length), .typed)
        XCTAssertEqual(secretInsert(before: marks(16, 0, 16), after: marks(16, 0, 16), length: length), .unchanged)
        // Nothing readable on one side.
        XCTAssertEqual(secretInsert(before: marks(nil, nil, nil), after: marks(nil, nil, nil), length: length), .unknown)
        XCTAssertEqual(secretInsert(before: marks(nil, 0), after: marks(nil, nil, nil), length: length), .unknown)
        XCTAssertFalse(marks(nil, nil, nil).readable)
        XCTAssertTrue(marks(nil, 0).readable)
        XCTAssertTrue(marks(0, nil, nil).readable)
    }

    // Typing twice is never risked: only an unchanged field gets key events, once; everything else that did not
    // go in is not_typed, and a field that cannot be measured gets nothing.
    func testSecretTypingStepsNeverTypeTwice() {
        XCTAssertEqual(secretNextStep(.typed, keysTried: false), .done)
        XCTAssertEqual(secretNextStep(.typed, keysTried: true), .done)
        XCTAssertEqual(secretNextStep(.unchanged, keysTried: false), .typeKeys)
        for (result, keysTried) in [(SecretInsert.unchanged, true), (.mismatch, false), (.mismatch, true),
                                    (.unknown, false), (.unknown, true)] {
            guard case .fail(let error) = secretNextStep(result, keysTried: keysTried) else {
                return XCTFail("\(result) keysTried=\(keysTried) must fail")
            }
            XCTAssertEqual(error.code, "not_typed")
        }
        XCTAssertNil(errorCode { try checkSecretMarksReadable(PasswordFieldMarks(count: nil, caret: 0, selected: 0)) })
        XCTAssertEqual(errorCode { try checkSecretMarksReadable(PasswordFieldMarks(count: nil, caret: nil, selected: nil)) },
                       "not_typed")
    }
}
