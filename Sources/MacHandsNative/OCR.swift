import CoreGraphics
import CoreText
import Foundation
import Vision

/// Text lines in a PNG, read by macOS Vision (accurate, Korean + English). Runs on this Mac only.
public func recognizeText(_ png: Data) throws -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ko-KR", "en-US"]
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(data: png, options: [:])
    try handler.perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

/// Starts Vision once in the background. A newly built binary needs ~30 s for its first recognition
/// (Mac mini, 2026-11-17: 27–31 s, then 0.04 s); a running server finishes that before Claude waits for text.
func warmUpTextRecognition() {
    Task.detached(priority: .utility) {
        guard let png = sampleTextPNG() else { return }
        _ = try? recognizeText(png)
    }
}

/// A small white PNG with one line of black text, drawn with CoreGraphics + CoreText (no AppKit, any thread).
func sampleTextPNG() -> Data? {
    let width = 480, height = 80
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
    let text = NSAttributedString(string: "mac-hands 준비 123", attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
    ])
    context.textPosition = CGPoint(x: 16, y: 26)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    guard let image = context.makeImage() else { return nil }
    return try? Capture.pngData(image)
}
