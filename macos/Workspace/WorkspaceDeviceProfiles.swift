import AppKit

struct WorkspaceDeviceProfile: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var ratio: String
    var barPosition: WorkspaceBarPosition
    var menuSize: WorkspaceMenuSize
    var previewZoom: Double
}

final class WorkspaceDeviceProfiles {
    static let preferenceKey = "workspaceDeviceProfiles"
    static let selectionKey = "workspaceDeviceProfileSelection"
    static let previewZoomKey = "workspacePreviewZooms"
    let defaults: UserDefaults
    private(set) var profiles: [WorkspaceDeviceProfile]
    var selectedID: UUID? {
        get { defaults.string(forKey: Self.selectionKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue { defaults.set(newValue.uuidString, forKey: Self.selectionKey) }
            else { defaults.removeObject(forKey: Self.selectionKey) }
        }
    }
    var selected: WorkspaceDeviceProfile? { profiles.first { $0.id == selectedID } }
    init(defaults: UserDefaults = WorkspacePreferenceDomain.defaults) {
        self.defaults = defaults
        profiles = defaults.data(forKey: Self.preferenceKey)
            .flatMap { try? JSONDecoder().decode([WorkspaceDeviceProfile].self, from: $0) } ?? []
        profiles.removeAll { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.previewZoom.isFinite }
        if selected == nil { selectedID = nil }
    }
    func layoutKey(ratio: String) -> String {
        "\(selected?.id.uuidString ?? "current"):\(ratio)"
    }
    @discardableResult
    func save(name: String, ratio: String, barPosition: WorkspaceBarPosition,
              menuSize: WorkspaceMenuSize, previewZoom: Double) throws -> WorkspaceDeviceProfile {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 24 else { throw workspaceError("名称请填写 1–24 个字符。") }
        let existing = profiles.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        let profile = WorkspaceDeviceProfile(id: existing?.id ?? UUID(), name: name, ratio: ratio,
            barPosition: barPosition, menuSize: menuSize, previewZoom: min(4, max(1, previewZoom)))
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile }
        else { profiles.append(profile) }
        try persist()
        selectedID = profile.id
        return profile
    }
    func deleteSelected() throws {
        guard let id = selected?.id else { return }
        profiles.removeAll { $0.id == id }
        try persist(); selectedID = nil
        let prefix = id.uuidString + ":"
        let zooms = (defaults.dictionary(forKey: Self.previewZoomKey) ?? [:]).filter { !$0.key.hasPrefix(prefix) }
        defaults.set(zooms, forKey: Self.previewZoomKey)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("workspacePreviewFrame:" + prefix) {
            defaults.removeObject(forKey: key)
        }
    }
    func zoom(for key: String, fallback: Double = 1) -> Double {
        let value = (defaults.dictionary(forKey: Self.previewZoomKey)?[key] as? NSNumber)?.doubleValue ?? fallback
        return value.isFinite ? min(4, max(1, value)) : 1
    }
    func rememberZoom(_ value: Double, for key: String) {
        guard value.isFinite else { return }
        var values = defaults.dictionary(forKey: Self.previewZoomKey) ?? [:]
        values[key] = min(4, max(1, value))
        defaults.set(values, forKey: Self.previewZoomKey)
    }
    private func persist() throws { defaults.set(try JSONEncoder().encode(profiles), forKey: Self.preferenceKey) }
}

/// Local console/preview frames use AppKit coordinates. Reusing saved geometry
/// always clamps it to a physical screen's current visible area.
final class WorkspaceLocalWindowMemory {
    static let consoleKey = "workspaceConsoleFrame"
    static let pageKey = "workspaceConsolePage"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = WorkspacePreferenceDomain.defaults) { self.defaults = defaults }
    func save(_ window: NSWindow, key: String, excludingDisplayID: CGDirectDisplayID = 0) {
        guard let screen = window.screen, window.isVisible, !window.isMiniaturized,
              displayID(of: screen) != 0, displayID(of: screen) != excludingDisplayID else { return }
        let frame = WorkspaceSavedFrame(frame: window.frame, area: screen.visibleFrame)
        if let data = try? JSONEncoder().encode(frame) { defaults.set(data, forKey: key) }
    }
    func restore(_ window: NSWindow, key: String, screen: NSScreen) -> Bool {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(WorkspaceSavedFrame.self, from: data),
              let frame = saved.fitted(to: screen.visibleFrame),
              frame.width >= window.minSize.width, frame.height >= window.minSize.height else { return false }
        window.setFrame(frame, display: false); return true
    }
    func savePage(_ page: WorkspaceConsolePage) { defaults.set(page.rawValue, forKey: Self.pageKey) }
    var page: WorkspaceConsolePage {
        (defaults.object(forKey: Self.pageKey) as? Int).flatMap(WorkspaceConsolePage.init(rawValue:)) ?? .workspace
    }
    private func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
