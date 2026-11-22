import ApplicationServices
import CoreGraphics
import Foundation
import MacHandsCore

/// Real-cursor mode (`--allow-cursor`) events. Each function returns one event to post, so callers can check
/// the front app between events.
enum Events {
    static func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clickState: Int64 = 1) -> () -> Void {
        {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
            event.post(tap: .cghidEventTap)
        }
    }

    static func scroll(_ amount: Int, at point: CGPoint) -> () -> Void {
        {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32(clamping: amount), wheel2: 0, wheel3: 0) else { return }
            event.location = point
            event.post(tap: .cghidEventTap)
        }
    }
}

/// Real-cursor mode: the topmost element at `point` must be in `window` of `pid` (not another app, not
/// another window of the same app — review I5); else `point_outside_target`.
func requireOwner(_ pid: pid_t, window: AXUIElement, at point: CGPoint) throws {
    var hit: AXUIElement?
    var owner: pid_t = 0
    if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
       let hit {
        AXUIElementGetPid(hit, &owner)
        if owner == pid {
            let hitWindow = AX.attr(hit, kAXWindowAttribute)
            if CFEqual(hit, window) || (hitWindow.map { CFGetTypeID($0) == AXUIElementGetTypeID() && CFEqual($0, window) } ?? false) {
                return
            }
        }
    }
    throw ToolError(code: "point_outside_target", message: "that point is not on the observed window")
}

/// Background mode: key events go to the app's own event queue. The real keyboard focus, the cursor and
/// the front app stay as they are, and nothing can land in another app.
enum AppEvents {
    static func key(_ pid: pid_t, _ code: UInt16, down: Bool, flags: UInt64) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        event.flags = CGEventFlags(rawValue: flags)
        event.postToPid(pid)
    }

    static func unicode(_ pid: pid_t, _ chunk: String) {
        let units = Array(chunk.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.postToPid(pid)
        }
        usleep(8_000)
    }
}
