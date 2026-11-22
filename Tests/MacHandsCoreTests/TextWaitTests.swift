import Foundation
import MacHandsCore
import XCTest

final class TextWaitTests: XCTestCase {
    /// Fake clock: `look` and `sleep` move time forward instead of waiting.
    private final class Clock {
        var now = Date(timeIntervalSince1970: 0)
        var sleeps: [Double] = []
        var budgets: [Double] = []
    }

    private func run(
        appear: Bool,
        timeout: Double,
        _ clock: Clock,
        _ answers: [(seconds: Double, sighting: TextSighting)]
    ) throws -> String {
        var queue = answers
        return try waitForSighting(
            appear: appear,
            timeout: timeout,
            now: { clock.now },
            sleep: { seconds in
                clock.sleeps.append(seconds)
                clock.now += seconds
            },
            look: { budget in
                clock.budgets.append(budget)
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                clock.now += min(next.seconds, budget)
                return next.sighting
            }
        )
    }

    // Vision's first run after boot took 31 s on a Mac mini (2026-11-17); a 2 s wait must still end near 2 s.
    func testWaitForTextTimesOutWhenRecognitionIsSlow() {
        let clock = Clock()
        XCTAssertThrowsError(try run(appear: false, timeout: 2, clock, [(31, .unknown)])) { error in
            XCTAssertEqual((error as? ToolError)?.code, "timeout")
        }
        XCTAssertLessThanOrEqual(clock.now.timeIntervalSince1970, 2.0)
        XCTAssertEqual(clock.budgets.first, 2)
    }

    func testWaitForTextGoneNeedsAConfirmedAbsence() throws {
        let clock = Clock()
        let result = try run(appear: false, timeout: 10, clock, [(1, .unknown), (0.1, .notSeen)])
        XCTAssertEqual(result, #"{"status":"gone"}"#)
        XCTAssertEqual(clock.sleeps, [0.5])
    }

    func testWaitForTextFoundReportsSource() throws {
        let clock = Clock()
        let result = try run(appear: true, timeout: 10, clock, [(0.1, .notSeen), (0.1, .notSeen), (0.1, .seen("ocr"))])
        XCTAssertEqual(result, #"{"found_by":"ocr","status":"found"}"#)
        XCTAssertEqual(clock.sleeps, [0.5, 0.5])
    }

    // Review I-6a: a busy app (menu loop) answers no window list. That is unknown, never "gone".
    func testUnreadableWindowListIsUnknown() throws {
        final class Reads { var windows: [String] = [] }
        let reads = Reads()
        let sighting = try lookForText(windows: nil, observed: "chat", same: ==, inAccessibility: { _ in false },
                                       recognize: { reads.windows.append($0); return .notSeen })
        XCTAssertEqual(sighting, .unknown)
        XCTAssertEqual(reads.windows, [])
        // Read, and the app has no window: gone.
        XCTAssertEqual(try lookForText(windows: [String](), observed: nil, same: ==, inAccessibility: { _ in false },
                                       recognize: { _ in .unknown }), .notSeen)
    }

    // Review I-6b: an app with no accessibility texts and two windows; the text is in the second one.
    func testRecognitionReadsTheObservedWindowElseEveryWindow() throws {
        final class Reads { var windows: [String] = [] }
        let screens = ["list": ["Inbox"], "chat": ["곧 지웁니다"]]
        func look(_ windows: [String], observed: String?, _ reads: Reads = Reads()) throws -> TextSighting {
            try lookForText(windows: windows, observed: observed, same: ==, inAccessibility: { _ in false },
                            recognize: { window in
                                reads.windows.append(window)
                                return (screens[window] ?? []).contains("곧 지웁니다") ? .seen("ocr") : .notSeen
                            })
        }
        let observedOnly = Reads()
        XCTAssertEqual(try look(["list", "chat"], observed: "chat", observedOnly), .seen("ocr"))
        XCTAssertEqual(observedOnly.windows, ["chat"])
        XCTAssertEqual(try look(["list", "chat"], observed: nil), .seen("ocr"), "no observe yet: every window")
        XCTAssertEqual(try look(["list", "chat"], observed: "closed"), .seen("ocr"), "observed window closed: every window")
        XCTAssertEqual(try look(["list", "chat"], observed: "list"), .notSeen, "the observed window shows it gone")
    }

    // Review I-6b: gone only when every window looked at was read; one that cannot be captured makes it unknown.
    func testGoneNeedsEveryWindowLookedAtRead() throws {
        let answers: [String: TextSighting] = ["a": .notSeen, "b": .unknown, "c": .notSeen]
        func look(_ windows: [String], ax: Bool = false) throws -> TextSighting {
            try lookForText(windows: windows, observed: nil, same: ==, inAccessibility: { _ in ax },
                            recognize: { answers[$0] ?? .unknown })
        }
        XCTAssertEqual(try look(["a", "b"]), .unknown)
        XCTAssertEqual(try look(["b", "a"]), .unknown)
        XCTAssertEqual(try look(["a", "c"]), .notSeen)
        XCTAssertEqual(try look(["a", "b"], ax: true), .seen("ax"))
    }

    func testWaitForTextZeroTimeoutStillLooksOnce() throws {
        let clock = Clock()
        let result = try run(appear: true, timeout: 0, clock, [(0.2, .seen("ax"))])
        XCTAssertEqual(result, #"{"found_by":"ax","status":"found"}"#)
        XCTAssertEqual(clock.budgets, [1])
    }
}
