import Foundation
import MacHandsCore
import XCTest

final class GeometryTests: XCTestCase {
    private let scale = ShotScale(
        pixelWidth: 1280,
        pixelHeight: 800,
        frame: WindowFrame(x: 100, y: 200, width: 640, height: 400)
    )

    func testScreenshotPointMapsToScreenPointOnRetina() throws {
        let point = try toScreenPoint(x: 640, y: 400, scale)
        XCTAssertEqual(point.0, 420, accuracy: 0.001)
        XCTAssertEqual(point.1, 400, accuracy: 0.001)
        let origin = try toScreenPoint(x: 0, y: 0, scale)
        XCTAssertEqual(origin.0, 100, accuracy: 0.001)
        XCTAssertEqual(origin.1, 200, accuracy: 0.001)
    }

    func testPointOutsideWindowRejected() {
        for (x, y) in [(-1.0, 10.0), (1280.0, 10.0), (10.0, 800.0), (10.0, -0.5)] {
            XCTAssertEqual(errorCode { _ = try toScreenPoint(x: x, y: y, scale) }, "point_outside_target", "\(x),\(y)")
        }
    }

    func testUnicodeChunkingKeepsGraphemes() {
        let text = "안녕하세요👨‍👩‍👧 test"
        let chunks = unicodeChunks(text)
        XCTAssertEqual(chunks.joined(), text)
        for chunk in chunks {
            XCTAssertTrue(chunk.utf16.count <= 20 || chunk.count == 1, chunk)
        }
        let long = String(repeating: "한글", count: 40)
        let longChunks = unicodeChunks(long, maxUTF16: 20)
        XCTAssertEqual(longChunks.joined(), long)
        XCTAssertEqual(longChunks.count, 4)
        XCTAssertEqual(unicodeChunks(""), [])
    }
}
