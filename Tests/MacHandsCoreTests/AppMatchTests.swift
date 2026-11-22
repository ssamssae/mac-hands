import MacHandsCore
import XCTest

final class AppMatchTests: XCTestCase {
    // Korean macOS shows TextEdit as 「텍스트 편집기」; the app file is still TextEdit.app (live check 2026-11-17).
    func testAppMatchesLocalizedNameFileNameOrBundleID() {
        let names = ["텍스트 편집기", "TextEdit.app"]
        XCTAssertTrue(appMatches("TextEdit", bundleID: "com.apple.TextEdit", names: names))
        XCTAssertTrue(appMatches("텍스트 편집기", bundleID: "com.apple.TextEdit", names: names))
        XCTAssertTrue(appMatches("COM.APPLE.TEXTEDIT", bundleID: "com.apple.TextEdit", names: names))
        XCTAssertFalse(appMatches("Text", bundleID: "com.apple.TextEdit", names: names))
        XCTAssertFalse(appMatches("TextEdit.app.x", bundleID: nil, names: [nil, "TextEdit.app"]))
        XCTAssertTrue(appMatches("textedit", bundleID: nil, names: [nil, "TextEdit.app"]))
    }
}
