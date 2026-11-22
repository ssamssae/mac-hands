import Foundation

/// Window frame in screen points (top-left origin, as AX reports it).
public struct WindowFrame: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Screenshot size in pixels (long edge ≤ 1280) and the window it shows.
public struct ShotScale: Equatable, Sendable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var frame: WindowFrame

    public init(pixelWidth: Int, pixelHeight: Int, frame: WindowFrame) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frame = frame
    }
}

/// Screenshot pixel → screen point. Outside the screenshot → `point_outside_target`.
public func toScreenPoint(x: Double, y: Double, _ s: ShotScale) throws -> (Double, Double) {
    guard s.pixelWidth > 0, s.pixelHeight > 0,
          x >= 0, y >= 0, x < Double(s.pixelWidth), y < Double(s.pixelHeight) else {
        throw ToolError(code: "point_outside_target", message: "point is outside the target window")
    }
    let sx = s.frame.width / Double(s.pixelWidth)
    let sy = s.frame.height / Double(s.pixelHeight)
    return (s.frame.x + x * sx, s.frame.y + y * sy)
}

/// Screenshot size for a window: native pixels (`pointPixelScale`), shrunk so the long edge is ≤ `maxEdge`.
public func shotPixelSize(frame: WindowFrame, pointPixelScale: Double, maxEdge: Int = 1280) -> (width: Int, height: Int) {
    let longEdge = Swift.max(frame.width, frame.height)
    guard longEdge > 0 else { return (0, 0) }
    let scale = Swift.min(Swift.max(pointPixelScale, 1), Double(maxEdge) / longEdge)
    return (Int((frame.width * scale).rounded(.down)), Int((frame.height * scale).rounded(.down)))
}

/// Screen point → screenshot pixel (inverse of `toScreenPoint`, no range check).
public func toShotPixel(x: Double, y: Double, _ s: ShotScale) -> (Double, Double) {
    guard s.frame.width > 0, s.frame.height > 0 else { return (0, 0) }
    return ((x - s.frame.x) * Double(s.pixelWidth) / s.frame.width,
            (y - s.frame.y) * Double(s.pixelHeight) / s.frame.height)
}
