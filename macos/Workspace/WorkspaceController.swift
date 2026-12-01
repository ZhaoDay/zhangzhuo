import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class WorkspaceController: NSObject, NSWindowDelegate {
    let workspace = PortraitWorkspace()
    let launcher = WorkspaceLauncher()
    lazy var windowActions = WorkspaceWindowActions(launcher: launcher, displayID: { [weak self] in self?.workspace.displayID ?? 0 })
    let shortcutSettings = WorkspaceShortcutSettings()
    private lazy var shortcutRunner = WorkspaceShortcutRunner(launcher: launcher,
        preferences: shortcutSettings.preferences, displayID: { [weak self] in self?.workspace.displayID ?? 0 },
        isReady: { [weak self] in
            guard let self else { return false }
            return self.workspace.isOnline && self.virtualBounds == self.workspace.bounds && self.returnAllTask == nil
        })
    var advancedPanel: NSStackView!
    var advancedButton: NSButton!
    let pinnedPanel = PinnedApplicationList()
    var pinnedButton: NSButton!
    var pinnedChoices: [NSButton] = []
    var pinnedRemovers: [NSButton] = []
    var pinnedHandles: [PinnedApplicationDragHandle] = []
    let pinnedHelp = NSTextField(wrappingLabelWithString: "")
    var appPreferences: WorkspaceAppPreferences { WorkspaceAppPreferences(defaults: .standard) }
    let oppoStatus = NSTextField(wrappingLabelWithString: "")
    var oppoButton: NSButton!
    var oppoTask: Task<Void, Never>?
    var toDeskTask: Task<Void, Never>?
    var toDeskButton: NSButton?
    let toDeskStatus = NSTextField(wrappingLabelWithString: "")
    var oppoPreparedRevision: UUID?
    let port: UInt16 = 5902
    let presets: [(String, Int, Int)] = [("9:16", 720, 1280), ("9:17", 720, 1360), ("9:18", 720, 1440), ("9:19.5", 720, 1560), ("4:7", 800, 1400), ("16:9", 1280, 720), ("17:9", 1360, 720)]
    var window: NSWindow!
    var consolePage = WorkspaceConsolePage.workspace
    var consolePageViews: [WorkspaceConsolePage: NSView] = [:]
    var consoleNavigation: [WorkspaceConsolePage: WorkspaceNavigationButton] = [:]
    let consoleTitle = NSTextField(labelWithString: "")
    let consoleDetail = NSTextField(labelWithString: "")
    let consolePages = NSStackView()
    let pinnedCount = NSTextField(labelWithString: "")
    var consoleScroll: NSScrollView?
    var consolePreviewPage: NSView?
    let consolePreviewMount = NSView()
    var previewSurface: NSView?
    var previewSurfaceConstraints: [NSLayoutConstraint] = []
    var previewDetachedMessage: NSStackView?
    var previewWindowButton: NSButton?
    var previewWindow: NSWindow?
    var previewWindowAspect: CGFloat?
    var previewWindowClosed = true
    let canvas = PreviewCanvas()
    let ratio = NSPopUpButton()
    let barPositionControl = NSSegmentedControl()
    let appearanceControl = NSSegmentedControl()
    var appearanceDefaults: UserDefaults = .standard
    let menuSizeControl = NSSegmentedControl()
    var layoutMemory = WorkspaceWindowLayoutMemory()
    var deviceProfiles = WorkspaceDeviceProfiles()
    var localWindowMemory = WorkspaceLocalWindowMemory()
    let deviceProfileControl = NSPopUpButton()
    var saveDeviceProfileButton: NSButton?
    var deleteDeviceProfileButton: NSButton?
    var isRestoringWindowGeometry = false
    var previewWindowLayoutKey: String?
    var pendingLayoutWindows: [(NSRunningApplication, AXUIElement)] = []
    let previewStatus = NSTextField(wrappingLabelWithString: "本机预览未开启")
    var workspaceEnabled = UserDefaults.standard.object(forKey: "workspaceEnabled") as? Bool ?? true
    var isPreparingWorkspace = false
    var isDisablingWorkspace = false
    var workspaceLifecycleFailure = false
    var lifecycleDefaults: UserDefaults = .standard
    var workspaceToggleButton: NSButton?
    let workspaceLifecycleStatus = NSTextField(wrappingLabelWithString: "")
    let accessibilityStatus = NSTextField(labelWithString: "")
    let capturePermissionStatus = NSTextField(labelWithString: "")
    let state = NSTextField(labelWithString: "准备中")
    let metrics = NSTextField(labelWithString: "等待测量")
    let input = NSTextField()
    let appLabel = NSTextField(labelWithString: "当前：虚拟桌面")
    let zoomLabel = NSTextField(labelWithString: "100%")
    let router = DesktopInputRouter()
    var controlledApp: NSRunningApplication?
    var desktopMode = !CommandLine.arguments.contains("--self-test")
    var launchTask: Task<Void, Never>?
    var returnAllTask: Task<Void, Never>?
    var returnAllButton: NSButton!
    let returnAllStatus = NSTextField(wrappingLabelWithString: "")
    #if WORKSPACE_TESTING
    var returnTestStarted = false
    var lifecycleTestStarted = false
    var returnTestApplications: [NSRunningApplication]?
    #endif
    #if WORKSPACE_TESTING
    var launchTestStarted = false
    #endif
    #if WORKSPACE_TESTING
    var initialAppOpened = false
    #endif
    var keyboardPanel: NSStackView!
    var keyboardButton: NSButton!
    var server: TCPServer?
    var streamer: Streamer?
    var startTask: Task<Void, Never>?
    var previewTask: Task<Void, Never>?
    var previewRevision = UUID()
    var previewEnabled = UserDefaults.standard.bool(forKey: "localPreviewEnabled")
    var previewFPS = UserDefaults.standard.integer(forKey: "localPreviewFPS") == 30 ? 30 : 10
    var activePreviewFPS = 0
    var previewFailed = false
    #if WORKSPACE_TESTING
    var previewTestStarted = false
    var previewAspectTestStarted = false
    var layoutTestStarted = false
    #endif
    var consoleClosed = false
    let powerSwitch = NSButton(checkboxWithTitle: "节能模式", target: nil, action: nil)
    let frameRate = NSPopUpButton()
    #if WORKSPACE_TESTING
    var usesDemo: Bool { selfTest || workspaceTest || CommandLine.arguments.contains("--app-test") }
    #else
    var usesDemo: Bool { false }
    #endif
    var shouldPreview: Bool {
        workspaceEnabled && !isDisablingWorkspace && workspace.isOnline && virtualBounds == workspace.bounds && !previewFailed
            && (usesDemo || (previewEnabled && !NSApp.isHidden && previewIsVisible))
    }
    var previewIsVisible: Bool {
        if let previewWindow, !previewWindowClosed {
            return previewWindow.isVisible && !previewWindow.isMiniaturized
        }
        return consolePage == .preview && !consoleClosed && window?.isVisible == true && window?.isMiniaturized == false
    }
    var client: DesktopClient?
    var timer: Timer?
    var generation = UUID()
    #if WORKSPACE_TESTING
    var demoSession = ""
    #endif
    var demoPID: Int32?
    #if WORKSPACE_TESTING
    var demoInfo: DesktopDemoInfo?
    #endif
    var virtualBounds = CGRect.zero
    var rendered = 0
    var measuredSamples = 0
    var sums = [Double](repeating: 0, count: 5)
    var lastDecoded = 0.0
    var lastStats = Date().timeIntervalSince1970
    var lastFrameAt = 0.0
    #if WORKSPACE_TESTING
    var phase = 0
    #endif
    #if WORKSPACE_TESTING
    var phaseStarted = Date().timeIntervalSince1970
    #endif
    #if WORKSPACE_TESTING
    var selfTest = CommandLine.arguments.contains("--self-test")
    #else
    var selfTest: Bool { false }
    #endif
    #if WORKSPACE_TESTING
    var testChecks: [String: Bool] = [:]
    #endif
    #if WORKSPACE_TESTING
    var testMeasurements: [[String: Double]] = []
    #endif
    #if WORKSPACE_TESTING
    var savedFirstFrame = false
    #endif
    #if WORKSPACE_TESTING
    var workspaceTest = CommandLine.arguments.contains("--workspace-test")
    #else
    var workspaceTest: Bool { false }
    #endif
    #if WORKSPACE_TESTING
    var workspaceTestPhase = 0
    #endif
    #if WORKSPACE_TESTING
    var workspaceTestStarted = Date()
    #endif
    #if WORKSPACE_TESTING
    var workspaceTestDisplayID: CGDirectDisplayID = 0
    #endif
    #if WORKSPACE_TESTING
    var workspaceChecks: [String: Bool] = [:]
    #endif
    #if WORKSPACE_TESTING
    let cache: URL
    #endif
    #if WORKSPACE_TESTING
    var infoURL: URL { cache.appendingPathComponent("demo.json") }
    #endif
    #if WORKSPACE_TESTING
    var resultURL: URL { cache.appendingPathComponent("self-test.json") }
    #endif

    override init() {
        #if WORKSPACE_TESTING
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Loupe/DesktopTest")
        cache = base.appendingPathComponent(desktopArgument("--test-session") ?? UUID().uuidString)
        #endif
        super.init()
        #if WORKSPACE_TESTING
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        #endif
        launcher.onOpenApplication = { [weak self] url in self?.openApplication(url) }
        launcher.onFitWindow = { [weak self] in self?.fitCurrentWorkspaceWindow() }
        launcher.onMinimizeWindow = { [weak self] in self?.performWorkspaceWindowOperation(.minimize) }
        launcher.onSwitchPreviousApplication = { [weak self] in self?.switchPreviousWorkspaceApplication() }
        launcher.onCloseWindow = { [weak self] in self?.performWorkspaceWindowOperation(.close) }
        launcher.onSendWindowToMainDisplay = { [weak self] in self?.sendCurrentWorkspaceWindowHome() }
        launcher.onZoomApplication = { [weak self] action in self?.zoomWorkspaceApplication(action) }
        launcher.onMoveCurrentApplication = { [weak self] in self?.moveCurrentApplication() }
        launcher.onPrepareQuitApplication = { [weak self] in self?.prepareWorkspaceQuit() }
        launcher.onShortcutButton = { [weak self] id in self?.shortcutRunner.perform(id) }
        shortcutSettings.onChange = { [weak self] in self?.launcher.refreshApplications() }
        _ = windowActions
        NotificationCenter.default.addObserver(self, selector: #selector(applicationVisibilityChanged), name: NSApplication.didHideNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationVisibilityChanged), name: NSApplication.didUnhideNotification, object: NSApp)
    }

    func show() {
        if window != nil {
            consoleClosed = false; previewFailed = false
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            reconcilePreview()
            return
        }
        buildWindow()
        if workspaceEnabled { restart() }
        else { refreshWorkspaceStatus(); updateConnectionRecoveryReadiness(); reconcilePreview() }
        #if WORKSPACE_TESTING
        print("workspace development cache: \(cache.path)")
        #endif
    }

    func buildWindow() {
        #if WORKSPACE_TESTING
        if usesDemo { buildDevelopmentWindow(); return }
        #endif
        buildConsole()
    }

    #if WORKSPACE_TESTING
    func buildDevelopmentWindow() {
        let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
        }) ?? NSScreen.screens.first!
        let height = min(780, screen.visibleFrame.height - 60)
        let width = min(900, screen.visibleFrame.width - 80)
        window = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX - width / 2,
            y: screen.visibleFrame.midY - height / 2, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = AppBranding.name + " · 控制台"
        window.minSize = NSSize(width: 720, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = NSColor(calibratedWhite: 0.075, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.level = .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let root = NSView()
        window.contentView = root
        let title = NSTextField(labelWithString: "工作区预览")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        state.font = .systemFont(ofSize: 14)
        state.textColor = .secondaryLabelColor
        state.lineBreakMode = .byTruncatingTail
        let preview = NSStackView(views: [title, state, canvas])
        preview.orientation = .vertical; preview.alignment = .leading; preview.spacing = 10
        preview.translatesAutoresizingMaskIntoConstraints = false
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = 12
        canvas.layer?.masksToBounds = true
        root.addSubview(preview)

        let sidebar = NSScrollView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.hasVerticalScroller = true; sidebar.autohidesScrollers = true
        sidebar.drawsBackground = true
        sidebar.backgroundColor = NSColor(calibratedWhite: 0.115, alpha: 1)
        sidebar.wantsLayer = true; sidebar.layer?.cornerRadius = 12; sidebar.layer?.masksToBounds = true
        root.addSubview(sidebar)
        let document = DesktopSidebarView()
        document.translatesAutoresizingMaskIntoConstraints = false
        sidebar.documentView = document

        func row(_ views: [NSView], equal: Bool = false) -> NSStackView {
            let result = NSStackView(views: views)
            result.orientation = .horizontal; result.spacing = 8
            if equal { result.distribution = .fillEqually }
            return result
        }
        func label(_ text: String) -> NSTextField {
            let result = NSTextField(labelWithString: text)
            result.font = .systemFont(ofSize: 13, weight: .semibold)
            return result
        }
        func separator() -> NSBox {
            let line = NSBox(); line.boxType = .separator
            return line
        }
        let panelTitle = label(AppBranding.name + " · 工作区设置")
        panelTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        let productSubtitle = label(AppBranding.subtitle)
        productSubtitle.font = .systemFont(ofSize: 14)
        productSubtitle.textColor = .secondaryLabelColor
        appLabel.stringValue = desktopMode ? "当前：虚拟桌面" : "当前：示例"
        appLabel.font = .systemFont(ofSize: 12); appLabel.textColor = .secondaryLabelColor
        appLabel.lineBreakMode = .byTruncatingTail
        ratio.addItems(withTitles: presets.map {
            switch $0.0 {
            case "9:17": return "9:17（竖屏推荐）"
            case "17:9": return "17:9（横屏推荐）"
            default: return $0.0
            }
        })
        if !selfTest, !CommandLine.arguments.contains("--workspace-test"),
           let saved = UserDefaults.standard.string(forKey: "workspacePreset"),
           let index = presets.firstIndex(where: { $0.0 == saved }) {
            ratio.selectItem(at: index)
        }
        ratio.target = self; ratio.action = #selector(changeRatio)
        let ratioRow = row([ratio])
        let ratioHelp = NSTextField(wrappingLabelWithString: "竖屏选 9:17，横屏选 17:9。更换比例后，在远控应用中重新选择工作区。")
        ratioHelp.font = .systemFont(ofSize: 14); ratioHelp.textColor = .secondaryLabelColor
        ratioHelp.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-ratio-help")
        oppoButton = button("重启 OPPO 连接", action: #selector(restartOPPO))
        oppoButton.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-restart")
        oppoButton.font = .systemFont(ofSize: 14, weight: .medium)
        oppoButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        oppoButton.isEnabled = false
        oppoStatus.font = .systemFont(ofSize: 14); oppoStatus.textColor = .secondaryLabelColor
        oppoStatus.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-status")
        oppoStatus.isHidden = true
        let oppoHelp = NSTextField(wrappingLabelWithString: "仅在黑屏或切屏卡住时使用，会短暂断开连接。完成后在 OPPO 互联重新选择工作区。")
        oppoHelp.font = .systemFont(ofSize: 14); oppoHelp.textColor = .secondaryLabelColor
        oppoHelp.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-oppo-help")
        zoomLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        let zoomRow = row([button("−", action: #selector(zoomOut)), zoomLabel,
            button("+", action: #selector(zoomIn)), button("还原", action: #selector(resetZoom))])
        let help = NSTextField(wrappingLabelWithString: "捏合或 +/− 放大；放大后拖动或双指滚动平移，双击还原。")
        help.font = .systemFont(ofSize: 11); help.textColor = .secondaryLabelColor
        func shortcutButton(_ title: String, _ code: Int) -> NSButton {
            let result = button(title, action: #selector(shortcut(_:))); result.tag = code; return result
        }
        let appZoomRow = row([shortcutButton("⌘− 缩小", 17), shortcutButton("⌘+ 放大", 16)], equal: true)
        let appZoomTip = NSTextField(wrappingLabelWithString: "先点击小屏里的 App，再调整。需 App 支持 ⌘+/⌘−。")
        appZoomTip.font = .systemFont(ofSize: 11); appZoomTip.textColor = .secondaryLabelColor
        let keysA = row([shortcutButton("Esc", 1), shortcutButton("Ctrl+C", 2)], equal: true)
        let keysB = row([shortcutButton("Enter", 4), shortcutButton("Tab", 6)], equal: true)
        keyboardButton = button("隐藏文字输入", action: #selector(toggleKeyboard))
        input.placeholderString = "输入中文或英文"
        input.font = .systemFont(ofSize: 14)
        input.target = self; input.action = #selector(sendText)
        input.identifier = NSUserInterfaceItemIdentifier("loupe-input")
        let send = button("发送文字", action: #selector(sendText))
        let tip = NSTextField(wrappingLabelWithString: "先点击左边画面中的输入区，再发送文字。")
        tip.font = .systemFont(ofSize: 11); tip.textColor = .secondaryLabelColor
        keyboardPanel = NSStackView(views: [input, send, tip])
        keyboardPanel.orientation = .vertical; keyboardPanel.alignment = .leading; keyboardPanel.spacing = 8
        keyboardPanel.detachesHiddenViews = true
        metrics.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        metrics.textColor = .secondaryLabelColor
        metrics.maximumNumberOfLines = 6
        metrics.lineBreakMode = .byWordWrapping
        let oppoRecoveryViews: [NSView] = [label("OPPO 连接恢复"), oppoButton, oppoStatus, oppoHelp]
        let localToolViews: [NSView] = oppoRecoveryViews + [separator(), label("预览缩放"), zoomRow, help,
            button("重连本机预览", action: #selector(reconnect)), separator(),
            label("本机预览状态"), metrics]
        #if WORKSPACE_TESTING
        let testViews: [NSView] = [button("选择其他 App…", action: #selector(chooseOtherApplication)),
            button("控制整个虚拟桌面", action: #selector(controlDesktop)), button("回到示例", action: #selector(showDemo)),
            separator(), button("重连本机预览", action: #selector(reconnect)),
            label("预览缩放"), zoomRow, help, label("当前 App 缩放"), appZoomRow, appZoomTip,
            separator(), label("快捷键与文字输入"), keysA, keysB, keyboardButton,
            keyboardPanel, separator(), metrics]
        let advancedViews: [NSView] = selfTest ? testViews + [separator()] + oppoRecoveryViews : localToolViews
        #else
        let advancedViews: [NSView] = localToolViews
        #endif
        advancedPanel = NSStackView(views: advancedViews)
        advancedPanel.orientation = .vertical; advancedPanel.alignment = .leading; advancedPanel.spacing = 12
        advancedPanel.detachesHiddenViews = true
        advancedPanel.isHidden = !selfTest
        advancedButton = button(advancedPanel.isHidden ? "本机工具 ▸" : "本机工具 ▾", action: #selector(toggleAdvanced))
        advancedButton.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-local-tools")
        let consoleHelp = NSTextField(wrappingLabelWithString: "日常操作在手机应用栏完成。关闭控制台仍保留工作区；点击 Dock 或菜单栏的 \(AppBranding.name) 可重新打开。")
        consoleHelp.font = .systemFont(ofSize: 11); consoleHelp.textColor = .secondaryLabelColor
        let returnHome = button("回到主屏", action: #selector(returnToMainScreen))
        returnHome.toolTip = "将 Dock 和鼠标带回主屏，鼠标停在主屏中央。"
        returnAllButton = button("全部送回主屏", action: #selector(sendAllWorkspaceWindowsHome))
        returnAllButton.identifier = NSUserInterfaceItemIdentifier("loupe-return-all")
        returnAllButton.toolTip = "送回虚拟屏里的全部应用窗口，保留最小化状态。"
        returnAllButton.isEnabled = false
        let homeRow = row([returnHome, returnAllButton!], equal: true)
        for button in [returnHome, returnAllButton!] {
            button.font = .systemFont(ofSize: 14, weight: .medium)
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }
        returnAllStatus.font = .systemFont(ofSize: 14)
        returnAllStatus.textColor = .secondaryLabelColor
        returnAllStatus.identifier = NSUserInterfaceItemIdentifier("loupe-return-all-status")
        returnAllStatus.isHidden = true
        powerSwitch.target = self; powerSwitch.action = #selector(togglePower)
        powerSwitch.font = .systemFont(ofSize: 15, weight: .medium)
        powerSwitch.state = previewEnabled ? .off : .on
        powerSwitch.toolTip = "停止本机预览的采集、编码和解码；手机连接和应用栏继续工作。"
        powerSwitch.identifier = NSUserInterfaceItemIdentifier("loupe-power")
        frameRate.addItems(withTitles: ["10 fps（节能）", "30 fps（流畅）"])
        frameRate.selectItem(at: previewFPS == 30 ? 1 : 0)
        frameRate.target = self; frameRate.action = #selector(changePreviewRate)
        frameRate.identifier = NSUserInterfaceItemIdentifier("loupe-preview-fps")
        frameRate.isEnabled = previewEnabled
        let powerHelp = NSTextField(wrappingLabelWithString: "开启后暂停本机预览，手机照常使用。关闭或最小化控制台也会暂停预览。")
        powerHelp.font = .systemFont(ofSize: 14); powerHelp.textColor = .secondaryLabelColor
        pinnedButton = button("固定应用（0/\(WorkspaceAppPreferences.maximumPinned)） ▸", action: #selector(togglePinnedSettings))
        pinnedButton.identifier = NSUserInterfaceItemIdentifier("loupe-pinned-settings")
        pinnedPanel.orientation = .vertical; pinnedPanel.alignment = .leading; pinnedPanel.spacing = 10
        pinnedPanel.isHidden = true; pinnedPanel.detachesHiddenViews = true
        pinnedPanel.onMove = { [weak self] source, destination in
            guard let self else { return }
            do {
                try self.appPreferences.move(from: source, to: destination)
                self.reloadPinnedSettings()
                self.launcher.refreshApplications()
            } catch { self.pinnedHelp.stringValue = error.localizedDescription }
        }
        for index in 0..<WorkspaceAppPreferences.maximumPinned {
            let handle = PinnedApplicationDragHandle()
            handle.list = pinnedPanel; handle.index = index
            handle.toolTip = "拖动调整顺序"
            handle.setAccessibilityLabel("拖动第 \(index + 1) 个固定应用排序")
            let number = NSTextField(labelWithString: "\(index + 1).")
            number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
            number.textColor = .secondaryLabelColor
            number.alignment = .right
            number.identifier = NSUserInterfaceItemIdentifier("loupe-pin-number-\(index)")
            let choose = button("选择应用…", action: #selector(choosePinnedApplication(_:)))
            choose.tag = index; choose.font = .systemFont(ofSize: 14)
            choose.cell?.lineBreakMode = .byTruncatingTail
            choose.identifier = NSUserInterfaceItemIdentifier("loupe-pin-\(index)")
            let remove = button("×", action: #selector(removePinnedApplication(_:)))
            remove.tag = index; remove.toolTip = "取消固定"
            remove.identifier = NSUserInterfaceItemIdentifier("loupe-unpin-\(index)")
            let line = row([handle, number, choose, remove])
            handle.widthAnchor.constraint(equalToConstant: 24).isActive = true
            handle.heightAnchor.constraint(equalToConstant: 32).isActive = true
            number.widthAnchor.constraint(equalToConstant: 20).isActive = true
            remove.widthAnchor.constraint(equalToConstant: 32).isActive = true
            choose.widthAnchor.constraint(equalTo: line.widthAnchor, constant: -100).isActive = true
            pinnedPanel.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: pinnedPanel.widthAnchor).isActive = true
            pinnedChoices.append(choose); pinnedRemovers.append(remove)
            pinnedHandles.append(handle)
        }
        pinnedHelp.font = .systemFont(ofSize: 14); pinnedHelp.textColor = .secondaryLabelColor
        pinnedPanel.addArrangedSubview(pinnedHelp)
        pinnedHelp.widthAnchor.constraint(equalTo: pinnedPanel.widthAnchor).isActive = true
        reloadPinnedSettings()
        let views: [NSView] = [panelTitle, productSubtitle, label("屏幕比例"), ratioRow, ratioHelp,
            separator(), pinnedButton, pinnedPanel,
            separator(), shortcutSettings,
            separator(), label("本机预览"), powerSwitch, frameRate, powerHelp,
            separator(), homeRow, returnAllStatus, advancedButton, advancedPanel, consoleHelp]
        let controls = NSStackView(views: views)
        controls.orientation = .vertical; controls.alignment = .leading; controls.spacing = 12
        controls.detachesHiddenViews = true
        controls.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(controls)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            preview.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            preview.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            preview.trailingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: -16),
            sidebar.topAnchor.constraint(equalTo: preview.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
            sidebar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            sidebar.widthAnchor.constraint(equalToConstant: 288),
            canvas.widthAnchor.constraint(equalTo: preview.widthAnchor),
            canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 320),
            state.widthAnchor.constraint(equalTo: preview.widthAnchor),
            document.widthAnchor.constraint(equalTo: sidebar.contentView.widthAnchor),
            controls.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            controls.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18),
            controls.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
            controls.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -18),
            input.heightAnchor.constraint(equalToConstant: 30),
            input.widthAnchor.constraint(equalTo: keyboardPanel.widthAnchor),
            send.widthAnchor.constraint(equalTo: keyboardPanel.widthAnchor),
            tip.widthAnchor.constraint(equalTo: keyboardPanel.widthAnchor),
        ] + views.map { $0.widthAnchor.constraint(equalTo: controls.widthAnchor) }
          + advancedViews.map { $0.widthAnchor.constraint(equalTo: advancedPanel.widthAnchor) })
        canvas.onDraw = { [weak self] frame, at in self?.record(frame, at: at) }
        canvas.onZoom = { [weak self] scale in self?.zoomLabel.stringValue = "\(Int((scale * 100).rounded()))%" }
        canvas.toolTip = "触控板捏合或 +/− 放大，放大后拖动或双指滚动平移；双击还原。"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    #endif

    func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }
    @objc func shortcut(_ sender: NSButton) { client?.sendAction(UInt8(sender.tag)) }
    @objc func sendText() {
        guard !input.stringValue.isEmpty else { return }
        client?.sendText(input.stringValue)
        input.stringValue = ""
    }
    @objc func toggleKeyboard() {
        keyboardPanel.isHidden.toggle()
        keyboardButton.title = keyboardPanel.isHidden ? "显示文字输入" : "隐藏文字输入"
    }
    @objc func toggleAdvanced() {
        if !usesDemo { selectConsolePage(.tools); return }
        advancedPanel.isHidden.toggle()
        advancedButton.title = advancedPanel.isHidden ? "本机工具 ▸" : "本机工具 ▾"
    }
    @objc func togglePinnedSettings() {
        if !usesDemo { selectConsolePage(.pinned); return }
        pinnedPanel.isHidden.toggle()
        reloadPinnedSettings()
    }
    func reloadPinnedSettings() {
        let urls = appPreferences.pinnedURLs
        pinnedPanel.itemCount = urls.count
        pinnedCount.stringValue = "已固定 \(urls.count)/\(WorkspaceAppPreferences.maximumPinned) 个应用"
        if usesDemo { pinnedButton.title = "固定应用（\(urls.count)/\(WorkspaceAppPreferences.maximumPinned)） " + (pinnedPanel.isHidden ? "▸" : "▾") }
        for (index, button) in pinnedChoices.enumerated() {
            let url = urls.indices.contains(index) ? urls[index] : nil
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            button.title = name ?? "选择应用…"
            if !usesDemo {
                button.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                button.image?.size = NSSize(width: 24, height: 24)
            }
            button.toolTip = url?.path ?? "选择固定应用"
            button.isEnabled = index <= urls.count
            pinnedRemovers[index].isEnabled = url != nil
            pinnedHandles[index].applicationName = name ?? ""
            pinnedHandles[index].canDrag = url != nil && urls.count > 1
        }
        pinnedHelp.stringValue = "拖动左侧手柄排序。最多 \(WorkspaceAppPreferences.maximumPinned) 个固定＋\(WorkspaceAppPreferences.maximumRecent) 个最近；固定应用不会自动启动。"
    }
    func applyPinnedApplication(_ url: URL, at index: Int) throws {
        try appPreferences.set(url, at: index)
        reloadPinnedSettings()
        launcher.refreshApplications()
    }
    @objc func choosePinnedApplication(_ sender: NSButton) {
        let index = sender.tag
        let chooser = NSOpenPanel()
        chooser.title = "选择第 \(index + 1) 个固定应用"
        chooser.allowedContentTypes = [.applicationBundle]
        chooser.directoryURL = URL(fileURLWithPath: "/Applications")
        chooser.canChooseDirectories = false; chooser.allowsMultipleSelection = false
        chooser.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = chooser.url else { return }
            do { try self.applyPinnedApplication(url, at: index) }
            catch { self.pinnedHelp.stringValue = error.localizedDescription }
        }
    }
    @objc func removePinnedApplication(_ sender: NSButton) {
        appPreferences.remove(at: sender.tag)
        reloadPinnedSettings()
        launcher.refreshApplications()
    }

    @objc func expandLauncher() { launcher.expand() }
    @objc func changeRatio() {
        guard presets.indices.contains(ratio.indexOfSelectedItem) else { return }
        UserDefaults.standard.set(presets[ratio.indexOfSelectedItem].0, forKey: "workspacePreset")
        refreshDeviceProfileControl()
        if workspaceEnabled { restart() }
        else {
            configureWorkspaceLayout()
            previewWindowAspect = nil
            if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
        }
    }
    @objc func reconnect() {
        previewFailed = false
        if streamer != nil { connectClient() }
        else { reconcilePreview() }
    }
    @objc func zoomIn() { canvas.setZoom(canvas.zoomScale * 1.25) }
    @objc func zoomOut() { canvas.setZoom(canvas.zoomScale / 1.25) }
    @objc func resetZoom() { canvas.setZoom(1) }
    @objc func returnToMainScreen() { router.returnToMainDisplay() }

    func allowWorkspaceWindowAction() -> Bool {
        guard returnAllTask == nil else {
            launcher.showFeedback("正在送回窗口，请稍候")
            return false
        }
        return true
    }

    func switchPreviousWorkspaceApplication() {
        guard allowWorkspaceWindowAction() else { return }
        windowActions.switchToPreviousApplication()
    }

    @objc func restartOPPO() {
        guard workspace.isOnline, workspace.bounds == virtualBounds, oppoTask == nil, toDeskTask == nil else { return }
        let id = workspace.displayID
        let revision = workspace.revision
        oppoButton.isEnabled = false; toDeskButton?.isEnabled = false
        ratio.isEnabled = false
        oppoStatus.stringValue = "正在重启 OPPO 连接…"
        oppoStatus.isHidden = false
        oppoTask = Task { @MainActor in
            defer {
                oppoTask = nil
                ratio.isEnabled = true
                updateConnectionRecoveryReadiness()
            }
            do {
                try await OPPOConnection.restart()
                try Task.checkCancellation()
                guard workspace.isOnline, workspace.displayID == id, workspace.revision == revision else {
                    throw workspaceError("工作区已变化，请在 OPPO 互联重新选择工作区。")
                }
                oppoPreparedRevision = revision
                oppoStatus.stringValue = "后台已重启，请在 OPPO 互联重新选择工作区。"
                print("oppo restarted after workspace: id=\(id)")
            } catch {
                oppoPreparedRevision = nil
                oppoStatus.stringValue = "重启失败：\(error.localizedDescription)"
            }
        }
    }

    @objc func restartToDesk() {
        guard workspace.isOnline, workspace.bounds == virtualBounds, oppoTask == nil, toDeskTask == nil else { return }
        oppoButton.isEnabled = false; toDeskButton?.isEnabled = false; ratio.isEnabled = false
        toDeskStatus.stringValue = "请在 Mac 上完成管理员授权…"; toDeskStatus.isHidden = false
        toDeskTask = Task { @MainActor in
            defer {
                toDeskTask = nil; ratio.isEnabled = true; updateConnectionRecoveryReadiness()
            }
            do {
                try await ToDeskConnection.restart()
                try Task.checkCancellation()
                toDeskStatus.stringValue = "后台已重启，请在 ToDesk 重新连接并选择工作区。"
            } catch is CancellationError {
                toDeskStatus.stringValue = "已取消重启。"
            } catch {
                toDeskStatus.stringValue = "重启未完成：\(error.localizedDescription)"
            }
        }
    }

    func recoverAfterWake() {
        guard workspaceEnabled else { refreshWorkspaceStatus(); return }
        // If macOS dropped the display, recreate it without restarting OPPO.
        restart()
    }

    var workspaceSummary: String {
        !workspaceEnabled ? "○ 工作区已停用" : workspace.isOnline ? "● \(AppBranding.name) 工作区 · \(Int(workspace.bounds.width))×\(Int(workspace.bounds.height))" : "○ 工作区未就绪"
    }

    @objc func chooseOtherApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.openApplication(url) }
        }
    }
    @objc func controlDesktop() {
        guard workspace.isOnline else { return }
        desktopMode = true
        setDemoVisible(false)
        appLabel.stringValue = controlledApp.map { "当前：\($0.localizedName ?? "App")" } ?? "当前：虚拟桌面"
        router.configure(demo: false, pid: controlledApp?.processIdentifier, windowID: nil, bounds: virtualBounds)
        if usesDemo { state.stringValue = "桌面控制 · 可点击系统菜单；捏合或 +/− 放大" }
        else { refreshWorkspaceStatus() }
    }
    @objc func showDemo() {
        #if WORKSPACE_TESTING
        desktopMode = false; controlledApp = nil
        setDemoVisible(true)
        if let pid = demoPID {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            if let window = axWindow(pid: pid) { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        }
        configureInput()
        appLabel.stringValue = "当前：示例"
        state.stringValue = "示例模式 · 可点击、输入和测试快捷键"
        #endif
    }
    func setDemoVisible(_ visible: Bool) {
        #if WORKSPACE_TESTING
        guard usesDemo else { return }
        try? (visible ? "visible" : "hidden").write(to: infoURL.appendingPathExtension("visibility"), atomically: true, encoding: .utf8)
        #endif
    }
    func configureInput() {
        #if WORKSPACE_TESTING
        let demoWindowID = demoInfo?.windowID
        #else
        let demoWindowID: Int? = nil
        #endif
        router.configure(demo: !desktopMode,
            pid: desktopMode ? controlledApp?.processIdentifier : demoPID,
            windowID: desktopMode ? nil : demoWindowID, bounds: virtualBounds)
    }
    func openApplication(_ url: URL, document: URL? = nil) {
        guard allowWorkspaceWindowAction() else { return }
        guard workspace.isOnline, virtualBounds == workspace.bounds else { state.stringValue = "请等小屏准备完成。"; return }
        windowActions.rememberCurrent()
        launchTask?.cancel()
        let current = generation
        state.stringValue = "正在打开并移入小屏…"
        launcher.setStatus("正在打开 \(FileManager.default.displayName(atPath: url.path))…")
        launchTask = Task { @MainActor in
            do {
                let app: NSRunningApplication
                let existingWindow: AXUIElement?
                if let document {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    app = try await NSWorkspace.shared.open([document], withApplicationAt: url, configuration: configuration)
                    existingWindow = nil
                } else {
                    let opened = try await openWorkspaceApplication(at: url, on: virtualBounds)
                    app = opened.application
                    existingWindow = opened.window
                }
                try Task.checkCancellation()
                guard generation == current else { return }
                if let document {
                    var ready = false
                    for _ in 0..<30 {
                        try Task.checkCancellation()
                        if let window = axWindow(pid: app.processIdentifier),
                           (axValue(window, kAXTitleAttribute) as? String)?.contains(document.lastPathComponent) == true {
                            ready = true; break
                        }
                        try await Task.sleep(nanoseconds: 150_000_000)
                    }
                    guard ready else { throw desktopError("测试文档没有成为当前窗口") }
                }
                let placedWindow: AXUIElement
                if document == nil {
                    placedWindow = try await presentWorkspaceApplication(app, on: virtualBounds,
                        bottomInset: launcher.requiredApplicationBottomInset, preferredWindow: existingWindow, layoutMemory: layoutMemory)
                } else {
                    placedWindow = try await placeApplication(app, on: virtualBounds, preferredWindow: existingWindow, layoutMemory: layoutMemory)
                }
                controlledApp = app
                windowActions.remember(WorkspaceWindowTarget(application: app, window: placedWindow, displayID: workspace.displayID))
                if document == nil {
                    launcher.remember(url)
                    launcher.setStatus(workspacePlacementMessage(placedWindow, in: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset))
                }
                controlDesktop()
                try await streamer?.refreshDisplayCapture()
                print("desktop app: \(app.localizedName ?? "App") pid=\(app.processIdentifier) frame=\(String(describing: axFrame(placedWindow)))")
                #if WORKSPACE_TESTING
                if document != nil { await verifyRealApplication(window: placedWindow) }
                #endif
            } catch {
                guard generation == current, !Task.isCancelled else { return }
                state.stringValue = "打开 App 失败：\(error.localizedDescription)"
                launcher.setStatus(error.localizedDescription)
                if document == nil { launcher.expand() }
                print("desktop app failed: \(error.localizedDescription)")
                #if WORKSPACE_TESTING
                if document != nil { finishLaunchTest(passed: false, message: error.localizedDescription) }
                #endif
            }
        }
    }

    func fitCurrentWorkspaceWindow() {
        guard allowWorkspaceWindowAction() else { return }
        let target: WorkspaceWindowTarget
        do { target = try WorkspaceWindowTarget.capture(on: workspace.displayID) }
        catch {
            launcher.setStatus(error.localizedDescription)
            launcher.expand()
            return
        }
        let app = target.application
        launchTask?.cancel()
        let current = generation
        launchTask = Task { @MainActor in
            do {
                try target.validate()
                let placed = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                    preferredWindow: target.window, layoutMemory: layoutMemory, restoreLayout: false)
                guard generation == current else { return }
                controlledApp = app
                controlDesktop()
                launcher.setStatus(workspacePlacementMessage(placed, in: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset))
                launcher.collapse()
            } catch {
                guard generation == current else { return }
                launcher.setStatus(error.localizedDescription)
                launcher.expand()
            }
        }
    }

    func sendCurrentWorkspaceWindowHome() {
        guard allowWorkspaceWindowAction() else { return }
        let target: WorkspaceWindowTarget
        do { target = try WorkspaceWindowTarget.capture(on: workspace.displayID) }
        catch {
            launcher.setStatus(error.localizedDescription)
            launcher.expand()
            return
        }
        launchTask?.cancel()
        let current = generation
        launchTask = Task { @MainActor in
            do {
                try await target.sendToMainDisplay(layoutMemory: layoutMemory)
                guard generation == current, !Task.isCancelled else { return }
                if controlledApp?.processIdentifier == target.application.processIdentifier { controlledApp = nil }
                controlDesktop()
                launcher.setStatus("窗口已送回主屏")
                launcher.collapse()
            } catch {
                guard generation == current, !Task.isCancelled else { return }
                launcher.setStatus(error.localizedDescription)
                launcher.expand()
            }
        }
    }

    func zoomWorkspaceApplication(_ action: UInt8) {
        do {
            let target = try WorkspaceWindowTarget.capture(on: workspace.displayID)
            try target.validate()
            if !performAppZoomShortcut(action, targetPID: target.application.processIdentifier) {
                postAction(action, targetPID: target.application.processIdentifier)
            }
        } catch {
            launcher.setStatus(error.localizedDescription)
            launcher.expand()
        }
    }

    func moveCurrentApplication() {
        guard allowWorkspaceWindowAction() else { return }
        guard workspace.isOnline, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(), app.activationPolicy == .regular,
              app.bundleIdentifier != "com.kozono.loupe.host", app.bundleIdentifier != "com.kozono.loupe.demo",
              let selected = axApplicationWindow(pid: app.processIdentifier) else {
            launcher.setStatus("请先点一下要移入的 App，再点应用栏里的“移入当前 App”")
            return
        }
        launchTask?.cancel()
        let current = generation
        launchTask = Task { @MainActor in
            do {
                let placed = try await presentWorkspaceApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                    preferredWindow: selected, layoutMemory: layoutMemory)
                try Task.checkCancellation()
                guard generation == current else { return }
                controlledApp = app
                controlDesktop()
                if let url = app.bundleURL { launcher.remember(url) }
                launcher.setStatus(workspacePlacementMessage(placed, in: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset))
                launcher.collapse()
            } catch {
                guard generation == current else { return }
                launcher.setStatus(error.localizedDescription)
                launcher.expand()
            }
        }
    }

    func performWorkspaceWindowOperation(_ operation: WorkspaceWindowOperation, target: WorkspaceWindowTarget? = nil) {
        guard allowWorkspaceWindowAction() else { return }
        windowActions.perform(operation, target: target)
    }

    func prepareWorkspaceQuit() -> WorkspaceQuitAction? {
        guard allowWorkspaceWindowAction() else { return nil }
        do {
            let target = try WorkspaceWindowTarget.capture(on: workspace.displayID)
            return WorkspaceQuitAction(applicationName: target.application.localizedName ?? "App") { [weak self] in
                self?.performWorkspaceWindowOperation(.quit, target: target)
            }
        } catch {
            launcher.setStatus(error.localizedDescription)
            return nil
        }
    }

    func restart() {
        let layoutWindows = layoutMemory.managedWorkspaceWindows()
        stopSession()
        pendingLayoutWindows = layoutWindows
        isPreparingWorkspace = true
        oppoButton.isEnabled = false
        if oppoTask == nil { oppoStatus.isHidden = true }
        generation = UUID()
        let current = generation
        state.stringValue = "正在准备 \(presets[ratio.indexOfSelectedItem].0) 工作区…"
        updateConnectionRecoveryReadiness()
        let landscape = presets[ratio.indexOfSelectedItem].1 > presets[ratio.indexOfSelectedItem].2
        if selfTest || workspaceTest || CommandLine.arguments.contains("--app-test"),
           let screen = NSScreen.screens.first {
            let width: CGFloat = min(landscape ? 1180 : 900, screen.visibleFrame.width - 80)
            let height: CGFloat = min(landscape ? 760 : 900, screen.visibleFrame.height - 60)
            window.setContentSize(NSSize(width: width, height: height))
            window.center()
        }
        canvas.clear(resetZoom: usesDemo)
        #if WORKSPACE_TESTING
        savedFirstFrame = false
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.generation == current else { return }
            self.startSession(generation: current)
        }
    }

    func startSession(generation: UUID) {
        let preset = presets[ratio.indexOfSelectedItem]
        startTask = Task { @MainActor [self] in
            do {
                try await workspace.prepare(width: preset.1, height: preset.2)
                guard self.generation == generation else { return }
                virtualBounds = workspace.bounds
                configureWorkspaceLayout()
                await restoreManagedWorkspaceWindows(generation: generation)
                guard self.generation == generation else { return }
                if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
                isPreparingWorkspace = false
                refreshWorkspaceStatus()
                if !selfTest, !workspaceTest, !CommandLine.arguments.contains("--app-test") {
                    launcher.show(on: workspace.displayID)
                }
                updateConnectionRecoveryReadiness()
                startTask = nil
                isPreparingWorkspace = false
                previewFailed = false
                if usesDemo {
                    #if WORKSPACE_TESTING
                    try launchDemo()
                    #endif
                    startPolling()
                } else {
                    configureInput()
                }
                reconcilePreview()
        #if WORKSPACE_TESTING
                if !previewAspectTestStarted, let output = desktopArgument("--preview-aspect-test-output") {
                    previewAspectTestStarted = true
                    Task { @MainActor in await runPreviewAspectTest(output: URL(fileURLWithPath: output)) }
                }
                if !layoutTestStarted, let output = desktopArgument("--layout-test-output") {
                    layoutTestStarted = true
                    Task { @MainActor in await runLayoutMemoryTest(output: URL(fileURLWithPath: output)) }
                }
                if !lifecycleTestStarted, let output = desktopArgument("--lifecycle-test-output") {
                    lifecycleTestStarted = true
                    Task { @MainActor in await runWorkspaceLifecycleTest(output: URL(fileURLWithPath: output)) }
                }
                if !returnTestStarted, let output = desktopArgument("--return-test-output") {
                    returnTestStarted = true
                    Task { @MainActor in await runReturnAllConsoleTest(output: URL(fileURLWithPath: output)) }
                }
                if let output = desktopArgument("--pinned-test-output") {
                    Task { @MainActor in await runPinnedConsoleTest(output: URL(fileURLWithPath: output)) }
                }
                if !previewTestStarted, let output = desktopArgument("--preview-test-output") {
                    previewTestStarted = true
                    Task { @MainActor in await runPreviewLifecycleTest(output: URL(fileURLWithPath: output)) }
                }
        #endif

            } catch {
                guard self.generation == generation else { return }
                startTask = nil
                print("desktop start failed: \(error.localizedDescription)")
                isPreparingWorkspace = false
                state.stringValue = "准备失败：\(error.localizedDescription)"
                updateConnectionRecoveryReadiness()
            }
        }
    }

    @objc func togglePower() {
        previewEnabled = powerSwitch.state == .off
        UserDefaults.standard.set(previewEnabled, forKey: "localPreviewEnabled")
        previewFailed = false
        reconcilePreview()
    }

    @objc func changePreviewRate() {
        previewFPS = frameRate.indexOfSelectedItem == 1 ? 30 : 10
        UserDefaults.standard.set(previewFPS, forKey: "localPreviewFPS")
        previewFailed = false
        if streamer != nil || previewTask != nil { pausePreview() }
        reconcilePreview()
    }

    func startPolling() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(timeInterval: 1.0 / Double(usesDemo ? 60 : previewFPS),
            target: self, selector: #selector(poll), userInfo: nil, repeats: true)
    }

    func pausePreview() {
        previewRevision = UUID()
        previewTask?.cancel()
        timer?.invalidate(); timer = nil
        client?.stop(); client = nil; canvas.client = nil
        server?.stop(); server = nil
        let previous = streamer
        streamer = nil; activePreviewFPS = 0
        canvas.clear(resetZoom: usesDemo)
        metrics.stringValue = "预览已暂停"
        if let previous {
            // Wait for capture to stop before reusing the TCP port or starting a
            // replacement. A pending start cleans up its own local resources.
            previewTask = Task { @MainActor in
                await previous.stopCapture()
                previewTask = nil
                reconcilePreview()
            }
        }
    }

    func reconcilePreview() {
        powerSwitch.state = previewEnabled ? .off : .on
        frameRate.isEnabled = previewEnabled
        guard shouldPreview else {
            if streamer != nil || previewTask != nil || timer != nil { pausePreview() }
            if !workspace.isOnline {
                canvas.placeholder = workspaceEnabled ? "正在准备工作区…" : "工作区已停用"
                previewStatus.stringValue = workspaceEnabled ? "等待工作区就绪" : "工作区停用，本机预览已停止"
            } else if isDisablingWorkspace {
                canvas.placeholder = "正在停用工作区…"
                previewStatus.stringValue = "本机预览已暂停"
            } else if previewFailed {
                canvas.placeholder = "本机预览未启动，手机照常使用"
            } else {
                canvas.placeholder = previewEnabled ? "控制台预览已暂停" : "节能模式已开启，手机照常使用"
                previewStatus.stringValue = previewEnabled ? "本机预览已暂停，工作区继续运行" : "节能模式：仅暂停本机预览"
            }
            return
        }
        guard streamer == nil, previewTask == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            previewFailed = true
            previewStatus.stringValue = "本机预览需要屏幕录制权限；手机照常使用。"
            canvas.placeholder = "本机预览未启动，手机照常使用"
            return
        }
        let revision = previewRevision
        let displayID = workspace.displayID
        let fps = usesDemo ? 30 : previewFPS
        previewStatus.stringValue = "正在启动本机预览…"
        canvas.placeholder = "正在启动本机预览…"
        previewTask = Task { @MainActor [self] in
            let newServer = TCPServer(port: port, bindAddress: "127.0.0.1")
            let newStreamer = Streamer()
            newStreamer.configure(bitrate: fps == 30 ? 4_000_000 : 1_500_000, fps: fps,
                captureScale: 1, workspaceDisplayID: displayID)
            newStreamer.localInputHandler = { [router] kind, data in router.handle(kind, data) }
            newStreamer.attach(server: newServer)
            do {
                try Task.checkCancellation()
                try newServer.start()
                try await newStreamer.start()
                try Task.checkCancellation()
                guard previewRevision == revision, workspace.displayID == displayID, shouldPreview else {
                    throw CancellationError()
                }
                server = newServer; streamer = newStreamer; activePreviewFPS = fps
                newStreamer.onCaptureStopped = { [weak self, weak newStreamer] message in
                    DispatchQueue.main.async {
                        guard let self, self.streamer === newStreamer else { return }
                        self.previewFailed = true
                        self.pausePreview()
                        self.previewStatus.stringValue = "预览中断：\(message)；点重连预览恢复。"
                    }
                }
                startPolling()
                connectClient()
            } catch {
                newServer.stop()
                await newStreamer.stopCapture()
                if previewRevision == revision, !(error is CancellationError) {
                    previewFailed = true
                    previewStatus.stringValue = "预览未启动：\(error.localizedDescription)；手机照常使用。"
                    canvas.placeholder = "本机预览未启动，手机照常使用"
                }
            }
            previewTask = nil
            // Changes made while SCStream was awaiting start/stop are applied
            // only after that operation has finished.
            if previewRevision != revision { reconcilePreview() }
        }
    }

    /// Enables manual recovery when the workspace is ready; this does not
    /// measure remote connection status or require a restart for normal use.
    func updateConnectionRecoveryReadiness() {
        returnAllButton?.isEnabled = workspace.isOnline && workspace.bounds == virtualBounds && returnAllTask == nil
        oppoButton.isEnabled = workspace.isOnline && workspace.bounds == virtualBounds && oppoTask == nil && toDeskTask == nil && returnAllTask == nil
        toDeskButton?.isEnabled = workspace.isOnline && workspace.bounds == virtualBounds
            && oppoTask == nil && toDeskTask == nil && returnAllTask == nil && FileManager.default.fileExists(atPath: ToDeskConnection.application.path)
        if let revision = oppoPreparedRevision, revision != workspace.revision {
            oppoPreparedRevision = nil
            if oppoTask == nil { oppoStatus.isHidden = true }
        }
        updateWorkspaceControls()
    }

    func connectClient() {
        guard let streamer, !usesDemo || demoPID != nil else { return }
        client?.stop()
        let client = DesktopClient()
        client.onStatus = { [weak self, weak client] message in
            guard let self, self.client === client else { return }
            self.previewStatus.stringValue = message
        }
        self.client = client
        canvas.client = client
        streamer.localInputTargetPID = demoPID
        #if WORKSPACE_TESTING
        streamer.localInputTargetWindowID = demoInfo?.windowID
        #endif
        configureInput()
        rendered = 0; measuredSamples = 0; sums = [Double](repeating: 0, count: 5)
        lastDecoded = 0; lastStats = Date().timeIntervalSince1970
        client.start(port: port)
        let previewHost = previewWindowClosed ? window : previewWindow
        if previewHost?.isVisible == true {
            previewHost?.makeKeyAndOrderFront(nil)
            if !desktopMode { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    @objc func poll() {
        #if WORKSPACE_TESTING
        if usesDemo, let data = try? Data(contentsOf: infoURL), let info = try? JSONDecoder().decode(DesktopDemoInfo.self, from: data), info.session == demoSession {
            demoInfo = info
            if demoPID == nil {
                demoPID = info.pid
                let current = generation
                Task { @MainActor in
                    guard generation == current else { return }
                    do { try await streamer?.refreshDisplayCapture(requiredWindowID: CGWindowID(info.windowID)) }
                    catch { previewStatus.stringValue = "刷新显示捕获失败：\(error.localizedDescription)" }
                    guard generation == current else { return }
                    connectClient()
                    if desktopMode {
                        if !initialAppOpened, let path = desktopArgument("--open-app") {
                            initialAppOpened = true; openApplication(URL(fileURLWithPath: path))
                        } else if let url = controlledApp?.bundleURL { openApplication(url) }
                        else { controlDesktop() }
                    }
                }
            }
        }
        #endif
        if let frame = client?.takeLatest() { canvas.display(frame) }
        #if WORKSPACE_TESTING
        if selfTest { runSelfTest() }
        if workspaceTest { runWorkspaceTest() }
        if CommandLine.arguments.contains("--app-test"), !selfTest, !launchTestStarted,
           demoPID != nil, canvas.videoFrame != nil { beginLaunchTest() }
        #endif
    }

    func record(_ frame: DesktopFrame, at: Double) {
        guard frame.decoded != lastDecoded else { return }
        lastDecoded = frame.decoded
        lastFrameAt = at
        rendered += 1
        if let captured = frame.captured, let started = frame.encodeStarted {
            let values = [(at - captured) * 1000, (frame.encoded - started) * 1000,
                (frame.received - frame.encoded) * 1000, (frame.decoded - frame.received) * 1000, (at - frame.decoded) * 1000]
            if values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 10000 }) {
                measuredSamples += 1
                for i in values.indices { sums[i] += values[i] }
            }
        }
        let elapsed = at - lastStats
        if elapsed >= 2, measuredSamples > 0 {
            let average = sums.map { $0 / Double(measuredSamples) }
            metrics.stringValue = String(format: "捕获→绘制 %.1f ms  ·  %.1f fps\n编码 %.1f · 传输 %.1f · 解码 %.1f · 待绘制 %.1f ms\n本机测试，不含显示器扫描和手机网络。",
                average[0], Double(rendered) / elapsed, average[1], average[2], average[3], average[4])
            print("desktop stats: " + metrics.stringValue.replacingOccurrences(of: "\n", with: " | "))
            #if WORKSPACE_TESTING
            if selfTest { testMeasurements.append(["captureToDrawMs": average[0], "encodeMs": average[1],
                "transportMs": average[2], "decodeMs": average[3], "drawWaitMs": average[4], "fps": Double(rendered) / elapsed]) }
            #endif
            rendered = 0; measuredSamples = 0; sums = [Double](repeating: 0, count: 5); lastStats = at
        }
    }

    func stopSession() {
        saveLocalWindowGeometry()
        layoutMemory.captureWorkspaceLayouts()
        layoutMemory.context = nil
        isPreparingWorkspace = false
        isDisablingWorkspace = false
        shortcutRunner.cancel()
        launcher.hide()
        generation = UUID()
        returnAllTask?.cancel(); returnAllTask = nil
        returnAllButton?.title = "全部送回主屏"
        returnAllButton?.isEnabled = false
        returnAllStatus.isHidden = true
        launchTask?.cancel(); launchTask = nil
        startTask?.cancel(); startTask = nil
        virtualBounds = .zero
        pausePreview()
        #if WORKSPACE_TESTING
        if let pid = demoPID { kill(pid, SIGTERM) }
        else if let data = try? Data(contentsOf: infoURL), let info = try? JSONDecoder().decode(DesktopDemoInfo.self, from: data), info.session == demoSession {
            kill(info.pid, SIGTERM)
        }
        demoPID = nil; demoInfo = nil
        try? FileManager.default.removeItem(at: infoURL)
        #endif
    }
    func stop() {
        consoleClosed = true
        previewWindow?.close()
        shortcutSettings.cancelEditing()
        windowActions.stop()
        launcher.stop()
        timer?.invalidate(); timer = nil
        oppoTask?.cancel(); oppoTask = nil
        toDeskTask?.cancel(); toDeskTask = nil
        stopSession()
        workspace.stop()
        WorkspacePreferenceDomain.cleanUp()
    }
    func windowDidMiniaturize(_ notification: Notification) { reconcilePreview() }
    func windowDidDeminiaturize(_ notification: Notification) { reconcilePreview() }
    func windowDidMove(_ notification: Notification) { saveLocalWindowGeometry() }
    func windowDidResize(_ notification: Notification) { saveLocalWindowGeometry() }
    @objc func applicationVisibilityChanged(_ notification: Notification) { reconcilePreview() }
    func windowWillClose(_ notification: Notification) {
        saveLocalWindowGeometry()
        if let closing = notification.object as? NSWindow, closing === previewWindow {
            previewWindowClosed = true
            attachPreviewSurface(to: consolePreviewMount)
            previewDetachedMessage?.isHidden = true
            previewWindowButton?.title = "独立窗口"
            reconcilePreview()
            return
        }
        consoleClosed = true
        reconcilePreview()
        print("workspace window closed; keeping display id=\(workspace.displayID)")
    }
}
