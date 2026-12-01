import AppKit

@MainActor
extension WorkspaceController {
    func buildPreviewPage(in root: NSView) {
        let title = consoleLabel("本机预览", size: 24, weight: .semibold)
        let detail = consoleLabel("在电脑上查看并操作工作区", size: 14, secondary: true)
        previewWindowButton = consoleAction("独立窗口", action: #selector(showPreviewWindow))
        previewWindowButton?.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-preview-window")
        let heading = consoleRow([detail, NSView(), previewWindowButton!])
        let page = NSView(frame: NSRect(x: 221, y: 24, width: root.bounds.width - 245, height: root.bounds.height - 52))
        page.autoresizingMask = [.width, .height]; root.addSubview(page)
        for view in [title, heading, consolePreviewMount] {
            view.translatesAutoresizingMaskIntoConstraints = false; page.addSubview(view)
        }
        consolePreviewPage = page; consolePageViews[.preview] = page
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: page.topAnchor),
            heading.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            consolePreviewMount.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 18),
            consolePreviewMount.bottomAnchor.constraint(equalTo: page.bottomAnchor)
        ] + [title, heading, consolePreviewMount].flatMap { [
            $0.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            $0.trailingAnchor.constraint(equalTo: page.trailingAnchor)
        ] })

        powerSwitch.font = .systemFont(ofSize: 15); powerSwitch.state = previewEnabled ? .off : .on
        powerSwitch.target = self; powerSwitch.action = #selector(togglePower)
        powerSwitch.identifier = NSUserInterfaceItemIdentifier("loupe-power")
        powerSwitch.toolTip = "暂停本机预览的采集和编解码，手机照常使用。"
        frameRate.addItems(withTitles: ["10 fps（节能）", "30 fps（流畅）"])
        frameRate.selectItem(at: previewFPS == 30 ? 1 : 0); frameRate.isEnabled = previewEnabled
        frameRate.target = self; frameRate.action = #selector(changePreviewRate)
        frameRate.identifier = NSUserInterfaceItemIdentifier("loupe-preview-fps")
        let controls = consoleRow([powerSwitch, NSView(), frameRate])
        controls.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let zoom = consoleRow([consoleAction("−", action: #selector(zoomOut)), zoomLabel,
            consoleAction("+", action: #selector(zoomIn)), consoleAction("还原", action: #selector(resetZoom)), NSView()])
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        let help = previewStatus
        help.font = .systemFont(ofSize: 14); help.textColor = .secondaryLabelColor
        help.maximumNumberOfLines = 2
        help.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-preview-status")
        canvas.toolTip = "点按操作 · 双指缩放 · 放大后拖动画面"
        canvas.wantsLayer = true; canvas.layer?.cornerRadius = 10; canvas.layer?.masksToBounds = true
        canvas.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-preview-canvas")
        let surface = NSView(); previewSurface = surface
        for view in [controls, canvas, zoom, help] {
            view.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(view)
        }
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: surface.topAnchor),
            canvas.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 10),
            canvas.bottomAnchor.constraint(equalTo: zoom.topAnchor, constant: -10),
            zoom.bottomAnchor.constraint(equalTo: help.topAnchor, constant: -10),
            help.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            help.heightAnchor.constraint(equalToConstant: 36),
            canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 180)
        ] + [controls, canvas, zoom, help].flatMap { [
            $0.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            $0.trailingAnchor.constraint(equalTo: surface.trailingAnchor)
        ] })
        let message = consoleStack([consoleLabel("预览已在独立窗口中打开", size: 16),
            consoleHelp("可调整窗口大小。关闭独立窗口后，预览回到这里。"),
            consoleAction("收回控制台", action: #selector(returnPreviewToConsole))])
        message.translatesAutoresizingMaskIntoConstraints = false
        consolePreviewMount.addSubview(message); previewDetachedMessage = message; message.isHidden = true
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: consolePreviewMount.leadingAnchor, constant: 20),
            message.trailingAnchor.constraint(equalTo: consolePreviewMount.trailingAnchor, constant: -20),
            message.centerYAnchor.constraint(equalTo: consolePreviewMount.centerYAnchor)
        ])
        attachPreviewSurface(to: consolePreviewMount)
    }

    /// Move the same canvas and controls so opening another window never starts
    /// a second capture, decoder or input connection.
    func attachPreviewSurface(to host: NSView, inset: CGFloat = 0) {
        guard let surface = previewSurface else { return }
        NSLayoutConstraint.deactivate(previewSurfaceConstraints)
        surface.removeFromSuperview(); surface.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(surface)
        previewSurfaceConstraints = [
            surface.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: inset),
            surface.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -inset),
            surface.topAnchor.constraint(equalTo: host.topAnchor, constant: inset),
            surface.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -inset)
        ]
        NSLayoutConstraint.activate(previewSurfaceConstraints)
        host.layoutSubtreeIfNeeded(); canvas.needsDisplay = true
    }

    @objc func showPreviewWindow() {
        if previewWindow == nil {
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
            }) ?? NSScreen.screens.first!
            let height: CGFloat = 600, width: CGFloat = 480
            let created = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX - width / 2,
                y: screen.visibleFrame.midY - height / 2, width: width, height: height),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            created.title = AppBranding.name + " · 本机预览"
            created.isReleasedWhenClosed = false; created.delegate = self
            created.contentMinSize = NSSize(width: 360, height: 360)
            created.backgroundColor = .windowBackgroundColor
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            previewWindow = created
        }
        guard let previewWindow, let host = previewWindow.contentView else { return }
        previewWindowClosed = false; previewFailed = false
        attachPreviewSurface(to: host, inset: 16)
        adaptPreviewWindowToWorkspace()
        previewDetachedMessage?.isHidden = false; previewWindowButton?.title = "显示独立窗口"
        if previewWindow.isMiniaturized { previewWindow.deminiaturize(nil) }
        previewWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        saveLocalWindowGeometry()
        reconcilePreview()
    }

    func adaptPreviewWindowToWorkspace() {
        guard let previewWindow, let host = previewWindow.contentView else { return }
        let preset = presets[ratio.indexOfSelectedItem]
        let source = workspace.isOnline ? workspace.bounds.size : CGSize(width: preset.1, height: preset.2)
        guard source.width > 0, source.height > 0 else { return }
        let aspect = source.width / source.height
        let key = layoutMemory.context?.key ?? workspaceLayoutKey
        if let previous = previewWindowAspect, abs(previous - aspect) < 0.0001, previewWindowLayoutKey == key { return }
        let main = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID() }
        let currentScreen = previewWindow.screen.flatMap { screen -> NSScreen? in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return id == workspace.displayID ? nil : screen
        }
        guard let screen = currentScreen ?? main ?? NSScreen.screens.first else { return }
        isRestoringWindowGeometry = true
        defer { isRestoringWindowGeometry = false }
        if localWindowMemory.restore(previewWindow, key: "workspacePreviewFrame:\(key)", screen: screen) {
            previewWindowAspect = aspect; previewWindowLayoutKey = key
            host.layoutSubtreeIfNeeded(); canvas.needsDisplay = true
            return
        }
        host.layoutSubtreeIfNeeded()
        let titleHeight = previewWindow.frame.height - host.bounds.height
        let maximum = CGSize(width: min(1180, screen.visibleFrame.width - 80),
            height: min(960, screen.visibleFrame.height - 60 - titleHeight))
        let chrome = max(138, (previewSurface?.bounds.height ?? 0) - canvas.bounds.height) + 32
        guard maximum.width >= 360, maximum.height >= 360 else { return }
        let scale = min((maximum.width - 32) / source.width, (maximum.height - chrome) / source.height)
        guard scale > 0 else { return }
        let size = NSSize(width: max(360, (source.width * scale + 32).rounded()),
            height: max(360, (source.height * scale + chrome).rounded()))
        let oldCenter = NSPoint(x: previewWindow.frame.midX, y: previewWindow.frame.midY)
        previewWindow.setContentSize(size)
        let frame = previewWindow.frame, available = screen.visibleFrame
        let origin = NSPoint(x: min(available.maxX - frame.width, max(available.minX, oldCenter.x - frame.width / 2)),
            y: min(available.maxY - frame.height, max(available.minY, oldCenter.y - frame.height / 2)))
        previewWindow.setFrameOrigin(origin)
        previewWindowAspect = aspect
        previewWindowLayoutKey = key
        host.layoutSubtreeIfNeeded(); canvas.needsDisplay = true
    }

    @objc func returnPreviewToConsole() {
        previewWindow?.close()
        selectConsolePage(.preview); show()
    }
}
