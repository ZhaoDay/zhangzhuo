import AppKit

/// Fixed shortcuts, not background processes. Both surfaces read the same store.
struct WorkspaceAppPreferences {
    static let maximumPinned = 4
    static let maximumRecent = 3
    let defaults: UserDefaults

    static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }
    var pinnedURLs: [URL] {
        var seen = Set<String>()
        return Array((defaults.stringArray(forKey: "launcherPinnedApplications") ?? []).compactMap { path in
            let url = Self.canonical(URL(fileURLWithPath: path))
            return seen.insert(url.path).inserted ? url : nil
        }.prefix(Self.maximumPinned))
    }
    func set(_ url: URL, at index: Int) throws {
        let url = Self.canonical(url)
        guard url.pathExtension == "app", FileManager.default.fileExists(atPath: url.path),
              let bundle = Bundle(url: url), bundle.executableURL != nil,
              !["com.kozono.loupe.host", "com.kozono.loupe.demo"].contains(bundle.bundleIdentifier ?? "") else {
            throw desktopError("请选择可打开的应用。")
        }
        var paths = pinnedURLs.map(\.path)
        guard index >= 0, index < Self.maximumPinned, index <= paths.count else { throw desktopError("请先配置前面的应用位置。") }
        if let existing = paths.firstIndex(of: url.path), existing != index { throw desktopError("这个 App 已固定在第 \(existing + 1) 个位置。") }
        if index == paths.count { paths.append(url.path) } else { paths[index] = url.path }
        defaults.set(paths, forKey: "launcherPinnedApplications")
    }
    func remove(at index: Int) {
        var paths = pinnedURLs.map(\.path)
        guard paths.indices.contains(index) else { return }
        paths.remove(at: index)
        defaults.set(paths, forKey: "launcherPinnedApplications")
    }
    func move(from source: Int, to destination: Int) throws {
        var paths = pinnedURLs.map(\.path)
        guard paths.indices.contains(source), paths.indices.contains(destination) else {
            throw desktopError("固定应用位置已变化，请重试。")
        }
        guard source != destination else { return }
        let path = paths.remove(at: source)
        paths.insert(path, at: destination)
        defaults.set(paths, forKey: "launcherPinnedApplications")
    }
    func sections(catalog: [DesktopApplication], recent: [DesktopApplication]) -> (pinned: [DesktopApplication], recent: [DesktopApplication]) {
        let byPath = Dictionary(catalog.map { (Self.canonical($0.url).path, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = pinnedURLs.compactMap { byPath[$0.path] }
        var seen = Set(pinned.map { Self.canonical($0.url).path })
        let others = recent.filter { seen.insert(Self.canonical($0.url).path).inserted }
        return (pinned, Array(others.prefix(Self.maximumRecent)))
    }
}
