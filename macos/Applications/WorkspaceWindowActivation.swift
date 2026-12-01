import AppKit
import ApplicationServices

/// Floating controls leave the host app in the background. Use the accessibility
/// application activation path, then confirm the selected workspace window is
/// actually presented before reporting success.
@MainActor
func activateWorkspaceWindow(_ application: NSRunningApplication, window: AXUIElement, on bounds: CGRect) async throws {
    guard AXIsProcessTrusted(), let displayID = NSScreen.screens.compactMap({
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }).first(where: { $0 != CGMainDisplayID() && CGDisplayBounds($0) == bounds }) else {
        throw desktopError("工作区暂时不可用，请重试")
    }
    let target = WorkspaceWindowTarget(application: application, window: window, displayID: displayID)
    let element = AXUIElementCreateApplication(application.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.4)
    AXUIElementSetMessagingTimeout(window, 0.4)
    let deadline = ProcessInfo.processInfo.systemUptime + 2.5
    var frontmostResult = AXError.failure
    var mainResult = AXError.failure
    var raiseResult = AXError.failure
    var fallbackAccepted = false
    for _ in 0..<3 {
        try Task.checkCancellation()
        try target.validate()
        guard ProcessInfo.processInfo.systemUptime < deadline else { break }
        // Choose the workspace document before activation can raise a sibling
        // window belonging to the same application on the main display.
        mainResult = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        frontmostResult = AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if frontmostResult != .success { fallbackAccepted = application.activate(options: []) }
        for _ in 0..<8 {
            try Task.checkCancellation()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier { break }
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try target.validate()
        raiseResult = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        // An accepted activation or raise request does not guarantee that the
        // window is visible yet. Also accept an already presented window when
        // an app declines a redundant raise request.
        var visibleSince: TimeInterval?
        for _ in 0..<12 {
            try Task.checkCancellation()
            try target.validate()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
               let visible = try? WorkspaceWindowTarget.captureVisible(on: displayID),
               visible.application.processIdentifier == application.processIdentifier,
               CFEqual(visible.window, window) {
                let now = ProcessInfo.processInfo.systemUptime
                if let visibleSince, now - visibleSince >= 0.15 { return }
                if visibleSince == nil { visibleSince = now }
            } else { visibleSince = nil }
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    print("workspace activation failed: pid=\(application.processIdentifier) frontmostPID=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) AXFrontmost=\(frontmostResult.rawValue) AXMain=\(mainResult.rawValue) AXRaise=\(raiseResult.rawValue) fallbackAccepted=\(fallbackAccepted)")
    throw desktopError("暂时无法把 \(application.localizedName ?? "应用") 的窗口带到前面，请重试")
}
