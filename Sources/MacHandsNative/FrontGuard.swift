import AppKit
import ApplicationServices
import MacHandsCore

/// The app with keyboard focus, read live from accessibility. A failed read returns -1, so the
/// front check refuses instead of trusting a stale answer (review I1).
struct LiveFrontmost: FrontmostSource {
    func frontmostPID() -> pid_t {
        guard let value = AX.attr(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return -1 }
        var pid: pid_t = 0
        return AXUIElementGetPid(value as! AXUIElement, &pid) == .success ? pid : -1
    }
}

/// Real-cursor mode only: brings `pid` to the front and raises `window` (the observed one, review I5).
func activateApp(_ pid: pid_t, window: AXUIElement?) {
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window = window ?? AX.windows(pid).first {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
}
