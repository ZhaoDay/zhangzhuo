import AppKit
import ApplicationServices

/// Preview clicks use the real WindowServer path; text stays with the remote
/// app even when the local input field becomes key. Demo events remain isolated.
final class DesktopInputRouter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "loupe.desktop.control")
    private let lock = NSLock()
    private var demo = true
    private var targetPID: pid_t?
    private var targetWindowID: Int?
    private var bounds = CGRect.zero

    func configure(demo: Bool, pid: pid_t?, windowID: Int?, bounds: CGRect) {
        lock.lock()
        self.demo = demo; targetPID = pid; targetWindowID = windowID; self.bounds = bounds
        lock.unlock()
    }

    func handle(_ kind: UInt8, _ data: Data) {
        queue.async { [self] in
            lock.lock()
            let isolated = demo, pid = targetPID, windowID = targetWindowID, area = bounds
            lock.unlock()
            switch kind {
            case 1, 2:
                guard data.count == 4 else { return }
                let x = Int(data[0]) << 8 | Int(data[1]), y = Int(data[2]) << 8 | Int(data[3])
                guard x < Int(area.width), y < Int(area.height) else { return }
                let localPointer = isolated ? nil : CGEvent(source: nil)?.location
                if !isolated, kind == 2, let pid {
                    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                    Thread.sleep(forTimeInterval: 0.04)
                }
                postMouse(x: area.minX + Double(x), y: area.minY + Double(y), click: kind == 2,
                    targetPID: isolated ? pid : nil, targetWindowID: isolated ? windowID : nil)
                if let localPointer { CGWarpMouseCursorPosition(localPointer) }
                if !isolated, kind == 2 {
                    Thread.sleep(forTimeInterval: 0.08)
                    if let app = NSWorkspace.shared.frontmostApplication,
                       app.processIdentifier != getpid(), app.bundleIdentifier != "com.kozono.loupe.demo" {
                        lock.lock(); targetPID = app.processIdentifier; lock.unlock()
                    }
                }
            case 3:
                guard let pid, let text = String(data: data, encoding: .utf8) else { return }
                if !isolated {
                    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                    Thread.sleep(forTimeInterval: 0.04)
                }
                postText(text, targetPID: pid)
            case 4:
                guard let action = data.first, let pid else { return }
                if !isolated {
                    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                    Thread.sleep(forTimeInterval: 0.04)
                }
                if !isolated, (action == 16 || action == 17 || action == 18), performAppZoomShortcut(action, targetPID: pid) {
                    return
                }
                postAction(action, targetPID: pid)
            default: break
            }
        }
    }

    private var homeRequest = UUID()

    func dockIsOnMainDisplay(_ bounds: CGRect) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let dock = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(dock, 0.05)
        func find(_ element: AXUIElement, depth: Int = 0) -> Bool {
            guard depth < 8 else { return false }
            if axValue(element, kAXRoleAttribute) as? String == kAXListRole,
               let frame = axFrame(element), bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) { return true }
            return ((axValue(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { find($0, depth: depth + 1) }
        }
        return find(dock)
    }

    func returnToMainDisplay(forceEdgeRecall: Bool = false) {
        queue.async { [self] in
            homeRequest = UUID()
            let request = homeRequest
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            if !forceEdgeRecall, dockIsOnMainDisplay(bounds) { CGWarpMouseCursorPosition(center); return }
            let point = CGPoint(x: bounds.midX, y: bounds.maxY - 1)
            CGWarpMouseCursorPosition(point)
            let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventDeltaY, value: 12)
            event?.post(tap: .cghidEventTap)
            // Any mouse movement cancels the edge dwell. Never blindly send
            // fixed-position events or move the pointer back after the user moves.
            func finish(_ remaining: Int) {
                queue.asyncAfter(deadline: .now() + 0.12) { [self] in
                    guard homeRequest == request, let cursor = CGEvent(source: nil)?.location,
                          abs(cursor.x - point.x) < 2, abs(cursor.y - point.y) < 2 else { return }
                    let dockReturned = dockIsOnMainDisplay(bounds)
                    guard let current = CGEvent(source: nil)?.location,
                          abs(current.x - point.x) < 2, abs(current.y - point.y) < 2 else { return }
                    if dockReturned || remaining == 0 { CGWarpMouseCursorPosition(center) }
                    else {
                        event?.post(tap: .cghidEventTap)
                        finish(remaining - 1)
                    }
                }
            }
            finish(12)
        }
    }
}

struct DesktopApplication: Sendable {
    let url: URL
    let name: String

    static func installed() -> [DesktopApplication] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/Applications/Utilities")]
        var entries: [String: DesktopApplication] = [:]
        for directory in directories {
            for url in (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let executable = bundle.executableURL,
                      FileManager.default.isExecutableFile(atPath: executable.path),
                      bundle.bundleIdentifier != "com.kozono.loupe.host",
                      bundle.bundleIdentifier != "com.kozono.loupe.demo" else { continue }
                let name = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle.localizedInfoDictionary?["CFBundleName"] as? String)
                    ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                entries[url.path] = DesktopApplication(url: url, name: name)
            }
        }
        return entries.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

/// Invoke the App's Command +/−/0 menu equivalent. AppKit can ignore a keyboard
/// event posted directly to a PID even while that App owns keyboard focus.
func performAppZoomShortcut(_ action: UInt8, targetPID: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(targetPID)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard let menu = axValue(app, kAXMenuBarAttribute) else { return false }
    let characters: Set<String>
    switch action {
    case 16: characters = ["+", "="]
    case 17: characters = ["-", "−"]
    case 18: characters = ["0"]
    default: return false
    }
    func find(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        if let character = axValue(element, kAXMenuItemCmdCharAttribute) as? String,
           characters.contains(character),
           let modifiers = axValue(element, kAXMenuItemCmdModifiersAttribute) as? NSNumber,
           (modifiers.intValue == 0 || (action != 18 && modifiers.intValue == 1)),
           axValue(element, kAXEnabledAttribute) as? Bool == true {
            return element
        }
        for child in (axValue(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            if let match = find(child, depth: depth + 1) { return match }
        }
        return nil
    }
    guard let item = find(menu as! AXUIElement) else { return false }
    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
}

func axWindow(pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    if let value = axValue(app, kAXFocusedWindowAttribute) { return (value as! AXUIElement) }
    return (axValue(app, kAXWindowsAttribute) as? [AXUIElement])?.first
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let position = axValue(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let size = axValue(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
    return CGRect(origin: point, size: dimensions)
}

func isWorkspaceWindowFrame(_ frame: CGRect, in bounds: CGRect) -> Bool {
    guard frame.width > 80, frame.height > 80,
          bounds.contains(CGPoint(x: frame.minX + 40, y: frame.minY + 40)) else { return false }
    let intersection = frame.intersection(bounds)
    return !intersection.isNull && intersection.width * intersection.height >=
        min(frame.width, bounds.width) * min(frame.height, bounds.height) * 0.5
}

/// Pick once, before activation or reopening changes the app's focused window.
func axApplicationWindow(pid: pid_t, workspaceBounds: CGRect? = nil) -> AXUIElement? {
    if let workspaceBounds, let existing = axWorkspaceWindow(pid: pid, on: workspaceBounds) { return existing }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    func usable(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        guard axValue(window, kAXRoleAttribute) as? String == kAXWindowRole,
              let frame = axFrame(window), frame.width > 80, frame.height > 80 else { return nil }
        return window
    }
    if let focused = usable(axValue(app, kAXFocusedWindowAttribute)) { return focused }
    if let main = usable(axValue(app, kAXMainWindowAttribute)) { return main }
    return ((axValue(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []).compactMap { usable($0) }.first
}

enum WorkspaceWindowOperation { case minimize, close, quit }

/// WindowServer and AX can publish different titles for the same browser window.
/// Geometry within the owning process identifies a unique window; titles only
/// resolve multiple windows sharing that rectangle.
func axWindowMatchingVisibleFrame(_ frame: CGRect, title: String?, windows: [AXUIElement]) -> AXUIElement? {
    let matches = windows.filter { window in
        guard axValue(window, kAXRoleAttribute) as? String == kAXWindowRole,
              axValue(window, kAXMinimizedAttribute) as? Bool != true,
              let ax = axFrame(window) else { return false }
        return abs(ax.minX - frame.minX) < 3 && abs(ax.minY - frame.minY) < 3
            && abs(ax.width - frame.width) < 3 && abs(ax.height - frame.height) < 3
    }
    if matches.count == 1 { return matches.first }
    guard let title, !title.isEmpty else { return nil }
    let titled = matches.filter { axValue($0, kAXTitleAttribute) as? String == title }
    return titled.count == 1 ? titled.first : nil
}

/// A captured window, rather than an application name or the last app opened.
/// Revalidate its display before operating, including after menu tracking.
@MainActor
struct WorkspaceWindowTarget {
    let application: NSRunningApplication
    let window: AXUIElement
    let displayID: CGDirectDisplayID

    static func capture(on displayID: CGDirectDisplayID) throws -> WorkspaceWindowTarget {
        guard AXIsProcessTrusted() else { throw desktopError("请为掌桌开启辅助功能权限。") }
        guard CGDisplayIsActive(displayID) == 1, displayID != CGMainDisplayID(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(), app.activationPolicy == .regular,
              app.bundleIdentifier != "com.kozono.loupe.host",
              app.bundleIdentifier != "com.kozono.loupe.demo" else {
            throw desktopError("请先点一下工作区里要操作的 App")
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let focused = axValue(element, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            throw desktopError("当前 App 没有可操作的窗口")
        }
        let target = WorkspaceWindowTarget(application: app, window: focused as! AXUIElement, displayID: displayID)
        try target.validate()
        return target
    }

    /// WindowServer order selects the window the phone actually shows, even
    /// when keyboard focus belongs to the main display or the launcher search.
    static func visibleTargets(on displayID: CGDirectDisplayID) -> [WorkspaceWindowTarget] {
        guard AXIsProcessTrusted(), displayID != CGMainDisplayID(), CGDisplayIsActive(displayID) == 1 else { return [] }
        let bounds = CGDisplayBounds(displayID)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var windowsByPID: [pid_t: [AXUIElement]] = [:]
        var targets: [WorkspaceWindowTarget] = []
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let data = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: data as CFDictionary),
                  isWorkspaceWindowFrame(frame, in: bounds),
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular,
                  app.bundleIdentifier != "com.kozono.loupe.host",
                  app.bundleIdentifier != "com.kozono.loupe.demo" else { continue }
            if windowsByPID[pid] == nil {
                let element = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(element, 0.25)
                windowsByPID[pid] = axValue(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
            }
            // Match the visible WindowServer rectangle to a live AX window;
            // never substitute another window from the same app on the main screen.
            // An ambiguous or inaccessible top window blocks the action;
            // don't fall through and minimize a window hidden underneath it.
            guard let window = axWindowMatchingVisibleFrame(frame,
                title: info[kCGWindowName as String] as? String, windows: windowsByPID[pid] ?? []) else { break }
            let target = WorkspaceWindowTarget(application: app, window: window, displayID: displayID)
            guard (try? target.validate()) != nil else { break }
            targets.append(target)
        }
        return targets
    }

    static func captureVisible(on displayID: CGDirectDisplayID) throws -> WorkspaceWindowTarget {
        guard AXIsProcessTrusted() else { throw desktopError("请为掌桌开启辅助功能权限。") }
        guard let target = visibleTargets(on: displayID).first else {
            throw desktopError("工作区没有可最小化的窗口")
        }
        return target
    }

    func validate(allowMinimized: Bool = false) throws {
        guard !application.isTerminated, CGDisplayIsActive(displayID) == 1,
              displayID != CGMainDisplayID(),
              axValue(window, kAXRoleAttribute) as? String == kAXWindowRole,
              (allowMinimized || axValue(window, kAXMinimizedAttribute) as? Bool != true),
              let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: CGDisplayBounds(displayID)) else {
            throw desktopError("请先点一下工作区里的窗口；当前窗口不在工作区")
        }
    }

    func perform(_ operation: WorkspaceWindowOperation) throws {
        try validate()
        switch operation {
        case .minimize:
            guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
                throw desktopError("这个窗口不支持最小化")
            }
        case .close:
            guard let button = axValue(window, kAXCloseButtonAttribute),
                  CFGetTypeID(button) == AXUIElementGetTypeID(),
                  axValue(button as! AXUIElement, kAXEnabledAttribute) as? Bool != false,
                  AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success else {
                throw desktopError("这个窗口不支持关闭")
            }
        case .quit:
            guard application.terminate() else { throw desktopError("App 没有接受退出请求，请在 App 内退出") }
        }
    }

    func sendToMainDisplay(preserveMinimized: Bool = false, cascadeIndex: Int = 0,
                           destinationMainID: CGDirectDisplayID? = nil,
                           layoutMemory: WorkspaceWindowLayoutMemory? = nil) async throws {
        try validate(allowMinimized: preserveMinimized)
        try Task.checkCancellation()
        let mainID = destinationMainID ?? CGMainDisplayID()
        guard mainID == CGMainDisplayID() else { throw desktopError("主屏已变化，请重试") }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == mainID
        }), let original = axFrame(window) else { throw desktopError("暂时无法取得主屏或窗口位置") }
        guard axValue(window, "AXFullScreen") as? Bool != true else {
            throw desktopError("请先退出 App 的系统全屏，再送回主屏")
        }
        let wasMinimized = axValue(window, kAXMinimizedAttribute) as? Bool == true
        func windowServerRecords() -> [(CGWindowID, CGRect, String?)] {
            let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            return list.compactMap { info in
                guard info[kCGWindowOwnerPID as String] as? pid_t == application.processIdentifier,
                      info[kCGWindowLayer as String] as? Int == 0,
                      let id = info[kCGWindowNumber as String] as? CGWindowID,
                      let data = info[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: data as CFDictionary) else { return nil }
                return (id, frame, info[kCGWindowName as String] as? String)
            }
        }
        func sameFrame(_ first: CGRect, _ second: CGRect) -> Bool {
            abs(first.minX - second.minX) < 8 && abs(first.minY - second.minY) < 8
                && abs(first.width - second.width) < 8 && abs(first.height - second.height) < 8
        }
        func sourceWindowIDs() -> Set<CGWindowID> {
            let matches = windowServerRecords().filter { sameFrame($0.1, original) }
            let title = axValue(window, kAXTitleAttribute) as? String
            let titled = matches.filter { title != nil && $0.2 == title }
            return Set((titled.count == 1 ? titled : matches).map { $0.0 })
        }
        var sourceIDs = sourceWindowIDs()
        var temporarilyRestored = false
        var movedTowardMain = false
        defer {
            // Even a canceled or failed return must restore the minimized state.
            if temporarilyRestored, !application.isTerminated {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }
        }
        let main = CGDisplayBounds(mainID)
        let visible = screen.visibleFrame
        let area = CGRect(x: main.minX + visible.minX - screen.frame.minX,
            y: main.minY + screen.frame.maxY - visible.maxY,
            width: visible.width, height: visible.height).insetBy(dx: 12, dy: 12)
        guard area.width > 80, area.height > 80 else { throw desktopError("主屏可用区域太小") }
        layoutMemory?.rememberWorkspace(application, window: window)
        let home = layoutMemory?.homeFrame(application, window: window, area: area)
        func centeredPosition(for size: CGSize) -> CGPoint {
            let width = min(size.width, area.width), height = min(size.height, area.height)
            if let home {
                return CGPoint(x: min(area.maxX - width, max(area.minX, home.minX)),
                    y: min(area.maxY - height, max(area.minY, home.minY)))
            }
            let offset = CGFloat(max(0, cascadeIndex) % 8) * 24
            return CGPoint(x: min(area.maxX - width, area.midX - width / 2 + offset),
                y: min(area.maxY - height, area.midY - height / 2 + offset))
        }
        func move(_ position: CGPoint) throws {
            var point = position
            guard let value = AXValueCreate(.cgPoint, &point),
                  AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success else {
                throw desktopError("这个窗口暂时无法送回主屏")
            }
            movedTowardMain = true
        }
        func validateDuringReturn() async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 1.5
            repeat {
                try Task.checkCancellation()
                guard !application.isTerminated, CGMainDisplayID() == mainID,
                      CGDisplayIsActive(displayID) == 1 else {
                    throw desktopError("窗口或屏幕已发生变化，请重试")
                }
                let role = axValue(window, kAXRoleAttribute) as? String
                let frame = axFrame(window)
                if let role, let frame {
                    guard role == kAXWindowRole,
                          isWorkspaceWindowFrame(frame, in: CGDisplayBounds(displayID))
                            || (movedTowardMain && isWorkspaceWindowFrame(frame, in: main)) else {
                        throw desktopError("窗口或屏幕已发生变化，请重试")
                    }
                    return
                }
                // Browsers may briefly stop answering AX during deminiaturization.
                // Keep the captured window; never replace it with another window.
                try await Task.sleep(nanoseconds: 50_000_000)
            } while ProcessInfo.processInfo.systemUptime < deadline
            throw desktopError("暂时无法读取窗口状态，请稍后重试")
        }
        func restoreMinimizedForMove() async throws {
            try Task.checkCancellation()
            // The initial move may already have succeeded while minimized.
            // Restoring size must keep operating on this captured window even
            // after its position crosses onto the main display.
            try await validateDuringReturn()
            guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
                throw desktopError("这个最小化窗口暂时无法送回主屏")
            }
            temporarilyRestored = true
            try await waitForWindowPlacementToSettle(window, application: application)
            try Task.checkCancellation()
            try await validateDuringReturn()
            guard CGMainDisplayID() == mainID else { throw desktopError("主屏已变化，请重试") }
            if sourceIDs.isEmpty { sourceIDs = sourceWindowIDs() }
        }
        var size = home?.size ?? CGSize(width: min(original.width, area.width), height: min(original.height, area.height))
        // Resizing a minimized window requires deminiaturization. Do it before
        // moving, so AppKit does not animate from a stale source-screen frame.
        if wasMinimized, size != original.size { try await restoreMinimizedForMove() }
        // Move before resizing: apps may constrain size on their previous screen.
        do { try move(centeredPosition(for: size)) }
        catch {
            guard preserveMinimized, wasMinimized else { throw error }
            try await restoreMinimizedForMove()
            try move(centeredPosition(for: size))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        // Some apps accept AXPosition while minimized but silently ignore it.
        // Restore only if the actual window is still on the source display.
        if wasMinimized, !temporarilyRestored, let frame = axFrame(window),
           isWorkspaceWindowFrame(frame, in: CGDisplayBounds(displayID)) {
            try await restoreMinimizedForMove()
            try move(centeredPosition(for: size))
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if size != original.size, wasMinimized, !temporarilyRestored {
            try await restoreMinimizedForMove()
            try move(centeredPosition(for: size))
        }
        if size != original.size, let value = AXValueCreate(.cgSize, &size) {
            // Non-resizable windows still return with their title bar reachable.
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            try await waitForWindowPlacementToSettle(window, application: application)
        }
        try Task.checkCancellation()
        guard !application.isTerminated, CGMainDisplayID() == mainID,
              let frame = axFrame(window) else { throw desktopError("窗口或主屏已发生变化，请重试") }
        let position = centeredPosition(for: frame.size)
        try move(position)
        try await waitForWindowPlacementToSettle(window, application: application)
        guard let result = axFrame(window),
              abs(result.minX - position.x) < 8, abs(result.minY - position.y) < 8,
              area.contains(CGPoint(x: result.minX + 40, y: result.minY + 20)) else {
            throw desktopError("App 未接受窗口位置，请稍后重试")
        }
        // AX may briefly echo the requested position even when an app refuses
        // the actual move. Confirm a captured source WindowServer window moved,
        // instead of accepting a pre-existing main-screen window from this app.
        if !sourceIDs.isEmpty {
            var verified = false
            for _ in 0..<24 {
                try Task.checkCancellation()
                guard CGMainDisplayID() == mainID else { throw desktopError("主屏已变化，请重试") }
                if windowServerRecords().contains(where: { sourceIDs.contains($0.0) && sameFrame($0.1, result) }) {
                    verified = true
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard verified else {
                #if WORKSPACE_TESTING
                print("return verification: pid=\(application.processIdentifier) ids=\(sourceIDs) expected=\(result) records=\(windowServerRecords())")
                #endif
                throw desktopError("App 未接受窗口位置，请稍后重试")
            }
        }
        if wasMinimized {
            if axValue(window, kAXMinimizedAttribute) as? Bool != true {
                guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
                    throw desktopError("窗口已送回，但无法保留最小化状态")
                }
                for _ in 0..<30 {
                    try Task.checkCancellation()
                    if axValue(window, kAXMinimizedAttribute) as? Bool == true { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            guard axValue(window, kAXMinimizedAttribute) as? Bool == true else {
                throw desktopError("窗口已送回，但最小化状态未恢复")
            }
        }
        temporarilyRestored = false
        layoutMemory?.didReturnHome(application, window: window)
    }
}

func axWorkspaceWindow(pid: pid_t, on bounds: CGRect) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    let windows = (axValue(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    func isInWorkspace(_ window: AXUIElement) -> Bool {
        // Some apps include desktop scroll areas in AXWindows. Geometry alone
        // must not turn these elements into movable application windows.
        guard axValue(window, kAXRoleAttribute) as? String == kAXWindowRole,
              let frame = axFrame(window) else { return false }
        return isWorkspaceWindowFrame(frame, in: bounds)
    }
    if let focused = axValue(app, kAXFocusedWindowAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID(),
       isInWorkspace(focused as! AXUIElement) { return (focused as! AXUIElement) }
    return windows.first(where: isInWorkspace)
}

/// Window animations can temporarily disagree with AX's requested rectangle.
/// Wait for the actual window to settle before issuing the next placement step.
@MainActor
func waitForWindowPlacementToSettle(_ window: AXUIElement, application: NSRunningApplication) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 1.5
    var previous: CGRect?
    var stableSince: TimeInterval?
    while ProcessInfo.processInfo.systemUptime < deadline {
        try Task.checkCancellation()
        guard !application.isTerminated else { return }
        guard let frame = axFrame(window) else {
            // A missing AX response during an animation is not a settled window.
            previous = nil; stableSince = nil
            try await Task.sleep(nanoseconds: 50_000_000)
            continue
        }
        let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        let matches = records.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == application.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let data = info[kCGWindowBounds as String] as? [String:Any],
                  let actual = CGRect(dictionaryRepresentation:data as CFDictionary) else { return false }
            return abs(actual.minX-frame.minX)<3 && abs(actual.minY-frame.minY)<3 &&
                abs(actual.width-frame.width)<3 && abs(actual.height-frame.height)<3
        }
        let now = ProcessInfo.processInfo.systemUptime
        if matches, previous == frame {
            if let stableSince, now-stableSince >= 0.15 { return }
            if stableSince == nil { stableSince = now }
        } else { stableSince = nil }
        previous = frame
        try await Task.sleep(nanoseconds:50_000_000)
    }
}

@MainActor
func placeApplication(_ app: NSRunningApplication, on bounds: CGRect, bottomInset: CGFloat = 0,
                      preferredWindow: AXUIElement? = nil, layoutMemory: WorkspaceWindowLayoutMemory? = nil,
                      restoreLayout: Bool = true, activateWindow: Bool = true) async throws -> AXUIElement {
    guard AXIsProcessTrusted() else { throw desktopError("请在系统设置中为掌桌开启辅助功能权限。") }
    var selected = preferredWindow ?? axApplicationWindow(pid: app.processIdentifier, workspaceBounds: bounds)
    for _ in 0..<20 where selected == nil {
        try Task.checkCancellation()
        try await Task.sleep(nanoseconds: 100_000_000)
        selected = axApplicationWindow(pid: app.processIdentifier, workspaceBounds: bounds)
    }
    guard let window = selected else { throw desktopError("应用没有可移入工作区的窗口；请先打开一个窗口再重试。") }
    layoutMemory?.captureBeforeMove(app, window: window)
    if axValue(window, kAXMinimizedAttribute) as? Bool == true {
        guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
            throw desktopError("这个窗口无法从最小化恢复")
        }
        try await waitForWindowPlacementToSettle(window, application: app)
    }
    if axValue(window, "AXFullScreen") as? Bool == true {
        guard AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse) == .success else {
            throw desktopError("请先退出 App 的系统全屏，再移入工作区")
        }
        for _ in 0..<25 {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 100_000_000)
            if axValue(window, "AXFullScreen") as? Bool != true { break }
        }
        guard axValue(window, "AXFullScreen") as? Bool != true else {
            throw desktopError("App 尚未退出系统全屏，请稍后再试")
        }
        try await Task.sleep(nanoseconds: 300_000_000)
    }
    layoutMemory?.captureBeforeMove(app, window: window)
    let fitted = CGRect(x: bounds.minX + 12, y: bounds.minY + 30,
        width: bounds.width - 24, height: bounds.height - 42 - bottomInset)
    let target = (restoreLayout ? layoutMemory?.workspaceFrame(app, window: window) : nil) ?? fitted
    for attempt in 0..<3 {
        try Task.checkCancellation()
        do {
            var size = target.size, position = target.origin
            // Move first. AppKit can constrain resizing on the original screen.
            if let value = AXValueCreate(.cgPoint, &position) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            let sizeResult = AXValueCreate(.cgSize, &size).map {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, $0)
            }
            try await waitForWindowPlacementToSettle(window, application: app)
            let positionResult = AXValueCreate(.cgPoint, &position).map {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, $0)
            }
            try await waitForWindowPlacementToSettle(window, application: app)
            if let frame = axFrame(window) {
                print("desktop placement \(attempt): size=\(sizeResult?.rawValue ?? -1) position=\(positionResult?.rawValue ?? -1) frame=\(frame)")
                // macOS may pin an oversized window to the display edge instead
                // of accepting our inset. It is still a valid workspace placement.
                let placedX = abs(frame.minX - target.minX) < 8 ||
                    (frame.width > bounds.width && abs(frame.minX - bounds.minX) < 8)
                let placedY = abs(frame.minY - target.minY) < 8 ||
                    (frame.height > bounds.height && abs(frame.minY - bounds.minY) < 8)
                if placedX, placedY,
                   isWorkspaceWindowFrame(frame, in: bounds) {
                    // Minimum-size constraints are valid; never enter a system
                    // full-screen Space to try to bypass an app's window limits.
                    if activateWindow { try await activateWorkspaceWindow(app, window: window, on: bounds) }
                    try await waitForWindowPlacementToSettle(window, application: app)
                    // Activation updates AppKit's owning screen. Reapply once
                    // after that transition so the old screen cannot cap size.
                    if let current = axFrame(window), current != target {
                        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
                        try await waitForWindowPlacementToSettle(window, application: app)
                        if let value = AXValueCreate(.cgPoint, &position) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
                        try await waitForWindowPlacementToSettle(window, application: app)
                    }
                    if let final = axFrame(window), isWorkspaceWindowFrame(final, in: bounds),
                       (abs(final.minX - target.minX) < 8 || (final.width > bounds.width && abs(final.minX - bounds.minX) < 8)),
                       (abs(final.minY - target.minY) < 8 || (final.height > bounds.height && abs(final.minY - bounds.minY) < 8)),
                       layoutMemory?.frameMatchesWindowServer(app, window: window) != false {
                        layoutMemory?.rememberWorkspace(app, window: window)
                        return window
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if attempt == 2 { throw error }
        }
        try await Task.sleep(nanoseconds: 150_000_000)
    }
    throw desktopError("应用没有可移入小屏的窗口；可先在主屏打开一个窗口再重试。")
}

@MainActor
func openWorkspaceApplication(at url: URL, on bounds: CGRect) async throws
    -> (application: NSRunningApplication, window: AXUIElement) {
    guard AXIsProcessTrusted() else { throw desktopError("请在系统设置中为掌桌开启辅助功能权限。") }
    try Task.checkCancellation()
    let running = NSWorkspace.shared.runningApplications.first {
        $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
    }
    // Preserve a usable window before reopening can select a different sibling.
    if let running, let window = axApplicationWindow(pid: running.processIdentifier, workspaceBounds: bounds) {
        return (running, window)
    }
    if let running {
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windows) == .success else {
            throw desktopError("暂时无法读取应用窗口，请稍后重试")
        }
    }
    // A running process may have no windows after its last window was closed.
    // Launch Services must deliver the reopen event, just as clicking its Dock icon does.
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    let application = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    while ProcessInfo.processInfo.systemUptime < deadline {
        try Task.checkCancellation()
        guard !application.isTerminated else { throw desktopError("应用已退出，请重新打开") }
        if let window = axApplicationWindow(pid: application.processIdentifier, workspaceBounds: bounds) {
            return (application, window)
        }
        try await Task.sleep(nanoseconds: 150_000_000)
    }
    throw desktopError("应用暂时没有可用窗口，请稍后重试")
}

@MainActor
func presentWorkspaceApplication(_ app: NSRunningApplication, on bounds: CGRect, bottomInset: CGFloat,
                                 preferredWindow: AXUIElement? = nil,
                                 layoutMemory: WorkspaceWindowLayoutMemory? = nil) async throws -> AXUIElement {
    let selected = preferredWindow ?? axApplicationWindow(pid: app.processIdentifier, workspaceBounds: bounds)
    if let window = selected, let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: bounds),
       axValue(window, "AXFullScreen") as? Bool != true {
        if axValue(window, kAXMinimizedAttribute) as? Bool == true {
            guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
                throw desktopError("这个窗口无法从最小化恢复")
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try Task.checkCancellation()
        try await activateWorkspaceWindow(app, window: window, on: bounds)
        layoutMemory?.rememberWorkspace(app, window: window)
        return window
    }
    return try await placeApplication(app, on: bounds, bottomInset: bottomInset, preferredWindow: selected,
        layoutMemory: layoutMemory)
}

func workspacePlacementMessage(_ window: AXUIElement, in bounds: CGRect, bottomInset: CGFloat) -> String {
    if let frame = axFrame(window), frame.width > bounds.width - 24 + 8 || frame.height > bounds.height - 42 - bottomInset + 8 {
        return "已移入工作区；App 的最小窗口尺寸较大，部分内容可能超出画面"
    }
    return "窗口已移入工作区，保留应用栏空间"
}

func desktopError(_ message: String) -> NSError {
    NSError(domain: "loupe.desktop", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func axDescendant(_ element: AXUIElement, role: String, depth: Int = 0) -> AXUIElement? {
    if axValue(element, kAXRoleAttribute) as? String == role { return element }
    guard depth < 10 else { return nil }
    for child in (axValue(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        if let result = axDescendant(child, role: role, depth: depth + 1) { return result }
    }
    return nil
}
