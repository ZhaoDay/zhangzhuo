import AppKit
import ApplicationServices

/// Geometry is stored in logical points, relative to the available area of
/// its own screen. A portrait workspace never scales the main-screen layout.
struct WorkspaceSavedFrame: Codable {
    let frame: CGRect
    let area: CGRect

    func fitted(to destination: CGRect) -> CGRect? {
        guard frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 80, frame.height > 80,
              area.width > 80, area.height > 80,
              destination.width > 80, destination.height > 80 else { return nil }
        let size = CGSize(width: min(frame.width, destination.width), height: min(frame.height, destination.height))
        let center: CGPoint
        if area == destination { center = CGPoint(x: frame.midX, y: frame.midY) }
        else {
            center = CGPoint(x: destination.minX + (frame.midX - area.minX) / area.width * destination.width,
                y: destination.minY + (frame.midY - area.minY) / area.height * destination.height)
        }
        return CGRect(x: min(destination.maxX - size.width, max(destination.minX, center.x - size.width / 2)),
            y: min(destination.maxY - size.height, max(destination.minY, center.y - size.height / 2)),
            width: size.width, height: size.height)
    }
}

enum WorkspacePreferenceDomain {
    #if WORKSPACE_TESTING
    static let name = "com.kozono.loupe.layout-testing.\(getpid())"
    static let defaults = UserDefaults(suiteName: name)!
    static func cleanUp() { defaults.removePersistentDomain(forName: name) }
    #else
    static let defaults = UserDefaults.standard
    static func cleanUp() {}
    #endif
}

/// An application name is not a window identity. Only a surviving WindowServer
/// window in the same process launch may reuse persisted geometry.
@MainActor
final class WorkspaceWindowLayoutMemory {
    static let preferenceKey = "workspaceWindowLayouts"
    struct Identity: Codable, Equatable, Hashable {
        let pid: pid_t
        let launchedAt: Date
        let bundle: String
        let windowID: CGWindowID
    }
    struct Entry: Codable {
        let identity: Identity
        var home: WorkspaceSavedFrame?
        var homeScreen: String?
        var workspaces: [String: WorkspaceSavedFrame] = [:]
        var lastWorkspaceDisplay: CGDirectDisplayID = 0
        var isInWorkspace = false
    }
    struct Context {
        let key: String
        let displayID: CGDirectDisplayID
        let bounds: CGRect
        let area: CGRect
    }
    var context: Context?
    private let defaults: UserDefaults
    private var entries: [Entry]
    private var references: [Identity: AXUIElement] = [:]

    init(defaults: UserDefaults = WorkspacePreferenceDomain.defaults) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.preferenceKey)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        prune()
    }
    private func prune() {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let activeIDs = Set(list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        entries.removeAll { entry in
            guard let app = NSRunningApplication(processIdentifier: entry.identity.pid),
                  app.launchDate == entry.identity.launchedAt else { return true }
            return app.isTerminated || !activeIDs.contains(entry.identity.windowID)
                || (app.bundleIdentifier ?? app.bundleURL?.path ?? "") != entry.identity.bundle
        }
        entries = Array(entries.suffix(256))
        references = references.filter { key, _ in entries.contains { $0.identity == key } }
    }
    private func save() {
        prune()
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.preferenceKey) }
    }
    private func identity(_ app: NSRunningApplication, _ window: AXUIElement) -> Identity? {
        guard !app.isTerminated, let launched = app.launchDate, let frame = axFrame(window) else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        if let known = references.first(where: { id, reference in
            id.pid == app.processIdentifier && id.launchedAt == launched && CFEqual(reference, window)
                && list.contains { $0[kCGWindowOwnerPID as String] as? pid_t == id.pid
                    && $0[kCGWindowNumber as String] as? CGWindowID == id.windowID }
        }) { return known.key }
        let matching = list.filter {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  $0[kCGWindowLayer as String] as? Int == 0,
                  let raw = $0[kCGWindowBounds as String] as? [String: Any],
                  let actual = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
            return abs(frame.minX - actual.minX) < 3 && abs(frame.minY - actual.minY) < 3
                && abs(frame.width - actual.width) < 3 && abs(frame.height - actual.height) < 3
        }
        let title = axValue(window, kAXTitleAttribute) as? String
        let titled = matching.filter { title != nil && $0[kCGWindowName as String] as? String == title }
        let candidates = titled.count == 1 ? titled : matching
        guard candidates.count == 1, let windowID = candidates[0][kCGWindowNumber as String] as? CGWindowID else { return nil }
        let identity = Identity(pid: app.processIdentifier, launchedAt: launched,
            bundle: app.bundleIdentifier ?? app.bundleURL?.path ?? "", windowID: windowID)
        references[identity] = window
        return identity
    }
    private func index(_ app: NSRunningApplication, _ window: AXUIElement, create: Bool = false) -> Int? {
        guard let id = identity(app, window) else { return nil }
        if let index = entries.firstIndex(where: { $0.identity == id }) { return index }
        guard create else { return nil }
        entries.append(Entry(identity: id))
        return entries.count - 1
    }
    static func mainScreenArea() -> CGRect? {
        let id = CGMainDisplayID(), bounds = CGDisplayBounds(id)
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return nil }
        let visible = screen.visibleFrame
        return CGRect(x: bounds.minX + visible.minX - screen.frame.minX,
            y: bounds.minY + screen.frame.maxY - visible.maxY,
            width: visible.width, height: visible.height).insetBy(dx: 12, dy: 12)
    }
    private static func mainScreenIdentity() -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
    func captureBeforeMove(_ app: NSRunningApplication, window: AXUIElement) {
        guard axValue(window, "AXFullScreen") as? Bool != true,
              let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: CGDisplayBounds(CGMainDisplayID())),
              let area = Self.mainScreenArea(), let i = index(app, window, create: true) else { return }
        // Screen recreation can automatically rehome the window. Keep its
        // pre-transfer main layout until the user explicitly sends it back.
        if entries[i].isInWorkspace && CGDisplayIsActive(entries[i].lastWorkspaceDisplay) != 1 { return }
        entries[i].home = WorkspaceSavedFrame(frame: frame, area: area)
        entries[i].homeScreen = Self.mainScreenIdentity()
        save()
    }
    func workspaceFrame(_ app: NSRunningApplication, window: AXUIElement) -> CGRect? {
        guard let context, let i = index(app, window),
              let saved = entries[i].workspaces[context.key] else { return nil }
        return saved.fitted(to: context.area)
    }
    func rememberWorkspace(_ app: NSRunningApplication, window: AXUIElement) {
        guard let context, let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: context.bounds),
              let i = index(app, window, create: true) else { return }
        entries[i].workspaces[context.key] = WorkspaceSavedFrame(frame: frame, area: context.area)
        entries[i].isInWorkspace = true
        entries[i].lastWorkspaceDisplay = context.displayID
        save()
    }
    func captureWorkspaceLayouts() {
        for (app, window) in managedWorkspaceWindows() { rememberWorkspace(app, window: window) }
    }
    func removeLayouts(for profileID: UUID) {
        let prefix = profileID.uuidString + ":"
        for i in entries.indices {
            entries[i].workspaces = entries[i].workspaces.filter { !$0.key.hasPrefix(prefix) }
        }
        save()
    }
    func managedWorkspaceWindows() -> [(NSRunningApplication, AXUIElement)] {
        guard let context, CGDisplayIsActive(context.displayID) == 1 else { return [] }
        var windows: [(NSRunningApplication, AXUIElement)] = []
        // Event driven: only run when leaving a preset/session, not on a timer.
        let pids = Set(entries.filter(\.isInWorkspace).map(\.identity.pid))
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.15)
            for window in axValue(ax, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                if let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: context.bounds),
                   index(app, window) != nil { windows.append((app, window)) }
            }
        }
        return windows
    }
    func homeFrame(_ app: NSRunningApplication, window: AXUIElement, area: CGRect) -> CGRect? {
        guard let i = index(app, window), entries[i].homeScreen == Self.mainScreenIdentity() else { return nil }
        return entries[i].home?.fitted(to: area)
    }
    func didReturnHome(_ app: NSRunningApplication, window: AXUIElement) {
        guard let i = index(app, window) else { return }
        entries[i].isInWorkspace = false
        save()
    }
    func frameMatchesWindowServer(_ app: NSRunningApplication, window: AXUIElement) -> Bool {
        guard let id = identity(app, window), let frame = axFrame(window) else { return false }
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.contains {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == id.pid,
                  $0[kCGWindowNumber as String] as? CGWindowID == id.windowID,
                  let raw = $0[kCGWindowBounds as String] as? [String: Any],
                  let actual = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
            return abs(frame.minX - actual.minX) < 3 && abs(frame.minY - actual.minY) < 3
                && abs(frame.width - actual.width) < 3 && abs(frame.height - actual.height) < 3
        }
    }
    #if WORKSPACE_TESTING
    var rememberedWindowCount: Int { entries.count }
    #endif
}
