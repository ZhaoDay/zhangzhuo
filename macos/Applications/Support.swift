import Foundation
import CoreGraphics
import AppKit
import ApplicationServices

func stderr(_ text: String) {
    FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
}

func postMouse(x: Double, y: Double, click: Bool, targetPID: pid_t? = nil, targetWindowID: Int? = nil) {
    let p = CGPoint(x: x, y: y)
    func deliver(_ type: CGEventType) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: p, mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        if let targetWindowID {
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(targetWindowID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(targetWindowID))
        }
        if let targetPID { event.postToPid(targetPID) }
        else { event.post(tap: .cghidEventTap) }
    }
    deliver(.mouseMoved)
    guard click else { return }
    Thread.sleep(forTimeInterval: targetPID == nil ? 0.03 : 0.01)
    deliver(.leftMouseDown)
    Thread.sleep(forTimeInterval: targetPID == nil ? 0.03 : 0.01)
    deliver(.leftMouseUp)
}

/// Moves an app's window onto the given screen area. Size first: macOS ignores
/// a position change that arrives before the resize.
@discardableResult
func moveWindow(pid: pid_t, to origin: CGPoint, size: CGSize?) -> Bool {
    let axApp = AXUIElementCreateApplication(pid)
    var value: CFTypeRef?
    var window: AXUIElement?
    if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
       let focused = value {
        window = (focused as! AXUIElement)
    } else {
        var list: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success,
           let windows = list as? [AXUIElement], let first = windows.first {
            window = first
        }
    }
    guard let window else { return false }

    if let size {
        var dimensions = size
        if let sizeValue = AXValueCreate(.cgSize, &dimensions) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        }
    }
    var point = origin
    if let position = AXValueCreate(.cgPoint, &point) {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    }
    return true
}

@discardableResult
func moveFrontWindow(to origin: CGPoint, size: CGSize?) -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication else { return false }
    return moveWindow(pid: app.processIdentifier, to: origin, size: size)
}
