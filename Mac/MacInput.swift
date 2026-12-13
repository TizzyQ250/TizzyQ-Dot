import AppKit
import ApplicationServices
import CoreGraphics

/// The only bridge from authenticated pad commands to macOS input.
enum MacInput {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        // The system prompt may have been dismissed in an earlier run.
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static var sessionIsActive: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey] as? Bool == true,
              info[kCGSessionLoginDoneKey] as? Bool == true else { return false }
        // This additional key is not present on every macOS version.
        return info["CGSSessionScreenIsLocked"] as? Bool != true
    }

    /// A successful return means the events were posted. An app may ignore them.
    static func perform(_ command: PadCommand) -> Bool {
        guard isTrusted, sessionIsActive else { return false }
        switch command {
        case let .move(dx, dy):
            guard let cursor = CGEvent(source: nil)?.location else { return false }
            let proposed = CGPoint(x: cursor.x + CGFloat(dx), y: cursor.y + CGFloat(dy))
            guard let position = closestVisiblePoint(to: proposed),
                  let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: position, mouseButton: .left)
            else { return false }
            event.post(tap: .cghidEventTap)
        case let .scroll(dy):
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32(dy), wheel2: 0, wheel3: 0)
            else { return false }
            event.flags = []
            event.post(tap: .cghidEventTap)
        case .click:      return click(.left)
        case .rightClick: return click(.right)
        case .previous:   return press(123) // Left arrow
        case .next:       return press(124) // Right arrow
        case .space:      return press(49)  // Space
        }
        return true
    }

    private static func click(_ button: CGMouseButton) -> Bool {
        guard let cursor = CGEvent(source: nil)?.location,
              let down = CGEvent(mouseEventSource: nil,
                                 mouseType: button == .left ? .leftMouseDown : .rightMouseDown,
                                 mouseCursorPosition: cursor, mouseButton: button),
              let up = CGEvent(mouseEventSource: nil,
                               mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                               mouseCursorPosition: cursor, mouseButton: button)
        else { return false }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    private static func press(_ key: CGKeyCode) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
        else { return false }
        for event in [down, up] {
            // Never add remote modifiers or let a local modifier create a shortcut.
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    /// Use Quartz coordinates throughout, including displays left of or above the main screen.
    private static func closestVisiblePoint(to point: CGPoint) -> CGPoint? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        let capacity = UInt32(displays.count)
        guard CGGetActiveDisplayList(capacity, &displays, &count) == .success else { return nil }
        var nearest: CGPoint?
        var best = CGFloat.greatestFiniteMagnitude
        for display in displays.prefix(Int(count)) {
            let bounds = CGDisplayBounds(display)
            if bounds.isEmpty { continue }
            let x = min(max(bounds.minX, point.x), bounds.maxX - 1)
            let y = min(max(bounds.minY, point.y), bounds.maxY - 1)
            let dx = point.x - x
            let dy = point.y - y
            let distance = dx * dx + dy * dy
            if distance < best {
                nearest = CGPoint(x: x, y: y)
                best = distance
            }
        }
        return nearest
    }
}
