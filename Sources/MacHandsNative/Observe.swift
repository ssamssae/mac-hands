import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import MacHandsCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Small accessibility (AX) helpers. AX is safe to call from any thread.
enum AX {
    static func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ key: String) -> String {
        switch attr(element, key) {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    static func windows(_ pid: pid_t) -> [AXUIElement] {
        windowList(pid) ?? []
    }

    /// The app's windows; nil when the list cannot be read (app busy or in a menu loop), unlike an app that
    /// answers it has none (review I-6).
    static func windowList(_ pid: pid_t) -> [AXUIElement]? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value) {
        case .success: return (value as? [AXUIElement]) ?? []
        case .noValue: return []
        default: return nil
        }
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        (attr(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func parent(_ element: AXUIElement) -> AXUIElement? {
        guard let value = attr(element, kAXParentAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// `AXSecureTextField` when the subrole says so (password fields), else the role.
    static func role(_ element: AXUIElement) -> String {
        let subrole = string(element, kAXSubroleAttribute)
        return subrole == "AXSecureTextField" ? subrole : string(element, kAXRoleAttribute)
    }

    static func frame(_ element: AXUIElement) -> WindowFrame? {
        guard let position = attr(element, kAXPositionAttribute), let size = attr(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return WindowFrame(x: origin.x, y: origin.y, width: extent.width, height: extent.height)
    }

    /// Depth-first walk of `roots` sharing `limit` elements (`MacHandsCore.walkTree`, the same walk press uses),
    /// stopped and cut after `walkSeconds` (review I-7). `taken` reads each element as the walk takes it, so the
    /// reads count against the same time.
    static func walkTree(_ roots: [AXUIElement], limit: Int, taken: (AXUIElement) -> Void = { _ in }) -> TreeWalk<AXUIElement> {
        let deadline = Date().addingTimeInterval(walkSeconds)
        return MacHandsCore.walkTree(roots: roots, limit: limit, timeUp: { Date() >= deadline }, taken: taken,
                                     children: children)
    }

    static func walk(_ root: AXUIElement, limit: Int) -> [AXUIElement] {
        walkTree([root], limit: limit).nodes
    }

    /// Open context menus of the app (they hang off the application element, not a window).
    static func openMenus(_ pid: pid_t) -> [AXUIElement] {
        children(AXUIElementCreateApplication(pid)).filter { string($0, kAXRoleAttribute) == "AXMenu" }
    }

    /// Title, description and value texts of a window tree (password fields skipped) — for `wait_for_text`.
    static func texts(_ root: AXUIElement, limit: Int = 3000) -> [String] {
        var texts: [String] = []
        _ = walkTree([root], limit: limit) { element in
            let keys = role(element) == "AXSecureTextField"
                ? [kAXTitleAttribute, kAXDescriptionAttribute]
                : [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            texts += keys.map { string(element, $0) }.filter { !$0.isEmpty }
        }
        return texts
    }

    /// Attributes read once per element.
    struct Read {
        let role: String
        let title: String
        let description: String
        let value: String?
        let frame: WindowFrame?
        let enabled: Bool
        let focused: Bool

        var line: String { contextLine(role: role, title: title, description: description, value: value) }
        var hasText: Bool { showsText(role: role, title: title, description: description, value: value) }
    }

    static func read(_ element: AXUIElement) -> Read {
        let value = string(element, kAXValueAttribute)
        return Read(
            role: role(element),
            title: string(element, kAXTitleAttribute),
            description: string(element, kAXDescriptionAttribute),
            value: value.isEmpty ? nil : value,
            frame: frame(element),
            enabled: (attr(element, kAXEnabledAttribute) as? Bool) ?? true,
            focused: (attr(element, kAXFocusedAttribute) as? Bool) ?? false
        )
    }

    /// `ElementItem` for each element; coordinates converted to screenshot pixels.
    static func items(_ reads: [Read], scale: ShotScale) -> [ElementItem] {
        let sx = scale.frame.width > 0 ? Double(scale.pixelWidth) / scale.frame.width : 0
        let sy = scale.frame.height > 0 ? Double(scale.pixelHeight) / scale.frame.height : 0
        return reads.enumerated().map { index, read in
            let box = read.frame ?? WindowFrame(x: scale.frame.x, y: scale.frame.y, width: 0, height: 0)
            let (px, py) = toShotPixel(x: box.x, y: box.y, scale)
            return ElementItem(
                id: index, role: read.role, title: read.title, description: read.description, value: read.value,
                x: px.rounded(), y: py.rounded(), w: (box.width * sx).rounded(), h: (box.height * sy).rounded(),
                enabled: read.enabled, focused: read.focused
            )
        }
    }

    static func fingerprint(_ read: Read) -> ElementFingerprint {
        ElementFingerprint(role: read.role, title: read.title, description: read.description,
                           frame: read.frame ?? WindowFrame(x: 0, y: 0, width: 0, height: 0))
    }

    /// Contexts of a walk's elements (`elementContexts`), from attributes already read.
    static func contexts(_ tree: TreeWalk<AXUIElement>, _ reads: [Read]) -> [ElementContexts] {
        elementContexts(reads.indices.map { index in
            ContextNode(parent: tree.parents[index], depth: tree.depths[index],
                        line: reads[index].line, hasText: reads[index].hasText)
        }, walkCut: tree.cut)
    }
}

/// A window screenshot kept in memory only (never written to disk).
struct WindowShot: Sendable {
    let png: Data
    let width: Int
    let height: Int
}

enum Capture {
    /// Screenshot of the on-screen window of `pid` whose frame matches the AX frame (±3 pt).
    static func window(pid: pid_t, frame: WindowFrame, timeout: Double = 10) throws -> WindowShot {
        guard CGPreflightScreenCaptureAccess() else {
            throw ToolError(code: "permission_required", message: "Screen Recording permission is off for this program")
        }
        return try runBlocking(timeout: timeout, what: "screen capture") {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { candidate in
                candidate.owningApplication?.processID == pid
                    && abs(candidate.frame.minX - frame.x) < 3 && abs(candidate.frame.minY - frame.y) < 3
                    && abs(candidate.frame.width - frame.width) < 3 && abs(candidate.frame.height - frame.height) < 3
            }) else {
                throw ToolError(code: "no_window", message: "window is not on screen (minimized, hidden or on another space)")
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = shotPixelSize(frame: frame, pointPixelScale: Double(filter.pointPixelScale))
            let configuration = SCStreamConfiguration()
            configuration.width = size.width
            configuration.height = size.height
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return WindowShot(png: try pngData(image), width: image.width, height: image.height)
        }
    }

    static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ToolError(code: "bad_args", message: "cannot encode screenshot")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ToolError(code: "bad_args", message: "cannot encode screenshot")
        }
        return data as Data
    }
}

private final class AsyncResult<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

/// Runs async work from the synchronous `Backend` calls. The work runs off the calling thread.
/// A timed-out body keeps running in the background (Vision cannot be stopped mid-run); its result is dropped.
func runBlocking<T: Sendable>(timeout: Double, what: String, _ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = AsyncResult<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            box.set(.success(try await body()))
        } catch {
            box.set(.failure(error))
        }
        done.signal()
    }
    guard done.wait(timeout: .now() + timeout) == .success, let result = box.get() else {
        throw ToolError(code: "timeout", message: "\(what) took longer than \(timeout) s")
    }
    return try result.get()
}
