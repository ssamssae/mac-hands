import Foundation
import MacHandsCore
import XCTest

final class ElementsEncodingTests: XCTestCase {
    private func item(_ id: Int, _ role: String, _ title: String, value: String?) -> ElementItem {
        ElementItem(id: id, role: role, title: title, description: "", value: value, x: 1, y: 2, w: 3, h: 4, enabled: true, focused: false)
    }

    func testElementsEncodingDropsSecureValueAndTruncates() throws {
        let long = String(repeating: "가", count: 250)
        let items = [
            item(2, "AXTextField", "memo", value: long),
            item(0, "AXSecureTextField", "password", value: "hunter2"),
            item(1, "AXButton", "Send", value: nil),
        ]
        let cut = encodeElements(items, max: 2)
        XCTAssertFalse(cut.contains("hunter2"))
        let cutArray = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(cut.utf8)) as? [[String: Any]])
        XCTAssertEqual(cutArray.count, 3)
        XCTAssertEqual(cutArray[0]["id"] as? Int, 0)
        XCTAssertNil(cutArray[0]["value"])
        XCTAssertEqual(cutArray[1]["id"] as? Int, 1)
        XCTAssertEqual(cutArray[2]["truncated"] as? Bool, true)

        let full = encodeElements(items, max: 10)
        let fullArray = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(full.utf8)) as? [[String: Any]])
        XCTAssertEqual(fullArray.count, 3)
        XCTAssertNil(fullArray.last?["truncated"])
        XCTAssertEqual((fullArray[2]["value"] as? String)?.count, 200)
        XCTAssertEqual(fullArray[1]["title"] as? String, "Send")
    }

    // Review I-7: a walk stopped by the time limit is marked truncated even below max_elements.
    func testElementsEncodingMarksCutWalk() throws {
        let items = [item(0, "AXWindow", "Chat", value: nil), item(1, "AXButton", "Send", value: nil)]
        let cut = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(encodeElements(items, max: 300, cut: true).utf8)) as? [[String: Any]])
        XCTAssertEqual(cut.count, 3)
        XCTAssertEqual(cut.last?["truncated"] as? Bool, true)
        let whole = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(encodeElements(items, max: 300).utf8)) as? [[String: Any]])
        XCTAssertEqual(whole.count, 2)
    }
}
