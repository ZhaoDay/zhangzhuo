import AppKit

private final class ShortcutConfigurationButton: NSButton {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    var detail = ""
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? WorkspaceTheme.pressed : WorkspaceTheme.button).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        let width = max(0, bounds.width - 16)
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
            .draw(in: NSRect(x: 8, y: bounds.midY + (isFlipped ? -19 : 2), width: width, height: 19))
        NSAttributedString(string: detail, attributes: [.font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
            .draw(in: NSRect(x: 8, y: bounds.midY + (isFlipped ? 2 : -19), width: width, height: 19))
    }
}

@MainActor
final class WorkspaceShortcutSettings: NSStackView {
    let preferences: WorkspaceShortcutPreferences
    var onChange: (() -> Void)?
    private let toggle = NSButton()
    private let list = PinnedApplicationList()
    private let add = NSButton()
    private let help = NSTextField(wrappingLabelWithString: "")
    private var editor: WorkspaceShortcutEditor?

    init(defaults: UserDefaults = .standard) {
        preferences = WorkspaceShortcutPreferences(defaults: defaults)
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 10; detachesHiddenViews = true
        toggle.bezelStyle = .rounded
        toggle.font = .systemFont(ofSize: 14)
        toggle.target = self; toggle.action = #selector(toggleExpanded)
        toggle.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-settings")
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 10
        list.isHidden = true; list.detachesHiddenViews = true
        list.onMove = { [weak self] source, destination in
            self?.change { try self?.preferences.move(from: source, to: destination) }
        }
        addArrangedSubview(toggle); addArrangedSubview(list)
        toggle.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        list.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        reload()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showAsPage() { toggle.isHidden = true; list.isHidden = false; reload() }

    @objc private func toggleExpanded() { list.isHidden.toggle(); reload() }
    func cancelEditing() { editor?.cancel(nil) }

    func reload() {
        list.clearDropIndicator()
        for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
        let items = preferences.buttons
        list.itemCount = items.count
        toggle.title = "快捷按钮（\(items.count)/\(WorkspaceShortcutPreferences.maximum)） " + (list.isHidden ? "▸" : "▾")
        for (index, item) in items.enumerated() {
            let handle = PinnedApplicationDragHandle()
            handle.list = list; handle.index = index; handle.applicationName = item.name
            handle.canDrag = items.count > 1
            handle.toolTip = "拖动调整顺序"
            handle.setAccessibilityLabel("拖动快捷按钮「\(item.name)」排序")
            handle.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-drag-\(item.id)")
            let enabled = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleEnabled(_:)))
            enabled.state = item.isEnabled ? .on : .off; enabled.tag = index
            enabled.toolTip = "启用「\(item.name)」"
            enabled.setAccessibilityLabel("启用快捷按钮「\(item.name)」")
            enabled.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-enabled-\(item.id)")
            let edit = ShortcutConfigurationButton(title: item.name, target: self, action: #selector(editButton(_:)))
            edit.isBordered = false; edit.tag = index
            edit.detail = (item.scope == .global ? "全局 · " : "应用 · ") + item.stroke.title
            let pointerDetail = item.shouldMovePointerToWorkspace ? "；触发前将鼠标移入工作区" : ""
            edit.toolTip = "\(item.name) · \(item.stroke.title) · \(item.scope.title)\(pointerDetail)；点击修改"
            edit.setAccessibilityLabel("编辑快捷按钮「\(item.name)」，\(item.stroke.title)，\(item.scope.title)\(pointerDetail)")
            edit.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-edit-\(item.id)")
            let remove = NSButton(title: "×", target: self, action: #selector(removeButton(_:)))
            remove.bezelStyle = .rounded; remove.tag = index
            remove.toolTip = "删除「\(item.name)」"
            remove.setAccessibilityLabel("删除快捷按钮「\(item.name)」")
            let line = NSStackView(views: [handle, enabled, edit, remove])
            line.orientation = .horizontal; line.alignment = .centerY; line.spacing = 6
            list.addArrangedSubview(line)
            NSLayoutConstraint.activate([
                line.widthAnchor.constraint(equalTo: list.widthAnchor), line.heightAnchor.constraint(equalToConstant: 54),
                handle.widthAnchor.constraint(equalToConstant: 24), handle.heightAnchor.constraint(equalToConstant: 40),
                enabled.widthAnchor.constraint(equalToConstant: 22), remove.widthAnchor.constraint(equalToConstant: 28),
                edit.heightAnchor.constraint(equalToConstant: 50), edit.widthAnchor.constraint(equalTo: line.widthAnchor, constant: -92)
            ])
        }
        add.title = "添加快捷按钮"
        add.bezelStyle = .rounded; add.font = .systemFont(ofSize: 14)
        add.target = self; add.action = #selector(addButton)
        add.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-add")
        add.isEnabled = items.count < WorkspaceShortcutPreferences.maximum
        list.addArrangedSubview(add)
        add.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        help.stringValue = items.isEmpty ? "自定义名称和快捷键，在手机菜单中使用。" : "勾选启用，点击修改，拖动手柄排序。"
        help.font = .systemFont(ofSize: 14); help.textColor = .secondaryLabelColor
        list.addArrangedSubview(help)
        help.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    private func change(_ action: () throws -> Void) {
        do { try action(); reload(); onChange?() }
        catch { help.stringValue = error.localizedDescription }
    }
    @objc private func toggleEnabled(_ sender: NSButton) {
        let items = preferences.buttons
        guard items.indices.contains(sender.tag) else { return }
        change { try preferences.setEnabled(sender.state == .on, id: items[sender.tag].id) }
    }
    @objc private func removeButton(_ sender: NSButton) {
        let items = preferences.buttons
        guard items.indices.contains(sender.tag) else { return }
        change { try preferences.remove(items[sender.tag].id) }
    }
    @objc private func editButton(_ sender: NSButton) {
        let items = preferences.buttons
        guard items.indices.contains(sender.tag) else { return }
        presentEditor(items[sender.tag])
    }
    @objc private func addButton() { presentEditor(nil) }

    private func presentEditor(_ item: WorkspaceShortcutButton?) {
        guard editor == nil, let window else { return }
        let editor = WorkspaceShortcutEditor(item: item) { [weak self] button in
            guard let self else { return }
            try self.preferences.save(button)
            self.reload(); self.onChange?()
        }
        self.editor = editor
        window.beginSheet(editor.window) { [weak self] _ in self?.editor = nil }
        editor.window.makeFirstResponder(editor.name)
    }

    #if WORKSPACE_TESTING
    func expandForTesting() { list.isHidden = false; reload() }
    var testEditor: WorkspaceShortcutEditor? { editor }
    #endif
}

@MainActor
final class WorkspaceShortcutEditor: NSObject {
    let window: NSWindow
    let name = NSTextField()
    let recorder = ShortcutRecorderButton()
    let scope = NSPopUpButton()
    let movePointer = NSButton(checkboxWithTitle: "触发前将鼠标移入工作区", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let existing: WorkspaceShortcutButton?
    private let onSave: (WorkspaceShortcutButton) throws -> Void

    init(item: WorkspaceShortcutButton?, onSave: @escaping (WorkspaceShortcutButton) throws -> Void) {
        existing = item; self.onSave = onSave
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = item == nil ? "添加快捷按钮" : "编辑快捷按钮"
        window.isReleasedWhenClosed = false
        name.stringValue = item?.name ?? ""
        name.placeholderString = "按钮名称（最多16个字）"
        name.font = .systemFont(ofSize: 15)
        name.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-name")
        recorder.stroke = item?.stroke
        recorder.onError = { [weak self] text in self?.message.stringValue = text }
        scope.addItems(withTitles: WorkspaceShortcutScope.allCases.map(\.title))
        scope.selectItem(at: item?.scope == .global ? 1 : 0)
        scope.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-scope")
        scope.target = self; scope.action = #selector(scopeChanged(_:))
        movePointer.state = item?.movePointerToWorkspace == true ? .on : .off
        movePointer.font = .systemFont(ofSize: 14)
        movePointer.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-move-pointer")
        movePointer.toolTip = "用于截图等依赖鼠标位置的全局快捷键。触发后鼠标留在工作区，可用“回到主屏”移回。"
        scopeChanged(nil)
        let info = NSTextField(wrappingLabelWithString: "当前应用发送到工作区窗口；系统全局触发全局快捷键。\n启用鼠标选项后，指针会留在工作区。")
        info.font = .systemFont(ofSize: 14); info.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 14); message.textColor = .systemOrange
        message.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-error")
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel(_:)))
        cancel.bezelStyle = .rounded; cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "保存", target: self, action: #selector(save(_:)))
        save.bezelStyle = .rounded; save.keyEquivalent = "\r"
        save.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-save")
        let actions = NSStackView(views: [NSView(), cancel, save])
        actions.orientation = .horizontal; actions.spacing = 10
        let fields = NSStackView()
        fields.orientation = .vertical; fields.alignment = .leading; fields.spacing = 12
        fields.translatesAutoresizingMaskIntoConstraints = false
        for (title, view) in [("名称", name as NSView), ("快捷键", recorder as NSView), ("作用范围", scope as NSView)] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 15, weight: .medium)
            let line = NSStackView(views: [label, view])
            line.orientation = .horizontal; line.alignment = .centerY; line.spacing = 12
            fields.addArrangedSubview(line)
            label.widthAnchor.constraint(equalToConstant: 74).isActive = true
            line.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
            view.widthAnchor.constraint(equalTo: line.widthAnchor, constant: -86).isActive = true
            view.heightAnchor.constraint(equalToConstant: 36).isActive = true
        }
        for view in [movePointer, info, message, actions] {
            fields.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        }
        movePointer.heightAnchor.constraint(equalToConstant: 30).isActive = true
        info.heightAnchor.constraint(equalToConstant: 56).isActive = true
        message.heightAnchor.constraint(equalToConstant: 40).isActive = true
        window.contentView!.addSubview(fields)
        NSLayoutConstraint.activate([
            fields.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24),
            fields.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24),
            fields.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20)
        ])
    }

    @objc func cancel(_ sender: Any?) { finish(.cancel) }
    @objc func scopeChanged(_ sender: Any?) { movePointer.isEnabled = scope.indexOfSelectedItem == 1 }
    @objc func save(_ sender: Any?) {
        recorder.endRecording()
        guard let stroke = recorder.stroke else { message.stringValue = "请先录制快捷键。"; return }
        var button = WorkspaceShortcutButton(name: name.stringValue, stroke: stroke,
            scope: scope.indexOfSelectedItem == 1 ? .global : .application)
        button.movePointerToWorkspace = button.scope == .global && movePointer.state == .on
        if let existing { button.id = existing.id; button.isEnabled = existing.isEnabled }
        do { try onSave(button); finish(.OK) }
        catch { message.stringValue = error.localizedDescription }
    }
    private func finish(_ response: NSApplication.ModalResponse) {
        recorder.endRecording()
        window.sheetParent?.endSheet(window, returnCode: response)
        window.orderOut(nil)
    }
}
