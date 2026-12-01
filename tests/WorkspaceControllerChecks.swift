import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
extension WorkspaceController {
    func captureConsoleWindow(_ target: NSWindow, to file: URL) async -> Bool {
        target.contentView?.layoutSubtreeIfNeeded(); target.displayIfNeeded()
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let captured = content.windows.first(where: { Int($0.windowID) == target.windowNumber && $0.owningApplication?.processID == getpid() }) else { return false }
        let filter = SCContentFilter(desktopIndependentWindow: captured)
        let config = SCStreamConfiguration()
        config.width = Int(captured.frame.width * CGFloat(filter.pointPixelScale))
        config.height = Int(captured.frame.height * CGFloat(filter.pointPixelScale)); config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: file); return true } catch { return false }
    }

    func verifyLargePreview(fixture: NSRunningApplication?, output: URL) async -> [String: Bool] {
        var checks: [String: Bool] = [:]
        let directory = output.deletingLastPathComponent().appendingPathComponent("large-preview")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 { if condition() { return true }; await pause(50) }; return condition()
        }
        let savedCursor = CGEvent(source: nil)?.location ?? .zero
        defer { CGWarpMouseCursorPosition(savedCursor) }
        func fixtureState() -> [String: Any] {
            (try? Data(contentsOf: output.deletingLastPathComponent().appendingPathComponent("preview-fixture.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        func find(_ element: AXUIElement, title: String, depth: Int = 0) -> AXUIElement? {
            guard depth < 15 else { return nil }
            if [axValue(element, kAXTitleAttribute) as? String, axValue(element, kAXDescriptionAttribute) as? String].contains(title) { return element }
            for child in (axValue(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                if let match = find(child, title: title, depth: depth + 1) { return match }
            }; return nil
        }
        func click(_ element: AXUIElement) -> Bool {
            guard let target = axFrame(element), let frame = canvas.videoFrame, let host = canvas.window else { return false }
            resetZoom(); canvas.displayIfNeeded()
            let w = CGFloat(CVPixelBufferGetWidth(frame.pixels)), h = CGFloat(CVPixelBufferGetHeight(frame.pixels))
            let scale = min(canvas.bounds.width / w, canvas.bounds.height / h)
            let point = NSPoint(x: (canvas.bounds.width - w * scale) / 2 + (target.midX - virtualBounds.minX) / virtualBounds.width * w * scale,
                y: (canvas.bounds.height - h * scale) / 2 + (target.midY - virtualBounds.minY) / virtualBounds.height * h * scale)
            guard canvas.bounds.contains(point) else { return false }
            host.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            let location = canvas.convert(point, to: nil)
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: 0.05,
                windowNumber: host.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return false }
            canvas.mouseDown(with: down); canvas.mouseUp(with: up); return true
        }
        let button = fixture.flatMap { axWindow(pid: $0.processIdentifier) }.flatMap { find($0, title: "Preview click") }
        let input = fixture.flatMap { axWindow(pid: $0.processIdentifier) }.flatMap { find($0, title: "Preview input") }
        checks["consolePreviewUsesAvailableHeight"] = canvas.bounds.height > 400
        let originalHeight = canvas.bounds.height
        let consoleSize = window.frame.size
        var geometry: [String: Any] = ["initialWindow": NSStringFromRect(window.frame), "initialCanvas": NSStringFromRect(canvas.frame), "initialPage": NSStringFromRect(consolePreviewPage!.frame)]
        window.setContentSize(NSSize(width: 920, height: 560)); window.contentView?.layoutSubtreeIfNeeded()
        geometry["smallWindow"] = NSStringFromRect(window.frame); geometry["smallCanvas"] = NSStringFromRect(canvas.frame)
        checks["previewResizesWithConsole"] = canvas.bounds.height < originalHeight && canvas.bounds.height > 270
        window.setFrame(NSRect(origin: window.frame.origin, size: consoleSize), display: true)
        let consoleClick = button.map(click) == true
        checks["consoleCanvasClickReachesFixture"] = await wait { consoleClick && fixtureState()["previewClicks"] as? Int == 1 }
        checks["consoleLivePreviewCaptured"] = await captureConsoleWindow(window, to: directory.appendingPathComponent("console-live.png"))
        let originalCapture = streamer
        previewWindowButton?.performClick(nil)
        checks["detachedPreviewReusesCaptureAndCanvas"] = streamer === originalCapture && canvas.window === previewWindow && !previewWindowClosed
        guard let detached = previewWindow else { checks["detachedWindowExists"] = false; return checks }
        detached.contentView?.layoutSubtreeIfNeeded()
        geometry["detachedWindow"] = NSStringFromRect(detached.frame); geometry["detachedCanvas"] = NSStringFromRect(canvas.frame)
        if let data = try? JSONSerialization.data(withJSONObject: geometry, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: directory.appendingPathComponent("geometry.json")) }
        checks["detachedPreviewIsLarger"] = canvas.bounds.height > originalHeight
        let size = detached.frame.size
        detached.setContentSize(NSSize(width: 680, height: 700)); detached.contentView?.layoutSubtreeIfNeeded()
        checks["detachedPreviewResizes"] = canvas.bounds.width > 600 && canvas.bounds.height > 500
        detached.setFrame(NSRect(origin: detached.frame.origin, size: size), display: true)
        let detachedClick = button.map(click) == true
        checks["detachedCanvasClickReachesFixture"] = await wait { detachedClick && fixtureState()["previewClicks"] as? Int == 2 }
        checks["detachedInputClick"] = input.map(click) == true
        await pause(250)
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: detached.windowNumber, context: nil, characters: "Preview输入🙂", charactersIgnoringModifiers: "Preview输入🙂", isARepeat: false, keyCode: 0) {
            canvas.keyDown(with: event)
        }
        checks["detachedCanvasKeyboardReachesFixture"] = await wait { fixtureState()["previewText"] as? String == "Preview输入🙂" }
        zoomIn(); checks["detachedZoomWorks"] = canvas.zoomScale > 1 && zoomLabel.stringValue == "125%"
        resetZoom(); checks["detachedZoomResets"] = canvas.zoomScale == 1 && zoomLabel.stringValue == "100%"
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            detached.appearance = NSAppearance(named: appearance)
            checks["detached\(name)Captured"] = await captureConsoleWindow(detached, to: directory.appendingPathComponent("detached-\(name).png"))
        }
        detached.appearance = nil
        consoleNavigation[.pinned]?.performClick(nil)
        checks["settingsNavigationKeepsDetachedCapture"] = streamer === originalCapture && previewIsVisible
        window.miniaturize(nil); await pause(200)
        checks["consoleMinimizationKeepsDetachedCapture"] = streamer === originalCapture
        window.deminiaturize(nil)
        _ = await wait { !window.isMiniaturized && window.isVisible }
        await pause(250)
        window.performClose(nil)
        checks["consoleCloseKeepsDetachedCapture"] = await wait { streamer === originalCapture && !window.isVisible }
        detached.miniaturize(nil)
        checks["detachedMinimizationStopsResources"] = await wait { streamer == nil && client == nil && timer == nil && previewTask == nil }
        detached.deminiaturize(nil)
        checks["detachedRestoreResumesCapture"] = await wait { streamer != nil && canvas.videoFrame != nil }
        NSApp.hide(nil)
        checks["hidingAppStopsDetachedCapture"] = await wait { NSApp.isHidden && streamer == nil && timer == nil && previewTask == nil }
        NSApp.unhide(nil)
        checks["unhidingAppResumesDetachedCapture"] = await wait { !NSApp.isHidden && streamer != nil && canvas.videoFrame != nil }
        detached.performClose(nil)
        checks["closingAllPreviewHostsStopsResources"] = await wait { streamer == nil && client == nil && timer == nil && previewTask == nil }
        checks["closingDetachedReturnsCanvasToConsole"] = previewWindowClosed && canvas.window === window
        show(); await pause(150)
        checks["reopeningSettingsDoesNotCapture"] = streamer == nil && consolePage == .pinned
        consoleNavigation[.preview]?.performClick(nil)
        checks["returningToConsolePreviewResumesCapture"] = await wait { streamer != nil && canvas.videoFrame != nil }
        let resumed = streamer
        previewWindowButton?.performClick(nil)
        checks["reopeningDetachedUsesSameWindow"] = previewWindow === detached && streamer === resumed
        returnPreviewToConsole()
        checks["returnButtonKeepsSingleCapture"] = streamer === resumed && canvas.window === window && consolePage == .preview && previewDetachedMessage?.isHidden == true
        return checks
    }

    func beginLaunchTest() {
        launchTestStarted = true
        let document = cache.appendingPathComponent("Loupe-\(cache.lastPathComponent).txt")
        do {
            try "Loupe real app test\n".write(to: document, atomically: true, encoding: .utf8)
            openApplication(URL(fileURLWithPath: "/System/Applications/TextEdit.app"), document: document)
        } catch { finishLaunchTest(passed: false, message: error.localizedDescription) }
    }
    func verifyRealApplication(window: AXUIElement) async {
        guard let editor = axDescendant(window, role: kAXTextAreaRole), let frame = axFrame(editor) else {
            finishLaunchTest(passed: false, message: "文本编辑输入区不可访问")
            return
        }
        let x = max(0, min(Int(virtualBounds.width) - 1, Int(frame.midX - virtualBounds.minX)))
        let y = max(0, min(Int(virtualBounds.height) - 1, Int(frame.midY - virtualBounds.minY)))
        client?.sendPointer(x: x, y: y, click: true)
        try? await Task.sleep(nanoseconds: 350_000_000)
        client?.sendText("真实 App 中文🙂")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let text = axValue(editor, kAXValueAttribute) as? String ?? ""
        let placed = axFrame(window).map { virtualBounds.insetBy(dx: -8, dy: -8).contains($0) } ?? false
        canvas.saveImage(to: cache.appendingPathComponent("real-app.png"))
        canvas.setZoom(2)
        try? await Task.sleep(nanoseconds: 200_000_000)
        canvas.saveViewport(to: cache.appendingPathComponent("real-app-zoom.png"))
        canvas.setZoom(1)
        client?.sendPointer(x: 80, y: 12, click: true)
        try? await Task.sleep(nanoseconds: 700_000_000)
        canvas.saveImage(to: cache.appendingPathComponent("real-app-menu.png"))
        postKey(53)
        try? await Task.sleep(nanoseconds: 150_000_000)
        finishLaunchTest(passed: placed && text.contains("真实 App 中文🙂"), message: text)
        await saveWindowRendering()
    }
    func finishLaunchTest(passed: Bool, message: String) {
        let result: [String: Any] = ["passed": passed, "message": message,
            "app": controlledApp?.localizedName ?? "", "pid": controlledApp?.processIdentifier ?? 0]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: cache.appendingPathComponent("app-test.json"), options: .atomic)
        }
        state.stringValue = passed ? "真实 App 自测通过 · 点击 / 中文 / 缩放" : "真实 App 自测失败：\(message)"
        print("desktop app self-test: \(passed ? "PASS" : "FAIL") \(message)")
    }

    func verifyConsolePresentation(output: URL) async -> [String: Bool] {
        var checks: [String: Bool] = [:]
        let directory = output.deletingLastPathComponent().appendingPathComponent("console-ui")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func descendants(_ view: NSView) -> [NSView] {
            guard !view.isHidden else { return [] }; return [view] + view.subviews.flatMap(descendants)
        }
        let savedAppearance = window.appearance
        let savedSize = window.frame.size
        var frames: [String: String] = ["initial": NSStringFromRect(window.frame)]
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            for page in WorkspaceConsolePage.allCases {
                consoleNavigation[page]?.performClick(nil)
                window.contentView?.layoutSubtreeIfNeeded()
                frames["\(name)-\(page.rawValue)"] = NSStringFromRect(window.frame)
                checks["\(name)Page\(page.rawValue)Navigation"] = consolePage == page &&
                    consolePageViews.filter { !$0.value.isHidden }.count == 1 && consoleNavigation[page]?.selected == true
                checks["\(name)Page\(page.rawValue)WindowSize"] = window.contentView.map { $0.bounds.width >= 760 && $0.bounds.height >= 538 } ?? false
                window.displayIfNeeded()
                try? await Task.sleep(nanoseconds: 120_000_000)
                if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                   let captured = content.windows.first(where: { Int($0.windowID) == self.window.windowNumber && $0.owningApplication?.processID == getpid() }) {
                    let filter = SCContentFilter(desktopIndependentWindow: captured)
                    let config = SCStreamConfiguration()
                    config.width = Int(captured.frame.width * CGFloat(filter.pointPixelScale))
                    config.height = Int(captured.frame.height * CGFloat(filter.pointPixelScale)); config.showsCursor = false
                    if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                       let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                        try? data.write(to: directory.appendingPathComponent("\(name)-\(page.rawValue).png"))
                        checks["\(name)Page\(page.rawValue)Captured"] = true
                    } else { checks["\(name)Page\(page.rawValue)Captured"] = false }
                } else { checks["\(name)Page\(page.rawValue)Captured"] = false }
            }
        }
        window.appearance = savedAppearance
        window.setContentSize(NSSize(width: 760, height: 560))
        for page in WorkspaceConsolePage.allCases {
            consoleNavigation[page]?.performClick(nil); window.contentView?.layoutSubtreeIfNeeded()
            let view = consolePageViews[page]!
            checks["minimumSizePage\(page.rawValue)FitsHorizontally"] = descendants(view).filter { $0 is NSControl }.allSatisfy {
                let frame = $0.convert($0.bounds, to: view)
                return frame.width > 0 && frame.minX >= -2 && frame.maxX <= view.bounds.width + 2
            }
        }
        window.setFrame(NSRect(origin: window.frame.origin, size: savedSize), display: true)
        frames["restored-before-select"] = NSStringFromRect(window.frame)
        consoleNavigation[.workspace]?.performClick(nil)
        frames["restored-after-select"] = NSStringFromRect(window.frame)
        if let data = try? JSONSerialization.data(withJSONObject: frames, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: directory.appendingPathComponent("window-frames.json")) }
        checks["consoleUsesSystemAppearance"] = window.appearance == nil
        checks["consoleHasReadableDescription"] = consoleDetail.font?.pointSize == 14
        checks["consoleHasDistinctToDeskRecoveryAction"] = toDeskButton?.identifier?.rawValue == "zhangzhuo-todesk-restart"
            && toDeskButton?.action == #selector(restartToDesk)
        checks["recoveryIsNotStartedByNavigation"] = toDeskTask == nil && oppoTask == nil
        return checks
    }

    func runPreviewLifecycleTest(output: URL) async {
        let defaults = UserDefaults.standard
        let savedEnabled = defaults.object(forKey: "localPreviewEnabled")
        let savedFPS = defaults.object(forKey: "localPreviewFPS")
        let savedRecent = defaults.object(forKey: "launcherRecentApplications")
        var checks: [String: Bool] = [:]
        var snapshots: [[String: Any]] = []
        var fixture: NSRunningApplication?
        let displayID = workspace.displayID
        let workspaceRevision = workspace.revision
        let initialReadiness = oppoPreparedRevision
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 { if condition() { return true }; await pause(50) }
            return condition()
        }
        func snapshot(_ name: String) {
            snapshots.append(["name": name, "displayID": workspace.displayID,
                "launcherVisible": launcher.snapshot()["visible"] ?? false,
                "previewEnabled": previewEnabled, "pollActive": timer != nil,
                "previewStartingOrStopping": previewTask != nil, "fps": activePreviewFPS,
                "streamer": streamer?.previewDiagnostics ?? [:], "client": client?.previewDiagnostics ?? [:],
                "consoleVisible": window.isVisible, "consoleMinimized": window.isMiniaturized])
        }
        // performClick toggles a checkbox itself; start from the opposite state.
        func clickPower(_ on: Bool) { powerSwitch.state = on ? .off : .on; powerSwitch.performClick(nil) }
        func launcherClick(_ title: String) async -> Bool {
            guard let info = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == title }) else { return false }
            launcher.sendProbeClick(info); await pause(150); return true
        }
        defer {
            fixture?.terminate()
            for (key, value) in [("localPreviewEnabled", savedEnabled), ("localPreviewFPS", savedFPS), ("launcherRecentApplications", savedRecent)] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        // Initialize the test's 10 fps / energy-saving baseline independently
        // of the user's saved configuration; the defer above restores it.
        clickPower(true)
        _ = await wait { streamer == nil && client == nil && server == nil && timer == nil && previewTask == nil }
        frameRate.selectItem(at: 0)
        NSApp.sendAction(frameRate.action!, to: frameRate.target, from: frameRate)
        checks["defaultPowerOn"] = !previewEnabled && powerSwitch.state == .on
        checks["defaultHasNoCaptureOrPolling"] = streamer == nil && client == nil && server == nil && timer == nil && demoPID == nil
        checks.merge(await verifyConsolePresentation(output: output), uniquingKeysWith: { _, new in new })
        snapshot("default-power")
        // No OPPO service operation is invoked by this test.
        checks["previewInitiallyInactive"] = consolePage == .workspace && !previewIsVisible
        clickPower(false)
        await pause(250)
        checks["enablingPreviewOutsidePreviewPageDoesNotCapture"] = streamer == nil && client == nil && timer == nil
        consoleNavigation[.preview]?.performClick(nil)
        checks["tenFPSPreviewStarts"] = await wait { streamer != nil && canvas.videoFrame != nil && activePreviewFPS == 10 }
        snapshot("ten-fps")
        consoleNavigation[.workspace]?.performClick(nil)
        checks["leavingPreviewStopsCapture"] = await wait { streamer == nil && client == nil && timer == nil && previewTask == nil }
        consoleNavigation[.preview]?.performClick(nil)
        checks["enteringPreviewRestartsCapture"] = await wait { streamer != nil && canvas.videoFrame != nil }
        consoleNavigation[.pinned]?.performClick(nil)
        checks["switchingToSettingsStopsCapture"] = await wait { streamer == nil && client == nil && timer == nil && previewTask == nil }
        consoleNavigation[.preview]?.performClick(nil)
        checks["returningToPreviewRestartsCapture"] = await wait { streamer != nil && canvas.videoFrame != nil }
        let previousStreamer = streamer
        let previousClient = client
        clickPower(true)
        checks["powerStopsResources"] = await wait { streamer == nil && client == nil && server == nil && timer == nil && previewTask == nil }
        checks["captureAndEncoderStopped"] = previousStreamer?.previewDiagnostics["captureActive"] as? Bool == false && previousStreamer?.previewDiagnostics["encoderActive"] as? Bool == false
        checks["decoderThreadFinished"] = await wait { previousClient?.previewDiagnostics["readerFinished"] as? Bool == true }
        let stoppedCapture = previousStreamer?.previewDiagnostics["capturedSamples"] as? Int
        let stoppedDecode = previousClient?.previewDiagnostics["decodedFrames"] as? Int
        await pause(500)
        checks["noBackgroundFramesAfterPowerOn"] = previousStreamer?.previewDiagnostics["capturedSamples"] as? Int == stoppedCapture && previousClient?.previewDiagnostics["decodedFrames"] as? Int == stoppedDecode
        snapshot("power-stopped")
        if let fixturePath = desktopArgument("--preview-fixture-app") {
            do {
                let url = URL(fileURLWithPath: fixturePath)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.arguments = [String(CGMainDisplayID()), output.deletingLastPathComponent().appendingPathComponent("preview-fixture.json").path, "--preview-input"]
                fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                _ = await wait { fixture.flatMap { axWindow(pid: $0.processIdentifier) } != nil }
                launcher.remember(url); launcher.expand()
                guard let info = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["app"] as? String == url.path }) else { throw desktopError("fixture missing from launcher") }
                launcher.sendProbeClick(info)
                checks["launcherOpensAndMovesAppWithPreviewOff"] = await wait {
                    guard let fixture, controlledApp?.processIdentifier == fixture.processIdentifier,
                          let frame = axWindow(pid: fixture.processIdentifier).flatMap(axFrame) else { return false }
                    return isWorkspaceWindowFrame(frame, in: workspace.bounds)
                }
                fixture?.activate(options: [])
                checks["minimizeClickWithPreviewOff"] = await launcherClick("最小化")
                checks["appMinimizesWithPreviewOff"] = await wait {
                    guard let fixture, let win = axApplicationWindow(pid: fixture.processIdentifier, workspaceBounds: workspace.bounds) else { return false }
                    return axValue(win, kAXMinimizedAttribute) as? Bool == true
                }
                // AX publishes the minimized flag before the Dock animation
                // finishes. Restore only after that transition has settled.
                await pause(650)
                launcher.expand(); launcher.sendProbeClick(info)
                checks["appRestoresWithPreviewOff"] = await wait {
                    guard let fixture, let win = axWorkspaceWindow(pid: fixture.processIdentifier, on: workspace.bounds) else { return false }
                    return axValue(win, kAXMinimizedAttribute) as? Bool == false &&
                        WorkspaceWindowTarget.visibleTargets(on: displayID).contains { $0.application.processIdentifier == fixture.processIdentifier }
                }
            } catch {
                checks["fixtureOperations"] = false
                try? String(describing: error).write(to: output.deletingLastPathComponent().appendingPathComponent("fixture-error.txt"), atomically: true, encoding: .utf8)
            }
        }
        clickPower(false)
        await pause(20)
        frameRate.selectItem(at: 1)
        NSApp.sendAction(frameRate.action!, to: frameRate.target, from: frameRate)
        checks["frameRateChangeDuringStartupUsesLatestSelection"] = await wait { activePreviewFPS == 30 && canvas.videoFrame != nil }
        checks.merge(await verifyLargePreview(fixture: fixture, output: output), uniquingKeysWith: { _, new in new })
        snapshot("thirty-fps")
        window.miniaturize(nil)
        checks["minimizePausesPreview"] = await wait { window.isMiniaturized && streamer == nil && timer == nil && previewTask == nil }
        snapshot("minimized")
        window.deminiaturize(nil)
        checks["restoreResumesPreview"] = await wait { streamer != nil && canvas.videoFrame != nil }
        window.performClose(nil)
        checks["closePausesPreview"] = await wait { !window.isVisible && streamer == nil && timer == nil && previewTask == nil }
        snapshot("closed")
        show()
        checks["reopenResumesPreview"] = await wait { window.isVisible && canvas.videoFrame != nil }
        clickPower(true)
        _ = await wait { previewTask == nil }
        for _ in 0..<6 {
            clickPower(false); await pause(20); clickPower(true); await pause(20)
        }
        checks["rapidToggleSettlesStopped"] = await wait { previewTask == nil && streamer == nil && client == nil && timer == nil }
        clickPower(false)
        checks["restartAfterRapidToggle"] = await wait { canvas.videoFrame != nil && streamer != nil }
        clickPower(true)
        checks["finalPowerStopsResources"] = await wait { previewTask == nil && streamer == nil && client == nil && server == nil && timer == nil }
        checks["workspaceNeverRecreated"] = workspace.displayID == displayID && workspace.revision == workspaceRevision
        checks["launcherKeptVisible"] = launcher.snapshot()["visible"] as? Bool == true
        checks["oppoReadinessUnchanged"] = oppoPreparedRevision == initialReadiness
        checks["productionHasNoDemoHelper"] = demoPID == nil
        let savedCursor = CGEvent(source: nil)?.location ?? .zero
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        checks["dockIsOnMainForNativeCheck"] = router.dockIsOnMainDisplay(mainBounds)
        router.returnToMainDisplay()
        await pause(200)
        checks["returnEndsAtMainCenter"] = CGEvent(source: nil).map { abs($0.location.x - mainBounds.midX) < 2 && abs($0.location.y - mainBounds.midY) < 2 } ?? false
        // Force the edge branch while Dock is already on main; moving within
        // the first dwell interval verifies that pending recall is cancelled.
        router.returnToMainDisplay(forceEdgeRecall: true)
        await pause(40)
        let movedCursor = CGPoint(x: mainBounds.midX + 100, y: mainBounds.midY - 50)
        CGWarpMouseCursorPosition(movedCursor)
        var freelyMoved = true
        for _ in 0..<32 {
            await pause(50)
            freelyMoved = freelyMoved && (CGEvent(source: nil).map { abs($0.location.x - movedCursor.x) < 2 && abs($0.location.y - movedCursor.y) < 2 } ?? false)
        }
        checks["returnDoesNotOverrideUserMovement"] = freelyMoved
        router.returnToMainDisplay()
        _ = await wait { router.dockIsOnMainDisplay(mainBounds) }
        await pause(200)
        CGWarpMouseCursorPosition(savedCursor)
        snapshot("final-power")
        let result: [String: Any] = ["checks": checks, "passed": checks.values.allSatisfy { $0 }, "snapshots": snapshots,
            "limitations": ["Native Dock was already on main. Edge cancellation was forced through the actual cursor path; transfer from a Dock on the virtual display was not reproduced.", "Phone and energy consumption were not measured."]]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output)
        }
        print("preview lifecycle test: \(checks.values.allSatisfy { $0 } ? "PASS" : "FAIL")")
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    func runPinnedConsoleTest(output: URL) async {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "launcherPinnedApplications")
        let savedRecent = defaults.object(forKey: "launcherRecentApplications")
        let displayID = workspace.displayID
        let revision = workspace.revision
        let readiness = oppoPreparedRevision
        var fixture: NSRunningApplication?
        var checks: [String: Bool] = [:]
        var details: [String: Any] = [:]
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 { if condition() { return true }; await pause(50) }
            return condition()
        }
        previewEnabled = false
        reconcilePreview()
        _ = await wait { streamer == nil && previewTask == nil && timer == nil }
        defer {
            fixture?.terminate()
            for (key, value) in [("launcherPinnedApplications", saved), ("launcherRecentApplications", savedRecent)] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        do {
            guard let path = desktopArgument("--preview-fixture-app") else { throw desktopError("test fixture missing") }
            let url = URL(fileURLWithPath: path)
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = [String(CGMainDisplayID()), output.deletingLastPathComponent().appendingPathComponent("pinned-fixture.json").path]
            fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            _ = await wait { fixture.flatMap { axWindow(pid: $0.processIdentifier) } != nil }
            defaults.removeObject(forKey: "launcherPinnedApplications")
            pinnedButton.performClick(nil)
            checks["consoleShowsSixConfigurationSlots"] = !pinnedPanel.isHidden && pinnedChoices.count == 6 && pinnedRemovers.count == 6
            // Same validated commit path used after the native application picker.
            try applyPinnedApplication(url, at: 0)
            checks["consolePinPersists"] = WorkspaceAppPreferences(defaults: .standard).pinnedURLs.first == WorkspaceAppPreferences.canonical(url)
            checks["consoleUpdatesCountAndRemoveButton"] = pinnedCount.stringValue.contains("1/6") && pinnedRemovers[0].isEnabled
            let extraApps = DesktopApplication.installed().filter { WorkspaceAppPreferences.canonical($0.url) != WorkspaceAppPreferences.canonical(url) }
            guard extraApps.count >= 5 else { throw desktopError("not enough applications for six-slot configuration") }
            for index in 1..<6 { try applyPinnedApplication(extraApps[index-1].url, at: index) }
            checks["consoleSixthPinPersistsAndCanBeRemoved"] = appPreferences.pinnedURLs.count == 6 && pinnedCount.stringValue.contains("6/6") && pinnedRemovers[5].isEnabled && pinnedChoices[5].isEnabled
            pinnedPanel.onMove?(0, 5)
            checks["consoleDragCanReachSixthPosition"] = appPreferences.pinnedURLs.last == WorkspaceAppPreferences.canonical(url)
            pinnedPanel.onMove?(5, 0)
            for index in stride(from: 5, through: 1, by: -1) { pinnedRemovers[index].performClick(nil) }
            launcher.expand()
            details["pinnedLauncher"] = launcher.snapshot()
            guard let button = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["app"] as? String == url.path }) else { throw desktopError("pinned app not in launcher") }
            launcher.sendProbeClick(button)
            checks["pinnedAppOpensAndMovesWithPowerOn"] = await wait {
                guard let fixture, controlledApp?.processIdentifier == fixture.processIdentifier,
                      let frame = axWindow(pid: fixture.processIdentifier).flatMap(axFrame) else { return false }
                return isWorkspaceWindowFrame(frame, in: workspace.bounds)
            }
            checks["appPinDoesNotEnableVideoOrDemo"] = streamer == nil && timer == nil && demoPID == nil
            pinnedRemovers[0].performClick(nil)
            checks["consoleUnpinUsesActualButton"] = appPreferences.pinnedURLs.isEmpty && pinnedCount.stringValue.contains("0/6") && !pinnedRemovers[0].isEnabled
            checks["unpinDoesNotQuitApp"] = fixture?.isTerminated == false
            checks["workspaceAndOPPOReadinessUnchanged"] = workspace.displayID == displayID && workspace.revision == revision && oppoPreparedRevision == readiness
        } catch { checks["consolePinTestCompleted"] = false; details["error"] = error.localizedDescription }
        details["checks"] = checks; details["passed"] = checks.values.allSatisfy { $0 }
        if let data = try? JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
        print("pinned console test: \(checks.values.allSatisfy { $0 } ? "PASS" : "FAIL")")
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    func launchDemo() throws {
        let displayID = workspace.displayID
        guard displayID != 0 else { return }
        let actualBounds = CGDisplayBounds(displayID)
        guard actualBounds.size == virtualBounds.size else {
            throw NSError(domain: "loupe", code: 5, userInfo: [NSLocalizedDescriptionKey:
                "系统启用了 \(Int(actualBounds.width))×\(Int(actualBounds.height))，与所选小屏尺寸不一致"])
        }
        virtualBounds = actualBounds
        demoSession = UUID().uuidString
        try? FileManager.default.removeItem(at: infoURL)
        setDemoVisible(true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Loupe Demo.app")
        process.arguments = ["-n", "-a", helper.path, "--args", "--desktop-demo",
            "--demo-session", demoSession, "--demo-info", infoURL.path,
            "--demo-display", String(displayID), "--demo-parent", String(getpid())]
        try process.run()
        state.stringValue = "正在打开虚拟屏示例…"
    }

    func runWorkspaceTest() {
        guard Date().timeIntervalSince(workspaceTestStarted) < 20 else {
            finishWorkspaceTest(error: "阶段 \(workspaceTestPhase) 超时")
            return
        }
        switch workspaceTestPhase {
        case 0:
            guard canvas.videoFrame != nil, demoPID != nil else { return }
            workspaceTestDisplayID = workspace.displayID
            workspaceChecks["portraitSize"] = virtualBounds.size == CGSize(width: 720, height: 1280)
            canvas.clear(); reconnect()
        case 1:
            guard canvas.videoFrame != nil else { return }
            workspaceChecks["clientReconnectKeepsDisplay"] = workspace.isOnline && workspace.displayID == workspaceTestDisplayID
            restart()
        case 2:
            guard canvas.videoFrame != nil, demoPID != nil else { return }
            workspaceChecks["captureRestartKeepsDisplay"] = workspace.isOnline && workspace.displayID == workspaceTestDisplayID
            window.performClose(nil)
        case 3:
            guard Date().timeIntervalSince(workspaceTestStarted) > 0.5 else { return }
            workspaceChecks["windowCloseKeepsDisplay"] = !window.isVisible && workspace.isOnline && workspace.displayID == workspaceTestDisplayID
            show()
        case 4:
            workspaceChecks["windowReopenKeepsDisplay"] = window.isVisible && workspace.isOnline && workspace.displayID == workspaceTestDisplayID
            finishWorkspaceTest(error: nil)
            return
        default: return
        }
        workspaceTestPhase += 1
        workspaceTestStarted = Date()
    }

    func finishWorkspaceTest(error: String?) {
        workspaceTest = false
        let passed = error == nil && workspaceChecks.count == 5 && workspaceChecks.values.allSatisfy { $0 }
        let result: [String: Any] = ["passed": passed, "checks": workspaceChecks,
            "displayID": workspaceTestDisplayID, "error": error ?? ""]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: cache.appendingPathComponent("workspace-test.json"), options: .atomic)
        }
        print("workspace self-test: \(passed ? "PASS" : "FAIL") \(error ?? "")")
        NSApp.terminate(nil)
    }

    func click(x: Double, y: Double) {
        client?.sendPointer(x: Int(x - virtualBounds.minX), y: Int(y - virtualBounds.minY), click: true)
    }
    func advance(_ next: Int) { phase = next; phaseStarted = Date().timeIntervalSince1970 }
    func runSelfTest() {
        let now = Date().timeIntervalSince1970
        guard now - phaseStarted < 15 else {
            finishSelfTest(error: "阶段 \(phase) 超时；请查看 Loupe.log 与 demo.json。")
            return
        }
        guard let info = demoInfo, let frame = canvas.videoFrame else { return }
        switch phase {
        case 0:
            guard now - phaseStarted > 3, now - lastStats > 0.5, !testMeasurements.isEmpty else { return }
            if !savedFirstFrame {
                canvas.saveImage(to: cache.appendingPathComponent("first-frame.png"))
                savedFirstFrame = true
            }
            guard markerIsVisible(frame, info: info) else { return }
            testChecks["sceneInVideo"] = true
            testChecks["initialVideo"] = CVPixelBufferGetWidth(frame.pixels) == 720 && CVPixelBufferGetHeight(frame.pixels) == 1280
            click(x: info.buttonX, y: info.buttonY)
            click(x: info.editorX, y: info.editorY)
            client?.sendText("Loupe 中文测试🙂")
            client?.sendAction(1); client?.sendAction(2)
            advance(1)
        case 1:
            guard info.clicks > 0, info.text.contains("Loupe 中文测试🙂"), info.escape > 0, info.controlC > 0 else { return }
            testChecks["click"] = true; testChecks["unicodeInput"] = true
            testChecks["escape"] = true; testChecks["controlC"] = true
            let originalHeight = canvas.bounds.height
            keyboardPanel.isHidden = true
            window.contentView?.layoutSubtreeIfNeeded()
            testChecks["keyboardAvoidance"] = abs(canvas.bounds.height - originalHeight) < 1
            keyboardPanel.isHidden = false
            window.contentView?.layoutSubtreeIfNeeded()
            canvas.saveImage(to: cache.appendingPathComponent("initial.png"))
            ratio.selectItem(withTitle: "4:7"); restart(); advance(2)
        case 2:
            guard now - phaseStarted > 3, CVPixelBufferGetWidth(frame.pixels) == 800,
                CVPixelBufferGetHeight(frame.pixels) == 1400, markerIsVisible(frame, info: info) else { return }
            testChecks["ratioChange"] = true
            click(x: info.animationX, y: info.animationY)
            advance(3)
        case 3:
            guard !info.animated, now - phaseStarted > 1 else { return }
            canvas.clear(); connectClient(); advance(4)
        case 4:
            guard now - phaseStarted > 1, CVPixelBufferGetWidth(frame.pixels) == 800, markerIsVisible(frame, info: info) else { return }
            testChecks["staticReconnect"] = true
            canvas.saveImage(to: cache.appendingPathComponent("static-reconnect.png"))
            ratio.selectItem(withTitle: "9:19.5"); restart(); advance(5)
        case 5:
            guard now - phaseStarted > 3, CVPixelBufferGetWidth(frame.pixels) == 720,
                CVPixelBufferGetHeight(frame.pixels) == 1560, markerIsVisible(frame, info: info) else { return }
            testChecks["tallRatio"] = true
            ratio.selectItem(withTitle: "16:9"); restart(); advance(6)
        case 6:
            guard now - phaseStarted > 3, CVPixelBufferGetWidth(frame.pixels) == 1280,
                CVPixelBufferGetHeight(frame.pixels) == 720, markerIsVisible(frame, info: info) else { return }
            testChecks["landscapeRatio"] = true
            click(x: info.buttonX, y: info.buttonY)
            click(x: info.editorX, y: info.editorY)
            client?.sendText("横屏测试")
            advance(7)
        case 7:
            guard info.clicks > 0, info.text.contains("横屏测试") else { return }
            testChecks["landscapeInput"] = true
            canvas.saveImage(to: cache.appendingPathComponent("landscape.png"))
            ratio.selectItem(withTitle: "9:16"); restart(); advance(8)
        case 8:
            guard now - phaseStarted > 3, CVPixelBufferGetWidth(frame.pixels) == 720,
                CVPixelBufferGetHeight(frame.pixels) == 1280, markerIsVisible(frame, info: info) else { return }
            testChecks["restorePortrait"] = true
            finishSelfTest(error: nil)
        default: break
        }
    }
    func finishSelfTest(error: String?) {
        selfTest = false
        let passed = error == nil && testChecks.count == 13 && testChecks.values.allSatisfy { $0 }
        let result: [String: Any] = ["passed": passed, "checks": testChecks,
            "measurements": testMeasurements, "error": error ?? "", "cache": cache.path]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: resultURL, options: .atomic)
        }
        state.stringValue = passed ? "自测通过 · 点击 / 中文 / 快捷键 / 比例 / 静态重连" : "自测失败：\(error ?? "检查未全部通过")"
        if let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: cache.appendingPathComponent("window.png"), options: .atomic)
            }
        }
        Task { @MainActor in await saveWindowRendering() }
        print("desktop self-test: \(passed ? "PASS" : "FAIL") at \(resultURL.path)")
    }

    func saveWindowRendering() async {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                let ownWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return }
            let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
            let config = SCStreamConfiguration()
            config.width = Int(window.frame.width * 2); config.height = Int(window.frame.height * 2)
            config.ignoreShadowsSingleWindow = true
            guard let picture = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
            let bitmap = NSBitmapImageRep(cgImage: picture)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: cache.appendingPathComponent("window-rendered.png"), options: .atomic)
            }
        await saveDockIconRendering()
    }

    func saveDockIconRendering() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
              let dock = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else { return }
        func findIcon(_ element: AXUIElement, depth: Int = 0) -> CGRect? {
            if axValue(element, kAXTitleAttribute) as? String == "Loupe" { return axFrame(element) }
            guard depth < 5 else { return nil }
            for child in (axValue(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                if let result = findIcon(child, depth: depth + 1) { return result }
            }
            return nil
        }
        let displayBounds = CGDisplayBounds(display.displayID)
        guard let iconBounds = findIcon(AXUIElementCreateApplication(dock.processIdentifier)),
              displayBounds.intersects(iconBounds) else { print("dock icon: could not locate Dock item"); return }
        let crop = iconBounds.insetBy(dx: -12, dy: -12).intersection(displayBounds)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = crop.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
        configuration.width = Int(crop.width * 2); configuration.height = Int(crop.height * 2)
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        guard let picture = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return }
        if let data = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) {
            try? data.write(to: cache.appendingPathComponent("dock-icon.png"), options: .atomic)
            print("dock icon: captured actual Dock item at \(iconBounds)")
        }
    }

    func markerIsVisible(_ frame: DesktopFrame, info: DesktopDemoInfo) -> Bool {
        let x = Int(info.markerX - virtualBounds.minX), y = Int(info.markerY - virtualBounds.minY)
        let buffer = frame.pixels
        guard x >= 0, y >= 0, x < CVPixelBufferGetWidth(buffer), y < CVPixelBufferGetHeight(buffer) else { return false }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let pixel = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4).assumingMemoryBound(to: UInt8.self)
        return abs(Int(pixel[0]) - 230) < 28 && abs(Int(pixel[1]) - 153) < 28 && abs(Int(pixel[2]) - 19) < 28
    }

}
