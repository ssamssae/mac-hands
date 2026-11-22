import MacHandsCore
import XCTest

final class ShotTests: XCTestCase {
    func testShotPixelSizeKeepsLongEdgeAt1280() {
        let retinaBig = shotPixelSize(frame: WindowFrame(x: 0, y: 0, width: 1000, height: 800), pointPixelScale: 2)
        XCTAssertEqual(retinaBig.width, 1280)
        XCTAssertEqual(retinaBig.height, 1024)
        let retinaSmall = shotPixelSize(frame: WindowFrame(x: 0, y: 0, width: 400, height: 300), pointPixelScale: 2)
        XCTAssertEqual(retinaSmall.width, 800)
        XCTAssertEqual(retinaSmall.height, 600)
        let plainTall = shotPixelSize(frame: WindowFrame(x: 0, y: 0, width: 900, height: 1600), pointPixelScale: 1)
        XCTAssertEqual(plainTall.height, 1280)
        XCTAssertEqual(plainTall.width, 720)
    }

    func testScreenPointMapsToShotPixelAndBack() throws {
        let scale = ShotScale(pixelWidth: 1280, pixelHeight: 1024, frame: WindowFrame(x: 100, y: 50, width: 1000, height: 800))
        let pixel = toShotPixel(x: 600, y: 450, scale)
        XCTAssertEqual(pixel.0, 640, accuracy: 0.001)
        XCTAssertEqual(pixel.1, 512, accuracy: 0.001)
        let point = try toScreenPoint(x: pixel.0, y: pixel.1, scale)
        XCTAssertEqual(point.0, 600, accuracy: 0.001)
        XCTAssertEqual(point.1, 450, accuracy: 0.001)
    }

    func testContainsTextIgnoresSpacesCaseAndLineBreaks() {
        XCTAssertTrue(containsText(["보낸 메시지", "컴퓨터유즈 시험"], "컴퓨터 유즈 시험"))
        XCTAssertTrue(containsText(["Hello", "WORLD"], "hello world"))
        XCTAssertTrue(containsText(["컴퓨터 유즈", "시험 12:01"], "컴퓨터 유즈 시험"))
        XCTAssertFalse(containsText(["컴퓨터 유즈"], "컴퓨터 유즈 시험"))
        XCTAssertFalse(containsText([], "시험"))
        XCTAssertFalse(containsText(["무엇이든"], "   "))
    }
}
