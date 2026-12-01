import AppKit
import ScreenCaptureKit

enum WorkspaceMenuSize: String, CaseIterable, Codable {
    case standard, large
    static let preferenceKey = "workspaceMenuSize"
    var title: String { self == .standard ? "标准" : "大号" }
    var scale: CGFloat { self == .standard ? 1 : 1.25 }
}

enum WorkspaceBarPosition: String, CaseIterable, Codable {
    case left, center, right
    static let preferenceKey = "workspaceBarPosition"
    static let edgeInset: CGFloat = 16
    var title: String { switch self { case .left: "左"; case .center: "中"; case .right: "右" } }

    func originX(in frame: NSRect, width: CGFloat) -> CGFloat {
        let inset = min(Self.edgeInset, max(0, (frame.width - width) / 2))
        switch self {
        case .left: return frame.minX + inset
        case .center: return frame.midX - width / 2
        case .right: return frame.maxX - inset - width
        }
    }
}

/// A normal WindowServer window on the workspace, shared by both capture paths.
/// Clicking its controls leaves keyboard focus in the user's working app.
private final class LauncherPanel: NSPanel {
    var allowsKeyboardInput = false
    var onSearchEscape: (() -> Void)?
    override var canBecomeKey: Bool { allowsKeyboardInput }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if allowsKeyboardInput, event.type == .keyDown, event.keyCode == 53 {
            onSearchEscape?(); return
        }
        super.sendEvent(event)
    }
}

private final class LauncherButton: NSButton {
    var applicationURL: URL?
    var shortcutID: UUID?
    var iconSize: CGFloat = 18
    var templateIcon = false
    var interfaceScale: CGFloat = 1
    var selected = false
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Custom drawing fills the entire frame. Native button alignment insets
    // vary with the symbol and otherwise add pixels outside the touch layout.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    func setSymbol(_ symbol: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        image?.size = NSSize(width: iconSize, height: iconSize)
        templateIcon = true
    }

    private func contentIcon() -> NSImage? {
        guard let image else { return nil }
        guard templateIcon else { return image }
        let icon = NSImage(size: NSSize(width: iconSize, height: iconSize), flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                respectFlipped: true, hints: nil)
            (self.selected ? NSColor.controlAccentColor : NSColor.labelColor).setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        return icon
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        (isHighlighted || selected ? WorkspaceTheme.pressed : WorkspaceTheme.button).setFill()
        background.fill()
        WorkspaceTheme.border.setStroke()
        background.lineWidth = 1
        background.stroke()
        let content = bounds.insetBy(dx: 12 * interfaceScale, dy: 8 * interfaceScale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: (selected ? NSColor.controlAccentColor : NSColor.labelColor).withAlphaComponent(isEnabled ? 1 : 0.45),
            .paragraphStyle: paragraph
        ])
        let icon = contentIcon()
        let imageWidth = icon == nil ? 0 : iconSize
        let gap: CGFloat = icon == nil ? 0 : 8 * interfaceScale
        let textSize = text.size()
        let textWidth = min(ceil(textSize.width), max(0, content.width - imageWidth - gap))
        let groupWidth = imageWidth + gap + textWidth
        let left = bounds.midX - groupWidth / 2
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: content).addClip()
        if let icon {
            icon.draw(in: NSRect(x: left, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize),
                from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.45,
                respectFlipped: true, hints: nil)
        }
        text.draw(in: NSRect(x: left + imageWidth + gap, y: bounds.midY - ceil(textSize.height) / 2,
            width: textWidth, height: ceil(textSize.height)))
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class LauncherSearchBox: WorkspaceSurfaceView {
    weak var field: NSSearchField?

    override func mouseDown(with event: NSEvent) {
        if let field { window?.makeFirstResponder(field) }
    }
}

@MainActor
final class WorkspaceQuitAction: NSObject {
    let applicationName: String
    let perform: () -> Void

    init(applicationName: String, perform: @escaping () -> Void) {
        self.applicationName = applicationName
        self.perform = perform
    }
}

@MainActor
final class WorkspaceLauncher: NSObject, NSSearchFieldDelegate {
    static let applicationBottomInset: CGFloat = 96
    var onOpenApplication: ((URL) -> Void)?
    var onFitWindow: (() -> Void)?
    var onMinimizeWindow: (() -> Void)?
    var onSwitchPreviousApplication: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    var onSendWindowToMainDisplay: (() -> Void)?
    var onZoomApplication: ((UInt8) -> Void)?
    var onMoveCurrentApplication: (() -> Void)?
    var onPrepareQuitApplication: (() -> WorkspaceQuitAction?)?
    var onShortcutButton: ((UUID) -> Void)?
    private(set) var isExpanded = false
    private var displayID: CGDirectDisplayID = 0
    private var barPanel: LauncherPanel?
    private var panel: LauncherPanel?
    private var feedbackPanel: LauncherPanel?
    private var feedbackTask: Task<Void, Never>?
    private var barButtons: [LauncherButton] = []
    private var barButtonWidthConstraint: NSLayoutConstraint?
    private var isSearching = false
    private var showsOperations = false
    private let searchField = NSSearchField()
    private var searchGrid: NSStackView?
    private var searchSummary: NSTextField?
    private var searchResults: [DesktopApplication] = []
    private var previousSearchApp: NSRunningApplication?
    private var installedCatalog: [DesktopApplication] = []
    private var catalogTask: Task<Void, Never>?
    private var buttons: [LauncherButton] = []
    private var status = "缩放需应用支持"
    private var statusLabel: NSTextField?
    private var pendingQuitAction: WorkspaceQuitAction?
    private let defaults: UserDefaults
    private var preferences: WorkspaceAppPreferences { WorkspaceAppPreferences(defaults: defaults) }
    private var shortcuts: WorkspaceShortcutPreferences { WorkspaceShortcutPreferences(defaults: defaults) }
    #if WORKSPACE_TESTING
    var testMenuHeightLimit: CGFloat?
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    var barPosition: WorkspaceBarPosition {
        WorkspaceBarPosition(rawValue: defaults.string(forKey: WorkspaceBarPosition.preferenceKey) ?? "") ?? .center
    }

    var menuSize: WorkspaceMenuSize {
        WorkspaceMenuSize(rawValue: defaults.string(forKey: WorkspaceMenuSize.preferenceKey) ?? "") ?? .standard
    }
    private func scaled(_ value: CGFloat) -> CGFloat { value * menuSize.scale }
    var requiredApplicationBottomInset: CGFloat { Self.applicationBottomInset + scaled(80) - 80 }

    func setMenuSize(_ size: WorkspaceMenuSize) {
        let previousSize = menuSize
        defaults.set(size.rawValue, forKey: WorkspaceMenuSize.preferenceKey)
        guard previousSize != size else { return }
        guard barPanel?.isVisible == true else {
            barPanel?.contentView = nil; barButtons.removeAll()
            return
        }
        let searchText = searchField.stringValue
        let hadSearchFocus = isSearching && panel?.isKeyWindow == true
        let hadFeedback = feedbackPanel?.isVisible == true
        barPanel?.contentView = nil; barButtons.removeAll()
        rebuild(); orderPanels()
        barPanel?.displayIfNeeded(); panel?.displayIfNeeded()
        if hadSearchFocus {
            searchField.stringValue = searchText
            panel?.makeKeyAndOrderFront(nil); panel?.makeFirstResponder(searchField)
        }
        if hadFeedback { showFeedback(status) }
    }

    func setBarPosition(_ position: WorkspaceBarPosition) {
        defaults.set(position.rawValue, forKey: WorkspaceBarPosition.preferenceKey)
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else { return }
        // Move existing panels without rebuilding the menu or its search editor.
        rebuildBar(on: screen)
        if let panel { panel.setFrame(overlayFrame(on: screen, height: panel.frame.height), display: true) }
        if let hint = feedbackPanel, let barPanel {
            hint.setFrame(NSRect(x: barPanel.frame.minX, y: barPanel.frame.maxY + 8,
                width: barPanel.frame.width, height: hint.frame.height), display: true)
        }
    }

    private func loadCatalog() {
        guard catalogTask == nil else { return }
        catalogTask = Task { @MainActor in
            let installed = await Task.detached(priority: .utility) { DesktopApplication.installed() }.value
            guard !Task.isCancelled else { return }
            installedCatalog = installed
            catalogTask = nil
            refreshApplications()
        }
    }

    func refreshApplications() {
        if isSearching { updateSearchResults() }
        else if isExpanded, pendingQuitAction == nil { rebuild() }
    }

    func show(on id: CGDirectDisplayID) {
        guard id != 0, CGDisplayIsActive(id) == 1 else { hide(); return }
        pendingQuitAction = nil
        if installedCatalog.isEmpty { loadCatalog() }
        displayID = id
        func makePanel(_ title: String) -> LauncherPanel {
            let window = LauncherPanel(contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = title
            window.level = .floating
            window.isFloatingPanel = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.sharingType = .readOnly
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            return window
        }
        if barPanel == nil { barPanel = makePanel(AppBranding.name + " 应用栏") }
        if panel == nil { panel = makePanel(AppBranding.name + " 应用菜单") }
        rebuild()
        orderPanels()
    }

    func hide() {
        dismissFeedback()
        leaveSearch()
        pendingQuitAction = nil
        isExpanded = false
        panel?.orderOut(nil)
        barPanel?.orderOut(nil)
    }

    func stop() {
        hide()
        catalogTask?.cancel(); catalogTask = nil
        panel?.close(); panel = nil
        barPanel?.close(); barPanel = nil
        feedbackPanel?.close(); feedbackPanel = nil
        barButtons.removeAll(); buttons.removeAll()
        barButtonWidthConstraint = nil
        statusLabel = nil
        displayID = 0
    }

    private func orderPanels() {
        barPanel?.orderFrontRegardless()
        if isExpanded { panel?.orderFrontRegardless() }
        else { panel?.orderOut(nil) }
    }

    func expand() {
        guard displayID != 0 else { return }
        dismissFeedback()
        leaveSearch()
        pendingQuitAction = nil
        isExpanded = true
        showsOperations = false
        rebuild()
        orderPanels()
    }

    func collapse() {
        leaveSearch()
        pendingQuitAction = nil
        isExpanded = false
        rebuild()
        orderPanels()
    }

    func setStatus(_ value: String) {
        status = value
        statusLabel?.stringValue = value
    }

    /// A failed window action keeps the applications menu in its current state.
    /// The transient hint remains readable when only the compact bar is visible.
    func showFeedback(_ value: String) {
        setStatus(value)
        dismissFeedback()
        guard let barPanel, barPanel.isVisible else { return }
        if isExpanded, let statusLabel { statusLabel.stringValue = value; return }
        if feedbackPanel == nil {
            let hint = LauncherPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            hint.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            hint.isReleasedWhenClosed = false
            hint.hidesOnDeactivate = false
            hint.isOpaque = false
            hint.backgroundColor = .clear
            hint.ignoresMouseEvents = true
            hint.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            hint.title = AppBranding.name + " 操作提示"
            feedbackPanel = hint
        }
        guard let hint = feedbackPanel else { return }
        let root = WorkspaceSurfaceView()
        root.radius = 14
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .systemFont(ofSize: scaled(18), weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(label)
        hint.contentView = root
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: scaled(14)),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: scaled(-14)),
            label.centerYAnchor.constraint(equalTo: root.centerYAnchor)
        ])
        hint.setFrame(NSRect(x: barPanel.frame.minX, y: barPanel.frame.maxY + 8,
            width: barPanel.frame.width, height: scaled(72)), display: true)
        root.layoutSubtreeIfNeeded()
        hint.orderFrontRegardless()
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissFeedback()
        }
    }

    private func dismissFeedback() {
        feedbackTask?.cancel(); feedbackTask = nil
        feedbackPanel?.orderOut(nil)
    }

    func remember(_ url: URL) {
        var paths = defaults.stringArray(forKey: "launcherRecentApplications") ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        defaults.set(Array(paths.prefix(6)), forKey: "launcherRecentApplications")
    }

    private func applications() -> [DesktopApplication] {
        var entries = Dictionary(installedCatalog.map { ($0.url.path, $0) },
            uniquingKeysWith: { first, _ in first })
        for url in preferences.pinnedURLs where FileManager.default.fileExists(atPath: url.path) {
            entries[url.path] = DesktopApplication(url: url, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let url = app.bundleURL, app.bundleIdentifier != "com.kozono.loupe.host",
                  app.bundleIdentifier != "com.kozono.loupe.demo" else { continue }
            entries[url.path] = DesktopApplication(url: url, name: app.localizedName ?? "App")
        }
        return entries.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func workspaceApplications() -> [DesktopApplication] {
        let bounds = CGDisplayBounds(displayID)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] ?? []
        let pids = Set(windows.compactMap { info -> pid_t? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let frameData = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: frameData as CFDictionary),
                  frame.width > 80, frame.height > 80,
                  isWorkspaceWindowFrame(frame, in: bounds),
                  let pid = info[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            return pid
        })
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard pids.contains(app.processIdentifier), app.activationPolicy == .regular,
                  app.bundleIdentifier != "com.kozono.loupe.host",
                  let url = app.bundleURL else { return nil }
            return DesktopApplication(url: url, name: app.localizedName ?? "App")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func commonApplications(_ all: [DesktopApplication]) -> [DesktopApplication] {
        var paths = defaults.stringArray(forKey: "launcherRecentApplications") ?? []
        if let dock = UserDefaults(suiteName: "com.apple.dock"),
           let items = dock.array(forKey: "persistent-apps") as? [[String: Any]] {
            paths += items.compactMap { item in
                guard let tile = item["tile-data"] as? [String: Any],
                      let file = tile["file-data"] as? [String: Any],
                      let string = file["_CFURLString"] as? String,
                      let url = URL(string: string) else { return nil }
                return url.path
            }
        }
        let byPath = Dictionary(all.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [DesktopApplication] = []
        for path in paths {
            guard seen.insert(path).inserted, let app = byPath[path] else { continue }
            result.append(app)
            if result.count == 6 { break }
        }
        if result.isEmpty {
            result = Array(all.filter { ["Safari", "TextEdit", "文本编辑", "Finder", "访达"].contains($0.name) }.prefix(6))
        }
        return result
    }

    private func button(_ title: String, symbol: String? = nil, action: Selector) -> LauncherButton {
        let button = LauncherButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.isBordered = false
        button.interfaceScale = menuSize.scale
        button.iconSize = scaled(18)
        button.font = .systemFont(ofSize: scaled(16), weight: .medium)
        button.attributedTitle = NSAttributedString(string: title,
            attributes: [.font: button.font!, .foregroundColor: NSColor.labelColor])
        button.contentTintColor = .labelColor
        button.imagePosition = .imageLeading
        if let symbol {
            button.setSymbol(symbol)
        }
        button.setAccessibilityLabel(title)
        buttons.append(button)
        return button
    }

    private func appButton(_ app: DesktopApplication) -> LauncherButton {
        let result = button(app.name, action: #selector(openApplication(_:)))
        result.applicationURL = app.url
        result.toolTip = app.name
        result.iconSize = scaled(26)
        result.image = NSWorkspace.shared.icon(forFile: app.url.path)
        result.image?.size = NSSize(width: scaled(26), height: scaled(26))
        result.cell?.lineBreakMode = .byTruncatingTail
        return result
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = scaled(8)
        row.distribution = .fillEqually
        for view in views { view.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true }
        return row
    }

    private func label(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: scaled(16), weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func rebuildBar(on screen: NSScreen) {
        guard let barPanel else { return }
        let width = min(scaled(440), screen.frame.width - 32)
        if barPanel.contentView == nil || barButtons.isEmpty {
            buttons.removeAll()
            let root = WorkspaceSurfaceView()
            root.radius = 18
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            let apps = button("应用", symbol: "square.grid.2x2", action: #selector(togglePressed))
            let divider = NSBox()
            divider.boxType = .separator
            let switchDivider = NSBox()
            switchDivider.boxType = .separator
            let previous = button("切换", symbol: "arrow.left.arrow.right", action: #selector(switchPreviousPressed))
            previous.toolTip = "切回上一个工作区应用"
            let minimize = button("最小化", symbol: "minus", action: #selector(minimizePressed))
            let compact = NSStackView(views: [apps, divider, previous, switchDivider, minimize])
            for view in compact.arrangedSubviews { view.translatesAutoresizingMaskIntoConstraints = false }
            compact.orientation = .horizontal
            compact.alignment = .centerY
            compact.spacing = scaled(12)
            apps.widthAnchor.constraint(equalTo: minimize.widthAnchor).isActive = true
            previous.widthAnchor.constraint(equalTo: minimize.widthAnchor).isActive = true
            // Fix the touch width explicitly: AppKit can resize a borderless
            // panel to its buttons' intrinsic widths during activation.
            barButtonWidthConstraint = apps.widthAnchor.constraint(equalToConstant: (width - scaled(74)) / 3)
            barButtonWidthConstraint?.isActive = true
            apps.heightAnchor.constraint(equalTo: compact.heightAnchor).isActive = true
            divider.widthAnchor.constraint(equalToConstant: scaled(1)).isActive = true
            divider.heightAnchor.constraint(equalToConstant: scaled(36)).isActive = true
            switchDivider.widthAnchor.constraint(equalToConstant: scaled(1)).isActive = true
            switchDivider.heightAnchor.constraint(equalToConstant: scaled(36)).isActive = true
            minimize.heightAnchor.constraint(equalTo: compact.heightAnchor).isActive = true
            previous.heightAnchor.constraint(equalTo: compact.heightAnchor).isActive = true
            stack.addArrangedSubview(compact)
            compact.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            compact.heightAnchor.constraint(equalToConstant: scaled(56)).isActive = true
            barPanel.contentView = root
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: scaled(12)),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: scaled(-12)),
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: scaled(12)),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: scaled(-12))
            ])
            barButtons = buttons
        }
        if let toggle = barButtons.first {
            toggle.title = isExpanded ? "收起" : "应用"
            toggle.setAccessibilityLabel(toggle.title)
            toggle.setSymbol(isExpanded ? "chevron.down" : "square.grid.2x2")
            toggle.needsDisplay = true
        }
        barButtonWidthConstraint?.constant = (width - scaled(74)) / 3
        barPanel.setFrame(NSRect(x: barPosition.originX(in: screen.frame, width: width), y: screen.frame.minY + 24,
            width: width, height: scaled(80)), display: true)
        barPanel.contentView?.layoutSubtreeIfNeeded()
    }

    private func overlayFrame(on screen: NSScreen, height: CGFloat) -> NSRect {
        let width = min(scaled(640), screen.frame.width - 32)
        return NSRect(x: barPosition.originX(in: screen.frame, width: width),
            y: (barPanel?.frame.maxY ?? screen.frame.minY + 24 + scaled(80)) + 8,
            width: width, height: height)
    }

    private func rebuild() {
        guard let panel, let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else { return }
        rebuildBar(on: screen)
        buttons = barButtons
        if !isExpanded {
            statusLabel = nil
            panel.orderOut(nil)
            return
        }
        if isSearching { rebuildSearch(on: screen); return }
        statusLabel = nil
        let root = WorkspaceSurfaceView()
        root.radius = 18
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = scaled(10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        var height: CGFloat = scaled(24)
        func add(_ view: NSView, _ itemHeight: CGFloat) {
            if !stack.arrangedSubviews.isEmpty { height += scaled(10) }
            height += scaled(itemHeight)
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            view.heightAnchor.constraint(equalToConstant: scaled(itemHeight)).isActive = true
        }
        let heading = NSTextField(labelWithString: pendingQuitAction == nil ? AppBranding.name + " · 工作区" : "退出应用")
        heading.font = .systemFont(ofSize: scaled(18), weight: .semibold)
        add(heading, 24)
        func group(_ title: String, apps: [DesktopApplication], columns: Int = 2) {
            guard !apps.isEmpty else { return }
            add(label(title), 24)
            let shown = Array(apps.prefix(6))
            for offset in stride(from: 0, to: shown.count, by: columns) {
                var cells: [NSView] = shown[offset..<min(offset + columns, shown.count)].map(appButton)
                while cells.count < columns { cells.append(NSView()) }
                add(row(cells), 56)
            }
        }
        if let action = pendingQuitAction {
            let question = NSTextField(wrappingLabelWithString: "退出「\(action.applicationName)」？")
            question.font = .systemFont(ofSize: scaled(18), weight: .semibold)
            add(question, 48)
            let help = NSTextField(wrappingLabelWithString: "未保存的内容按应用提示处理。")
            help.font = .systemFont(ofSize: scaled(16))
            help.textColor = .secondaryLabelColor
            add(help, 24)
            add(row([button("取消", action: #selector(cancelQuitPressed)),
                button("确认退出", action: #selector(confirmQuitPressed))]), 56)
        } else {
            let appsTab = button("应用", symbol: "square.grid.2x2", action: #selector(applicationsTabPressed))
            let operationsTab = button("窗口与快捷", symbol: "command", action: #selector(operationsTabPressed))
            appsTab.selected = !showsOperations
            operationsTab.selected = showsOperations
            appsTab.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-menu-applications")
            operationsTab.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-menu-operations")
            appsTab.setAccessibilityValue(!showsOperations ? "已选择" : "")
            operationsTab.setAccessibilityValue(showsOperations ? "已选择" : "")
            add(row([appsTab, operationsTab]), 48)
            if !showsOperations {
            let catalog = applications()
            let sections = preferences.sections(catalog: catalog,
                recent: workspaceApplications() + commonApplications(catalog))
            group("固定应用", apps: sections.pinned)
            group("最近应用", apps: sections.recent, columns: menuSize == .large ? 2 : 3)
            add(row([button("更多应用", symbol: "magnifyingglass", action: #selector(moreApplications(_:)))]), 56)
            } else {
            let custom = shortcuts.enabledButtons
            if !custom.isEmpty {
                add(label("快捷按钮"), 24)
                for offset in stride(from: 0, to: custom.count, by: 2) {
                    var cells: [NSView] = custom[offset..<min(offset + 2, custom.count)].map { item in
                        let result = button(item.name, symbol: "command", action: #selector(shortcutPressed(_:)))
                        result.shortcutID = item.id
                        result.toolTip = "\(item.name) · \(item.stroke.title) · \(item.scope.title)"
                        result.setAccessibilityLabel(item.name)
                        result.setAccessibilityHelp("\(item.stroke.title)，\(item.scope.title)")
                        return result
                    }
                    while cells.count < 2 { cells.append(NSView()) }
                    add(row(cells), 56)
                }
            }
            let functions = WorkspaceSurfaceView()
            functions.radius = 12
            let functionTitle = label("窗口操作")
            functionTitle.font = .systemFont(ofSize: scaled(16), weight: .semibold)
            let transferActions = row([button("移入当前 App", symbol: "arrow.down.forward.square", action: #selector(moveCurrentPressed)),
                button("送回主屏", symbol: "display", action: #selector(sendWindowHomePressed))])
            let windowActions = row([button("适配窗口", symbol: "arrow.up.left.and.arrow.down.right", action: #selector(fitPressed)),
                button("关闭窗口", action: #selector(closePressed)),
                button("退出应用…", action: #selector(quitPressed))])
            let zoom = row([button("⌘－", action: #selector(zoomOutPressed)),
                button("⌘0 还原", action: #selector(zoomResetPressed)),
                button("⌘＋", action: #selector(zoomInPressed))])
            let functionStack = NSStackView(views: [functionTitle, transferActions, windowActions, zoom])
            functionStack.orientation = .vertical
            functionStack.alignment = .leading
            functionStack.spacing = scaled(8)
            functionStack.translatesAutoresizingMaskIntoConstraints = false
            functions.addSubview(functionStack)
            NSLayoutConstraint.activate([
                functionStack.leadingAnchor.constraint(equalTo: functions.leadingAnchor, constant: scaled(12)),
                functionStack.trailingAnchor.constraint(equalTo: functions.trailingAnchor, constant: scaled(-12)),
                functionStack.topAnchor.constraint(equalTo: functions.topAnchor, constant: scaled(12)),
                functionStack.bottomAnchor.constraint(equalTo: functions.bottomAnchor, constant: scaled(-12)),
                functionTitle.widthAnchor.constraint(equalTo: functionStack.widthAnchor),
                functionTitle.heightAnchor.constraint(equalToConstant: scaled(24)),
                transferActions.widthAnchor.constraint(equalTo: functionStack.widthAnchor),
                transferActions.heightAnchor.constraint(equalToConstant: scaled(56)),
                windowActions.widthAnchor.constraint(equalTo: functionStack.widthAnchor),
                windowActions.heightAnchor.constraint(equalToConstant: scaled(56)),
                zoom.widthAnchor.constraint(equalTo: functionStack.widthAnchor),
                zoom.heightAnchor.constraint(equalToConstant: scaled(56))
            ])
            add(functions, 240)
            let tip = NSTextField(wrappingLabelWithString: status)
            tip.font = .systemFont(ofSize: scaled(16))
            tip.textColor = .secondaryLabelColor
            statusLabel = tip
            add(tip, 44)
            }
        }
        panel.contentView = root
        var availableHeight = max(180, screen.frame.maxY - 24 - overlayFrame(on: screen, height: 0).minY)
        #if WORKSPACE_TESTING
        if let testMenuHeightLimit { availableHeight = min(availableHeight, testMenuHeightLimit) }
        #endif
        var container: NSView = root
        if height > availableHeight {
            // Keep full-size touch controls reachable on short or landscape displays.
            stack.removeFromSuperview()
            let scroll = NSScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
            let document = DesktopSidebarView()
            document.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = document
            document.addSubview(stack); root.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: root.topAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                document.heightAnchor.constraint(equalToConstant: height)
            ])
            container = document
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: scaled(12)),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: scaled(-12)),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: scaled(12)),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: scaled(-12))
        ])
        panel.setFrame(overlayFrame(on: screen, height: min(height, availableHeight)), display: true)
        root.layoutSubtreeIfNeeded()
        root.needsDisplay = true; root.displayIfNeeded()
    }

    @objc private func togglePressed() {
        if isExpanded { collapse() } else { expand() }
    }
    @objc private func applicationsTabPressed() { showsOperations = false; rebuild(); orderPanels() }
    @objc private func operationsTabPressed() { showsOperations = true; rebuild(); orderPanels() }
    @objc private func fitPressed() { onFitWindow?() }
    @objc private func minimizePressed() { onMinimizeWindow?() }
    @objc private func switchPreviousPressed() { onSwitchPreviousApplication?() }
    @objc private func closePressed() { onCloseWindow?() }
    @objc private func sendWindowHomePressed() { onSendWindowToMainDisplay?() }
    @objc private func zoomOutPressed() { onZoomApplication?(17) }
    @objc private func zoomInPressed() { onZoomApplication?(16) }
    @objc private func zoomResetPressed() { onZoomApplication?(18) }
    @objc private func moveCurrentPressed() { onMoveCurrentApplication?() }
    @objc private func shortcutPressed(_ sender: LauncherButton) {
        guard let id = sender.shortcutID, shortcuts.enabledButtons.contains(where: { $0.id == id }) else { return }
        onShortcutButton?(id)
    }
    @objc private func openApplication(_ sender: LauncherButton) {
        guard let url = sender.applicationURL else { return }
        collapse()
        onOpenApplication?(url)
    }

    @objc private func moreApplications(_ sender: LauncherButton) {
        previousSearchApp = NSWorkspace.shared.frontmostApplication
        isSearching = true
        searchField.stringValue = ""
        rebuild()
        guard let panel else { return }
        panel.onSearchEscape = { [weak self] in self?.expand() }
        panel.allowsKeyboardInput = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        if installedCatalog.isEmpty { loadCatalog() }
    }

    private func leaveSearch() {
        guard isSearching else { return }
        isSearching = false
        panel?.orderOut(nil)
        panel?.allowsKeyboardInput = false
        if let app = previousSearchApp, app.processIdentifier != getpid(), !app.isTerminated { app.activate(options: []) }
        previousSearchApp = nil
        searchGrid = nil; searchSummary = nil
    }

    @objc private func returnFromSearch() { expand() }
    @objc private func openFirstSearchResult() {
        guard let app = searchResults.first else { return }
        collapse()
        onOpenApplication?(app.url)
    }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === searchField { updateSearchResults() }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        if commandSelector == NSSelectorFromString("cancelOperation:") { expand(); return true }
        if commandSelector == NSSelectorFromString("insertNewline:") { openFirstSearchResult(); return true }
        return false
    }

    private func rebuildSearch(on screen: NSScreen) {
        guard let panel else { return }
        buttons = barButtons; statusLabel = nil
        let root = WorkspaceSurfaceView()
        root.radius = 18
        let title = label("搜索应用")
        title.font = .systemFont(ofSize: scaled(18), weight: .semibold)
        let back = button("返回", symbol: "chevron.left", action: #selector(returnFromSearch))
        let header = NSStackView(views: [title, NSView(), back])
        header.orientation = .horizontal; header.alignment = .centerY
        back.widthAnchor.constraint(equalToConstant: scaled(112)).isActive = true
        back.heightAnchor.constraint(equalTo: header.heightAnchor).isActive = true
        searchField.controlSize = .large
        searchField.font = .systemFont(ofSize: scaled(22))
        searchField.isBezeled = false
        searchField.drawsBackground = false
        (searchField.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        searchField.focusRingType = .none
        searchField.placeholderAttributedString = NSAttributedString(string: "输入应用名搜索", attributes: [
            .font: NSFont.systemFont(ofSize: scaled(22)),
            .foregroundColor: NSColor.placeholderTextColor
        ])
        searchField.delegate = self
        searchField.target = nil; searchField.action = nil
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        searchField.identifier = NSUserInterfaceItemIdentifier("loupe-app-search")
        let searchBox = LauncherSearchBox()
        searchBox.field = searchField
        searchBox.radius = 12
        searchBox.fillColor = .textBackgroundColor
        searchField.textColor = .labelColor
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchBox.addSubview(searchField)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: searchBox.leadingAnchor, constant: scaled(12)),
            searchField.trailingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: scaled(-12)),
            searchField.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),
            searchField.heightAnchor.constraint(equalToConstant: scaled(40))
        ])
        let summary = label("")
        summary.font = .systemFont(ofSize: scaled(20))
        summary.maximumNumberOfLines = 2
        searchSummary = summary
        let grid = NSStackView()
        grid.orientation = .vertical; grid.alignment = .leading; grid.spacing = scaled(8)
        searchGrid = grid
        let tip = label("点选打开；回车打开首项")
        tip.font = .systemFont(ofSize: scaled(18))
        let stack = NSStackView(views: [header, searchBox, summary, grid, tip])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = scaled(10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: scaled(12)),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: scaled(-12)),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: scaled(12)),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: scaled(-12)),
            header.heightAnchor.constraint(equalToConstant: scaled(56)),
            searchBox.heightAnchor.constraint(equalToConstant: scaled(64)),
            summary.heightAnchor.constraint(equalToConstant: scaled(48)),
            grid.heightAnchor.constraint(equalToConstant: scaled(184)),
            tip.heightAnchor.constraint(equalToConstant: scaled(26))
        ] + stack.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        panel.contentView = root
        panel.setFrame(overlayFrame(on: screen, height: scaled(442)), display: true)
        updateSearchResults()
        root.layoutSubtreeIfNeeded()
    }

    private func updateSearchResults() {
        guard isSearching, let grid = searchGrid, let summary = searchSummary else { return }
        let all = applications()
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        func normalized(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) }
        let tokens = normalized(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let matches: [DesktopApplication]
        if tokens.isEmpty {
            let sections = preferences.sections(catalog: all, recent: workspaceApplications() + commonApplications(all))
            matches = sections.pinned + sections.recent
        } else {
            matches = all.filter { app in
                let name = normalized(app.name + " " + app.url.deletingPathExtension().lastPathComponent)
                return tokens.allSatisfy { name.contains($0) }
            }
        }
        searchResults = Array(matches.prefix(6))
        summary.stringValue = tokens.isEmpty ? "或直接选择下方应用" :
            (matches.isEmpty ? "未找到应用，换个名称试试" :
             (matches.count > 6 ? "找到 \(matches.count) 个，继续输入缩小范围" : "找到 \(matches.count) 个应用"))
        buttons.removeAll { $0.applicationURL != nil }
        for view in grid.arrangedSubviews { grid.removeArrangedSubview(view); view.removeFromSuperview() }
        for offset in stride(from: 0, to: 6, by: 2) {
            var cells: [NSView] = []
            for index in offset..<offset + 2 { cells.append(index < searchResults.count ? appButton(searchResults[index]) : NSView()) }
            let item = row(cells)
            grid.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            item.heightAnchor.constraint(equalToConstant: scaled(56)).isActive = true
        }
        panel?.contentView?.layoutSubtreeIfNeeded()
    }

    /// Test the same delegate path used by AppKit's field editor, without
    /// injecting keyboard input into another application.
    func setProbeSearchText(_ text: String) {
        guard isSearching else { return }
        searchField.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
    }

    func sendProbeSearchKey(_ characters: String, keyCode: UInt16) {
        guard isSearching, let panel,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode) else { return }
        if keyCode == 53 { panel.sendEvent(event) }
        else { panel.firstResponder?.keyDown(with: event) }
    }

    @objc private func quitPressed() {
        // A regular panel view keeps capture and touch events flowing. Capture
        // the target once; confirming later must not follow a changed focus.
        pendingQuitAction = onPrepareQuitApplication?()
        isExpanded = true
        rebuild()
        orderPanels()
    }

    @objc private func cancelQuitPressed() {
        pendingQuitAction = nil
        rebuild()
    }

    @objc private func confirmQuitPressed() {
        guard let action = pendingQuitAction else { return }
        collapse()
        action.perform()
    }

    #if WORKSPACE_TESTING
    // Text diagnostics allow a signed probe to validate placement and focus on
    // an existing display without creating a second workspace or launching apps.
    func snapshot() -> [String: Any] {
        guard let barPanel, let panel else { return ["visible": false, "panels": []] }
        let mainTop = NSScreen.screens.first?.frame.maxY ?? 0
        func buttonInfo(_ button: LauncherButton) -> [String: Any]? {
            guard let window = button.window, window.isVisible else { return nil }
            let point = window.convertPoint(toScreen: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
            return ["title": button.title, "x": Double(point.x), "y": Double(mainTop - point.y),
                "windowID": window.windowNumber,
                "width": Double(button.bounds.width), "height": Double(button.bounds.height),
                "contentFits": ceil((button.title as NSString).size(withAttributes: [.font: button.font!]).width)
                    + (button.image == nil ? 0 : button.iconSize + scaled(8)) + scaled(24) <= button.bounds.width,
                "app": button.applicationURL?.path ?? "", "shortcutID": button.shortcutID?.uuidString ?? ""]
        }
        func windowInfo(_ window: LauncherPanel, role: String) -> [String: Any] {
            ["role": role, "windowID": window.windowNumber, "visible": window.isVisible,
                "frame": NSStringFromRect(window.frame), "canBecomeKey": window.canBecomeKey,
                "isKeyWindow": window.isKeyWindow]
        }
        let activePanel = isExpanded && panel.isVisible ? panel : barPanel
        return ["visible": barPanel.isVisible, "expanded": isExpanded, "barPosition": barPosition.rawValue, "menuSize": menuSize.rawValue,
            "barAppearance": barPanel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue ?? "",
            "menuAppearance": panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue ?? "",
            "status": status, "feedbackVisible": feedbackPanel?.isVisible ?? false,
            "feedbackFrame": feedbackPanel.map { NSStringFromRect($0.frame) } ?? "",
            "feedbackIgnoresMouse": feedbackPanel?.ignoresMouseEvents ?? false,
            "searching": isSearching, "searchText": searchField.stringValue,
            "searchFieldFontSize": Double(searchField.font?.pointSize ?? 0),
            "searchInputBoxHeight": Double(searchField.superview?.frame.height ?? 0),
            "searchHasKeyboardFocus": panel.isKeyWindow && searchField.currentEditor() != nil,
            "searchEditorText": searchField.currentEditor()?.string ?? "",
            "catalogReady": !installedCatalog.isEmpty,
            "pinnedPaths": preferences.pinnedURLs.map(\.path),
            "confirmingQuit": pendingQuitAction != nil, "quitTargetName": pendingQuitAction?.applicationName ?? "",
            "displayID": displayID, "windowID": activePanel.windowNumber,
            "frame": NSStringFromRect(activePanel.frame), "canBecomeKey": activePanel.canBecomeKey,
            "barFrame": NSStringFromRect(barPanel.frame), "overlayFrame": NSStringFromRect(panel.frame),
            "overlayVisible": panel.isVisible,
            "menuPage": showsOperations ? "operations" : "applications",
            "overlayClearsBar": !panel.isVisible || panel.frame.minY >= barPanel.frame.maxY + 8,
            "panels": [windowInfo(barPanel, role: "bar"), windowInfo(panel, role: "overlay")],
            "barButtons": barButtons.compactMap(buttonInfo),
            "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0,
            "buttons": buttons.compactMap(buttonInfo)]
    }

    /// Isolated window-event check; never injects into another app or the
    /// physical pointer. Real OPPO input is verified separately on the phone.
    func sendProbeClick(_ info: [String: Any]) {
        guard let windowID = info["windowID"] as? Int,
              let panel = [barPanel, panel].compactMap({ $0 }).first(where: { $0.windowNumber == windowID && $0.isVisible }),
              let x = info["x"] as? Double, let y = info["y"] as? Double else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let point = panel.convertPoint(fromScreen: NSPoint(x: x, y: top - y))
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: timestamp, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
            modifierFlags: [], timestamp: timestamp + 0.01, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return }
        NSApp.postEvent(up, atStart: true)
        // Use the normal application dispatch so NSButton tracking receives
        // the correct currentEvent as well as the isolated target window.
        NSApp.sendEvent(down)
    }
    #endif
}
