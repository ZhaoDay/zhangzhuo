import AppKit

enum WorkspaceConsolePage: Int, CaseIterable {
    case workspace, pinned, shortcuts, tools, preview, settings
    static var navigationOrder: [Self] { [.workspace, .preview, .pinned, .shortcuts, .tools, .settings] }
    var title: String { ["工作区", "固定应用", "快捷按钮", "本机工具", "本机预览", "设置"][rawValue] }
    var symbol: String { ["display", "pin", "command", "wrench.and.screwdriver", "rectangle.on.rectangle", "gearshape"][rawValue] }
    var detail: String {
        ["设置手机上的 Mac 工作区", "选择手机菜单里的常用应用，拖动手柄排序",
         "自定义名称与快捷键，在工作区菜单中使用", "查看本机状态，处理连接异常",
         "在电脑上查看并操作工作区", "调整掌桌的外观偏好"][rawValue]
    }
}

@MainActor
extension WorkspaceController {
    func buildConsole() {
        let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
        }) ?? NSScreen.screens.first!
        let width = min(920, screen.visibleFrame.width - 60)
        let height = min(700, screen.visibleFrame.height - 60)
        window = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX - width / 2,
            y: screen.visibleFrame.midY - height / 2, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = AppBranding.name + " · 控制台"
        window.minSize = NSSize(width: 760, height: 560)
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentMinSize = NSSize(width: 760, height: 538)
        window.backgroundColor = .windowBackgroundColor
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let root = window.contentView!
        root.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let sidebar = WorkspaceSurfaceView()
        sidebar.radius = 0; sidebar.showsBorder = false; sidebar.fillColor = .windowBackgroundColor
        sidebar.frame = NSRect(x: 0, y: 0, width: 196, height: height)
        sidebar.autoresizingMask = [.height]; root.addSubview(sidebar)
        let nav = NSStackView(); nav.orientation = .vertical; nav.alignment = .leading; nav.spacing = 6
        nav.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(nav)
        let brand = consoleLabel(AppBranding.name, size: 24, weight: .semibold)
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyDown
        logo.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-console-logo")
        logo.setAccessibilityLabel(AppBranding.name + " 标志")
        logo.widthAnchor.constraint(equalToConstant: 64).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let subtitle = consoleLabel(AppBranding.subtitle, size: 14, secondary: true)
        subtitle.maximumNumberOfLines = 1
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-console-subtitle")
        let brandCopy = consoleStack([brand, subtitle]); brandCopy.spacing = 4
        let brandRow = consoleRow([logo, brandCopy]); brandRow.spacing = 10
        nav.addArrangedSubview(brandRow)
        nav.setCustomSpacing(24, after: brandRow)
        for page in WorkspaceConsolePage.navigationOrder {
            let item = WorkspaceNavigationButton(title: page.title, target: self, action: #selector(selectConsolePagePressed(_:)))
            item.symbol = page.symbol; item.tag = page.rawValue; item.isBordered = false
            item.setAccessibilityLabel(page.title)
            item.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-console-\(page.rawValue)")
            nav.addArrangedSubview(item); consoleNavigation[page] = item
            item.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
            item.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        pinnedButton = consoleNavigation[.pinned]
        advancedButton = consoleNavigation[.tools]
        let sidebarTip = consoleHelp("关闭此窗口不会中断工作区。")
        sidebarTip.font = .systemFont(ofSize: 12)
        sidebarTip.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(sidebarTip)
        let divider = NSBox(); divider.boxType = .separator
        divider.frame = NSRect(x: 196, y: 0, width: 1, height: height); divider.autoresizingMask = [.height]
        root.addSubview(divider)
        let scroll = NSScrollView(); scroll.drawsBackground = false
        consoleScroll = scroll
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.frame = NSRect(x: 197, y: 0, width: width - 197, height: height)
        scroll.autoresizingMask = [.width, .height]; root.addSubview(scroll)
        let document = DesktopSidebarView(); document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        let content = NSStackView(views: [consoleTitle, consoleDetail, consolePages])
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 8
        content.setCustomSpacing(24, after: consoleDetail)
        content.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(content)
        consoleTitle.font = .systemFont(ofSize: 24, weight: .semibold)
        consoleDetail.font = .systemFont(ofSize: 14); consoleDetail.textColor = .secondaryLabelColor
        consolePages.orientation = .vertical; consolePages.alignment = .leading
        consolePages.detachesHiddenViews = true
        for page in WorkspaceConsolePage.allCases where page != .preview {
            let stack = consoleStack([]); stack.isHidden = true
            consolePageViews[page] = stack; consolePages.addArrangedSubview(stack)
            stack.widthAnchor.constraint(equalTo: consolePages.widthAnchor).isActive = true
        }
        buildWorkspacePage(); buildPinnedPage(); buildShortcutPage(); buildToolsPage(); buildSettingsPage()
        buildPreviewPage(in: root)
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -14),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 28),
            sidebarTip.leadingAnchor.constraint(equalTo: nav.leadingAnchor), sidebarTip.trailingAnchor.constraint(equalTo: nav.trailingAnchor),
            sidebarTip.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -22),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 32),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -32),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 28),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)
        ] + content.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        canvas.onDraw = { [weak self] frame, at in self?.record(frame, at: at) }
        canvas.onZoom = { [weak self] scale in
            guard let self else { return }
            zoomLabel.stringValue = "\(Int((scale * 100).rounded()))%"
            deviceProfiles.rememberZoom(scale, for: layoutMemory.context?.key ?? workspaceLayoutKey)
        }
        configureWorkspaceLayout()
        window.setContentSize(NSSize(width: width, height: height))
        if !localWindowMemory.restore(window, key: WorkspaceLocalWindowMemory.consoleKey, screen: screen) { window.center() }
        selectConsolePage(localWindowMemory.page)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        saveLocalWindowGeometry()
    }

    func consoleLabel(_ text: String, size: CGFloat = 16, weight: NSFont.Weight = .medium, secondary: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text); label.font = .systemFont(ofSize: size, weight: weight)
        if secondary { label.textColor = .secondaryLabelColor }; return label
    }
    func consoleHelp(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 14); label.textColor = .secondaryLabelColor; return label
    }
    func consoleStack(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading
        stack.spacing = 16; stack.detachesHiddenViews = true
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }
    func consoleRow(_ views: [NSView], equal: Bool = false) -> NSStackView {
        let row = NSStackView(views: views); row.orientation = .horizontal; row.alignment = .centerY
        row.spacing = 12; if equal { row.distribution = .fillEqually }; return row
    }
    func consoleCard(_ title: String, views: [NSView]) -> NSView {
        let card = WorkspaceSurfaceView()
        let stack = consoleStack([consoleLabel(title)] + views)
        stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ]); return card
    }
    func addConsoleCard(_ view: NSView, to page: WorkspaceConsolePage) {
        let stack = consolePageViews[page] as! NSStackView; stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    func consoleAction(_ title: String, action: Selector) -> NSButton {
        let result = button(title, action: action); result.controlSize = .large
        result.font = .systemFont(ofSize: 14, weight: .medium)
        result.heightAnchor.constraint(equalToConstant: 36).isActive = true; return result
    }

    func buildWorkspacePage() {
        state.font = .systemFont(ofSize: 14); state.textColor = .secondaryLabelColor
        state.lineBreakMode = .byTruncatingTail
        ratio.addItems(withTitles: presets.map {
            $0.0 == "9:17" ? "9:17（竖屏推荐）" : ($0.0 == "17:9" ? "17:9（横屏推荐）" : $0.0)
        })
        if let saved = UserDefaults.standard.string(forKey: "workspacePreset"),
           let index = presets.firstIndex(where: { $0.0 == saved }) { ratio.selectItem(at: index) }
        ratio.controlSize = .large; ratio.font = .systemFont(ofSize: 14)
        ratio.target = self; ratio.action = #selector(changeRatio)
        ratio.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-ratio")
        ratio.setAccessibilityLabel("屏幕比例")
        deviceProfileControl.controlSize = .large; deviceProfileControl.font = .systemFont(ofSize: 14)
        deviceProfileControl.target = self; deviceProfileControl.action = #selector(changeDeviceProfile(_:))
        deviceProfileControl.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-device-profile")
        deviceProfileControl.setAccessibilityLabel("设备预设")
        deviceProfileControl.widthAnchor.constraint(equalToConstant: 212).isActive = true
        saveDeviceProfileButton = consoleAction("保存", action: #selector(saveDeviceProfile))
        deleteDeviceProfileButton = consoleAction("删除", action: #selector(deleteDeviceProfile))
        saveDeviceProfileButton?.toolTip = "按名称保存当前比例和菜单配置"
        deleteDeviceProfileButton?.toolTip = "删除选中的预设，当前工作区配置保留"
        let deviceRow = consoleRow([consoleLabel("设备预设", size: 14), NSView(), deviceProfileControl,
            saveDeviceProfileButton!, deleteDeviceProfileButton!])
        refreshDeviceProfileControl()
        let ratioRow = consoleRow([consoleLabel("屏幕比例", size: 14), NSView(), ratio])
        ratio.widthAnchor.constraint(equalToConstant: 212).isActive = true
        let ratioHelp = consoleHelp("连接 Mac 后，在远控应用中选择工作区。更换比例后重新选择。")
        ratioHelp.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-ratio-help")
        barPositionControl.segmentCount = WorkspaceBarPosition.allCases.count
        barPositionControl.trackingMode = .selectOne
        barPositionControl.controlSize = .large; barPositionControl.font = .systemFont(ofSize: 14)
        for (index, position) in WorkspaceBarPosition.allCases.enumerated() {
            barPositionControl.setLabel(position.title, forSegment: index)
        }
        barPositionControl.selectedSegment = WorkspaceBarPosition.allCases.firstIndex(of: launcher.barPosition) ?? 1
        barPositionControl.target = self; barPositionControl.action = #selector(changeBarPosition(_:))
        barPositionControl.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-bar-position")
        barPositionControl.setAccessibilityLabel("底栏位置")
        barPositionControl.toolTip = "底栏与展开菜单一起移动，两侧保留安全边距。"
        barPositionControl.widthAnchor.constraint(equalToConstant: 212).isActive = true
        let positionRow = consoleRow([consoleLabel("底栏位置", size: 14), NSView(), barPositionControl])
        workspaceToggleButton = consoleAction("停用工作区", action: #selector(toggleWorkspace))
        workspaceToggleButton?.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-workspace-toggle")
        workspaceToggleButton?.toolTip = "送回窗口后释放虚拟屏，掌桌控制台仍保留。"
        workspaceLifecycleStatus.font = .systemFont(ofSize: 14); workspaceLifecycleStatus.textColor = .secondaryLabelColor
        workspaceLifecycleStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-workspace-lifecycle-status")
        workspaceLifecycleStatus.isHidden = true
        let workspaceRow = consoleRow([state, NSView(), workspaceToggleButton!])
        addConsoleCard(consoleCard(AppBranding.workspaceDisplayName, views: [workspaceRow, deviceRow, ratioRow, ratioHelp,
            workspaceLifecycleStatus]), to: .workspace)
        menuSizeControl.segmentCount = WorkspaceMenuSize.allCases.count
        menuSizeControl.trackingMode = .selectOne; menuSizeControl.controlSize = .large
        menuSizeControl.font = .systemFont(ofSize: 14)
        for (index, size) in WorkspaceMenuSize.allCases.enumerated() { menuSizeControl.setLabel(size.title, forSegment: index) }
        menuSizeControl.selectedSegment = WorkspaceMenuSize.allCases.firstIndex(of: launcher.menuSize) ?? 0
        menuSizeControl.target = self; menuSizeControl.action = #selector(changeMenuSize(_:))
        menuSizeControl.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-menu-size")
        menuSizeControl.setAccessibilityLabel("菜单尺寸")
        menuSizeControl.widthAnchor.constraint(equalToConstant: 212).isActive = true
        let menuSizeRow = consoleRow([consoleLabel("菜单尺寸", size: 14), NSView(), menuSizeControl])
        addConsoleCard(consoleCard("工作区菜单", views: [positionRow, menuSizeRow,
            consoleHelp("位置和尺寸同时应用到底栏与展开菜单。大号放大文字和点击区域。")]), to: .workspace)
        let returnHome = consoleAction("回到主屏", action: #selector(returnToMainScreen))
        returnHome.toolTip = "将 Dock 和鼠标带回主屏，鼠标停在主屏中央。"
        returnAllButton = consoleAction("全部送回主屏", action: #selector(sendAllWorkspaceWindowsHome))
        returnAllButton.identifier = NSUserInterfaceItemIdentifier("loupe-return-all"); returnAllButton.isEnabled = false
        returnAllButton.toolTip = "送回工作区里的全部窗口，保留最小化状态。"
        returnAllStatus.font = .systemFont(ofSize: 14); returnAllStatus.textColor = .secondaryLabelColor
        returnAllStatus.identifier = NSUserInterfaceItemIdentifier("loupe-return-all-status"); returnAllStatus.isHidden = true
        addConsoleCard(consoleCard("返回电脑", views: [consoleRow([returnHome, returnAllButton!], equal: true),
            consoleHelp("回到主屏带回鼠标与 Dock；全部送回会移动工作区中的应用窗口。"), returnAllStatus]), to: .workspace)
    }

    @objc func changeBarPosition(_ sender: NSSegmentedControl) {
        guard WorkspaceBarPosition.allCases.indices.contains(sender.selectedSegment) else { return }
        launcher.setBarPosition(WorkspaceBarPosition.allCases[sender.selectedSegment])
        refreshDeviceProfileControl()
    }

    func buildSettingsPage() {
        appearanceControl.segmentCount = WorkspaceAppearance.allCases.count
        appearanceControl.trackingMode = .selectOne
        appearanceControl.controlSize = .large; appearanceControl.font = .systemFont(ofSize: 14)
        for (index, mode) in WorkspaceAppearance.allCases.enumerated() {
            appearanceControl.setLabel(mode.title, forSegment: index)
        }
        appearanceControl.selectedSegment = WorkspaceAppearance.allCases.firstIndex(of: .saved(in: appearanceDefaults)) ?? 0
        appearanceControl.target = self; appearanceControl.action = #selector(changeAppearance(_:))
        appearanceControl.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-appearance")
        appearanceControl.setAccessibilityLabel("外观")
        appearanceControl.widthAnchor.constraint(equalToConstant: 280).isActive = true
        let appearanceRow = consoleRow([appearanceControl, NSView()])
        addConsoleCard(consoleCard("外观", views: [appearanceRow,
            consoleHelp("控制台和工作区菜单统一切换，跟随系统会自动同步 Mac 外观。")]), to: .settings)
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "开发版"
        let versionLabel = (info["ZhangzhuoReleaseTag"] as? String).map { $0 + " · 测试版" } ?? version
        let build = info["CFBundleVersion"] as? String ?? "—"
        accessibilityStatus.font = .systemFont(ofSize: 14); capturePermissionStatus.font = .systemFont(ofSize: 14)
        accessibilityStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-accessibility-status")
        capturePermissionStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-capture-permission-status")
        addConsoleCard(consoleCard("关于掌桌", views: [consoleLabel("版本 \(versionLabel)（\(build)）", size: 14),
            consoleHelp(AppBranding.subtitle + "。通过支持切换显示器的远控应用使用。"),
            consoleRow([consoleAction("GitHub 项目", action: #selector(openProjectPage)), NSView()])]), to: .settings)
        addConsoleCard(consoleCard("权限与帮助", views: [accessibilityStatus, capturePermissionStatus,
            consoleRow([consoleAction("刷新状态", action: #selector(refreshPermissionStatus)),
                consoleAction("打开系统设置", action: #selector(openSystemSettings))], equal: true),
            consoleHelp("1. 启用工作区并选择比例。\n2. 在远控应用中选择 Zhangzhuo Workspace。\n3. 用底栏打开应用和控制窗口。\n节能模式只暂停本机预览；停用工作区会送回窗口并释放虚拟屏。"),
            consoleRow([consoleAction("使用说明", action: #selector(openUsageGuide)), NSView()])]), to: .settings)
        refreshPermissionStatus()
    }

    @objc func changeMenuSize(_ sender: NSSegmentedControl) {
        guard WorkspaceMenuSize.allCases.indices.contains(sender.selectedSegment) else { return }
        layoutMemory.captureWorkspaceLayouts()
        launcher.setMenuSize(WorkspaceMenuSize.allCases[sender.selectedSegment])
        configureWorkspaceLayout()
        refreshDeviceProfileControl()
    }
    @objc func refreshPermissionStatus() {
        accessibilityStatus.stringValue = "辅助功能：" + (AXIsProcessTrusted() ? "已允许" : "未允许，窗口操作需要此权限")
        capturePermissionStatus.stringValue = "屏幕录制：" + (CGPreflightScreenCaptureAccess() ? "已允许" : "未允许，仅本机预览需要")
    }
    @objc func openProjectPage() { NSWorkspace.shared.open(URL(string: "https://github.com/ZhaoDay/zhangzhuo")!) }
    @objc func openUsageGuide() { WorkspaceUsageGuide.shared.show() }
    @objc func openSystemSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    @objc func changeAppearance(_ sender: NSSegmentedControl) {
        guard WorkspaceAppearance.allCases.indices.contains(sender.selectedSegment) else { return }
        let mode = WorkspaceAppearance.allCases[sender.selectedSegment]
        appearanceDefaults.set(mode.rawValue, forKey: WorkspaceAppearance.preferenceKey)
        mode.apply()
    }

    func buildPinnedPage() {
        pinnedPanel.orientation = .vertical; pinnedPanel.alignment = .leading; pinnedPanel.spacing = 10
        pinnedPanel.detachesHiddenViews = true
        pinnedPanel.onMove = { [weak self] source, destination in
            guard let self else { return }
            do { try self.appPreferences.move(from: source, to: destination); self.reloadPinnedSettings(); self.launcher.refreshApplications() }
            catch { self.pinnedHelp.stringValue = error.localizedDescription }
        }
        for index in 0..<WorkspaceAppPreferences.maximumPinned {
            let handle = PinnedApplicationDragHandle(); handle.list = pinnedPanel; handle.index = index
            handle.toolTip = "拖动调整顺序"; handle.setAccessibilityLabel("拖动第 \(index + 1) 个固定应用排序")
            let number = consoleLabel("\(index + 1).", size: 14, secondary: true); number.alignment = .right
            number.identifier = NSUserInterfaceItemIdentifier("loupe-pin-number-\(index)")
            let choose = consoleAction("选择应用…", action: #selector(choosePinnedApplication(_:)))
            choose.tag = index; choose.cell?.lineBreakMode = .byTruncatingTail
            choose.imagePosition = .imageLeading; choose.imageScaling = .scaleProportionallyDown
            choose.identifier = NSUserInterfaceItemIdentifier("loupe-pin-\(index)")
            let remove = consoleAction("×", action: #selector(removePinnedApplication(_:)))
            remove.tag = index; remove.toolTip = "取消固定"; remove.setAccessibilityLabel("取消第 \(index + 1) 个固定应用")
            remove.identifier = NSUserInterfaceItemIdentifier("loupe-unpin-\(index)")
            let line = consoleRow([handle, number, choose, remove])
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant: 46), handle.widthAnchor.constraint(equalToConstant: 24),
                handle.heightAnchor.constraint(equalToConstant: 32), number.widthAnchor.constraint(equalToConstant: 20),
                remove.widthAnchor.constraint(equalToConstant: 36), choose.widthAnchor.constraint(equalTo: line.widthAnchor, constant: -116)
            ])
            pinnedPanel.addArrangedSubview(line); line.widthAnchor.constraint(equalTo: pinnedPanel.widthAnchor).isActive = true
            pinnedChoices.append(choose); pinnedRemovers.append(remove); pinnedHandles.append(handle)
        }
        pinnedHelp.font = .systemFont(ofSize: 14); pinnedHelp.textColor = .secondaryLabelColor
        pinnedCount.font = .systemFont(ofSize: 14); pinnedCount.textColor = .secondaryLabelColor
        pinnedCount.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-pinned-count")
        addConsoleCard(consoleCard("手机应用菜单", views: [pinnedCount, pinnedPanel, pinnedHelp]), to: .pinned)
        reloadPinnedSettings()
    }
    func buildShortcutPage() {
        shortcutSettings.showAsPage()
        addConsoleCard(consoleCard("我的快捷按钮", views: [consoleHelp("最多 4 个。可发送到当前应用或触发系统全局快捷键。"), shortcutSettings]), to: .shortcuts)
    }
    func buildToolsPage() {
        oppoButton = consoleAction("重启 OPPO 连接", action: #selector(restartOPPO))
        oppoButton.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-restart"); oppoButton.isEnabled = false
        oppoStatus.font = .systemFont(ofSize: 14); oppoStatus.textColor = .secondaryLabelColor; oppoStatus.isHidden = true
        oppoStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-status")
        let help = consoleHelp("仅适用于 OPPO 互联。黑屏或切屏卡住时使用；连接会短暂断开，随后重新选择工作区。")
        help.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-help")
        addConsoleCard(consoleCard("OPPO 连接恢复", views: [help, oppoButton!, oppoStatus]), to: .tools)
        toDeskButton = consoleAction("重启 ToDesk 连接", action: #selector(restartToDesk))
        toDeskButton?.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-todesk-restart")
        toDeskButton?.isEnabled = false
        toDeskStatus.font = .systemFont(ofSize: 14); toDeskStatus.textColor = .secondaryLabelColor
        toDeskStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-todesk-status"); toDeskStatus.isHidden = true
        let toDeskHelp = consoleHelp("需要在 Mac 上授权管理员权限。连接会短暂断开，完成后在 ToDesk 重新连接并选择工作区。")
        toDeskHelp.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-todesk-help")
        addConsoleCard(consoleCard("ToDesk 连接恢复", views: [toDeskHelp, toDeskButton!, toDeskStatus]), to: .tools)
        metrics.font = .monospacedSystemFont(ofSize: 14, weight: .regular); metrics.textColor = .secondaryLabelColor
        metrics.maximumNumberOfLines = 6; metrics.lineBreakMode = .byWordWrapping
        addConsoleCard(consoleCard("本机预览状态", views: [metrics,
            consoleAction("重连本机预览", action: #selector(reconnect))]), to: .tools)
        advancedPanel = consolePageViews[.tools] as? NSStackView
    }

    @objc func selectConsolePagePressed(_ sender: NSButton) {
        guard let page = WorkspaceConsolePage(rawValue: sender.tag) else { return }; selectConsolePage(page)
    }
    func selectConsolePage(_ page: WorkspaceConsolePage) {
        if !usesDemo { localWindowMemory.savePage(page) }
        consolePage = page; consoleTitle.stringValue = page.title; consoleDetail.stringValue = page.detail
        for (key, view) in consolePageViews { view.isHidden = key != page }
        consoleScroll?.isHidden = page == .preview
        for (key, button) in consoleNavigation { button.selected = key == page }
        window.contentView?.layoutSubtreeIfNeeded(); reconcilePreview()
        if page == .settings { refreshPermissionStatus() }
    }
}
