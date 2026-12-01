import AppKit

enum WorkspaceShortcutScope: String, Codable, CaseIterable {
    case application, global
    var title: String { self == .application ? "当前应用" : "系统全局" }
}

struct WorkspaceKeyStroke: Codable, Equatable {
    let keyCode: UInt16
    let modifiers: UInt64
    let keyLabel: String

    static let modifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    var flags: CGEventFlags { CGEventFlags(rawValue: modifiers).intersection(Self.modifierMask) }
    var isValid: Bool {
        keyCode <= 127 && ![54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode)
            && modifiers == flags.rawValue && !keyLabel.isEmpty && keyLabel.count <= 16
    }
    var title: String {
        let symbols: [(CGEventFlags, String)] = [(.maskControl, "⌃"), (.maskAlternate, "⌥"),
            (.maskShift, "⇧"), (.maskCommand, "⌘")]
        return (flags.contains(.maskSecondaryFn) ? "fn " : "")
            + symbols.filter { flags.contains($0.0) }.map(\.1).joined() + keyLabel
    }
}

struct WorkspaceShortcutButton: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var stroke: WorkspaceKeyStroke
    var scope: WorkspaceShortcutScope
    var isEnabled = true
    var movePointerToWorkspace = false

    var shouldMovePointerToWorkspace: Bool { scope == .global && movePointerToWorkspace }
}

extension WorkspaceShortcutButton {
    private enum CodingKeys: String, CodingKey {
        case id, name, stroke, scope, isEnabled, movePointerToWorkspace
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        stroke = try values.decode(WorkspaceKeyStroke.self, forKey: .stroke)
        scope = try values.decode(WorkspaceShortcutScope.self, forKey: .scope)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        movePointerToWorkspace = try values.decodeIfPresent(Bool.self, forKey: .movePointerToWorkspace) ?? false
    }
}

struct WorkspaceShortcutPreferences {
    static let maximum = 4
    static let storageKey = "workspaceShortcutButtons"
    let defaults: UserDefaults

    var buttons: [WorkspaceShortcutButton] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let stored = try? JSONDecoder().decode([WorkspaceShortcutButton].self, from: data) else { return [] }
        var seen = Set<UUID>()
        return Array(stored.filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.name.count <= 16 && !$0.name.contains(where: \.isNewline)
                && $0.stroke.isValid && seen.insert($0.id).inserted
        }.prefix(Self.maximum))
    }
    var enabledButtons: [WorkspaceShortcutButton] { buttons.filter(\.isEnabled) }

    func save(_ button: WorkspaceShortcutButton) throws {
        var button = button
        button.name = button.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !button.name.isEmpty else { throw desktopError("请输入按钮名称。") }
        guard button.name.count <= 16, !button.name.contains(where: \.isNewline) else {
            throw desktopError("按钮名称最多16个字，请写在一行。")
        }
        guard button.stroke.isValid else { throw desktopError("请重新录制快捷键。") }
        var items = buttons
        if let index = items.firstIndex(where: { $0.id == button.id }) { items[index] = button }
        else {
            guard items.count < Self.maximum else { throw desktopError("最多添加4个快捷按钮。") }
            items.append(button)
        }
        try store(items)
    }
    func remove(_ id: UUID) throws { try store(buttons.filter { $0.id != id }) }
    func setEnabled(_ enabled: Bool, id: UUID) throws {
        guard var button = buttons.first(where: { $0.id == id }) else { return }
        button.isEnabled = enabled
        try save(button)
    }
    func move(from source: Int, to destination: Int) throws {
        var items = buttons
        guard items.indices.contains(source), items.indices.contains(destination) else {
            throw desktopError("按钮顺序已变化，请重试。")
        }
        items.insert(items.remove(at: source), at: destination)
        try store(items)
    }
    private func store(_ items: [WorkspaceShortcutButton]) throws {
        defaults.set(try JSONEncoder().encode(items), forKey: Self.storageKey)
    }
}
