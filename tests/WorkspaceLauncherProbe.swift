import AppKit
import ScreenCaptureKit

private extension NSRunningApplication {
    var isRunning: Bool { !isTerminated }
}

/// Opt-in UI integration check; borrows a display and opens only dedicated fixtures.
@MainActor
final class WorkspaceLauncherProbe: NSObject, NSApplicationDelegate {
    private let probeSuite = "Loupe.LauncherProbe.\(UUID().uuidString)"
    private lazy var probeDefaults = UserDefaults(suiteName: probeSuite)!
    private lazy var launcher = WorkspaceLauncher(defaults: probeDefaults)
    private var opened = 0
    private var fitted = 0
    private var minimized = 0
    private var switched = 0
    private var closed = 0
    private var returned = 0
    private var zoomActions: [UInt8] = []
    private var moved = 0
    private var quitTarget = "probe-app"
    private var quitInvokedTarget = ""
    private var quitHeartbeat = 0
    private var result: [String: Any] = [:]
    private var checks: [String: Bool] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in await run() }
    }

    private func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<40 { if condition() { return true }; await pause(50) }
        return condition()
    }

    private func click(_ info: [String: Any]) async {
        launcher.sendProbeClick(info)
        await pause(100)
    }

    private func selectMenu(_ operations: Bool) async {
        guard let info = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: {
            $0["title"] as? String == (operations ? "窗口与快捷" : "应用") && $0["windowID"] as? Int == launcher.snapshot()["windowID"] as? Int
        }) else { return }
        await click(info)
    }

    private func checkBarLayout(_ name: String, against initial: [String: Any]) {
        let snapshot = launcher.snapshot()
        let before = initial["barButtons"] as? [[String: Any]] ?? []
        let after = snapshot["barButtons"] as? [[String: Any]] ?? []
        checks[name + "BarFrameUnchanged"] = snapshot["barFrame"] as? String == initial["barFrame"] as? String
        checks[name + "ButtonPositionsUnchanged"] = before.count == 3 && after.count == 3 && zip(before, after).allSatisfy { first, second in
            ["x", "y", "width", "height"].allSatisfy { first[$0] as? Double == second[$0] as? Double } && first["windowID"] as? Int == second["windowID"] as? Int
        }
        checks[name + "OriginalControlsVisible"] = after.compactMap { $0["title"] as? String } == ["收起", "切换", "最小化"]
        let panels = snapshot["panels"] as? [[String: Any]] ?? []
        checks[name + "TwoIndependentVisiblePanels"] = panels.count == 2 && panels.allSatisfy { $0["visible"] as? Bool == true } && Set(panels.compactMap { $0["windowID"] as? Int }).count == 2
        let bar = NSRectFromString(snapshot["barFrame"] as? String ?? "")
        let overlay = NSRectFromString(snapshot["overlayFrame"] as? String ?? "")
        checks[name + "OverlayAboveBarWithGap"] = overlay.minY == bar.maxY + 8 && !overlay.intersects(bar)
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == snapshot["displayID"] as? UInt32
        }) { checks[name + "BothPanelsWithinDisplay"] = screen.frame.contains(bar) && screen.frame.contains(overlay) }
    }

    private func checkBarHandlers(_ name: String) async {
        let before = [fitted, minimized, closed]
        let buttons = launcher.snapshot()["barButtons"] as? [[String: Any]] ?? []
        if let minimize = buttons.first(where: { $0["title"] as? String == "最小化" }) { await click(minimize) }
        checks[name + "MinimizeHandlerWorks"] = [fitted, minimized, closed] == [before[0], before[1] + 1, before[2]]
        let beforeSwitch = switched
        if let previous = buttons.first(where: { $0["title"] as? String == "切换" }) { await click(previous) }
        checks[name + "SwitchHandlerWorks"] = switched == beforeSwitch + 1
        result[name + "HandlerCounts"] = ["before": before, "after": [fitted, minimized, closed], "buttons": buttons]
    }

    private func checkInterfaceSettings(on id: CGDirectDisplayID, directory: URL) async {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { checks["settingsDisplayFound"] = false; return }
        let initial = launcher.snapshot()
        let initialBar = NSRectFromString(initial["barFrame"] as? String ?? "")
        checks["barDefaultsToCenter"] = launcher.barPosition == .center && initialBar.midX == screen.frame.midX
        probeDefaults.set("invalid", forKey: WorkspaceBarPosition.preferenceKey)
        checks["invalidPositionFallsBackToCenter"] = launcher.barPosition == .center
        for position in WorkspaceBarPosition.allCases {
            launcher.collapse()
            launcher.showFeedback("位置测试")
            let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
            launcher.setBarPosition(position)
            let compact = launcher.snapshot()
            let bar = NSRectFromString(compact["barFrame"] as? String ?? "")
            let feedback = NSRectFromString(compact["feedbackFrame"] as? String ?? "")
            let key = "position-" + position.rawValue
            let expectedX: CGFloat
            switch position {
            case .left: expectedX = screen.frame.minX + 16
            case .center: expectedX = screen.frame.midX - bar.width / 2
            case .right: expectedX = screen.frame.maxX - 16 - bar.width
            }
            checks[key + "CompactPlacement"] = bar.minX == expectedX && bar.minY == initialBar.minY && bar.size == initialBar.size
            checks[key + "FeedbackFollows"] = feedback.minX == bar.minX && feedback.width == bar.width && feedback.minY == bar.maxY + 8
            checks[key + "KeepsFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost
            checks[key + "SavedForNextLauncher"] = WorkspaceLauncher(defaults: probeDefaults).barPosition == position
            launcher.expand()
            checkBarLayout(key, against: compact)
            await checkBarHandlers(key)
            await capture(key + ".png", directory: directory)
            if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
            launcher.setProbeSearchText("loupe_position_test")
            let searchBefore = launcher.snapshot()
            let target: WorkspaceBarPosition = position == .left ? .right : .left
            launcher.setBarPosition(target)
            let search = launcher.snapshot()
            let searchBar = NSRectFromString(search["barFrame"] as? String ?? "")
            let searchPanel = NSRectFromString(search["overlayFrame"] as? String ?? "")
            checks[key + "SearchMovesWithoutLosingInput"] = search["searchHasKeyboardFocus"] as? Bool == true
                && search["searchText"] as? String == "loupe_position_test"
                && search["windowID"] as? Int == searchBefore["windowID"] as? Int
            checks[key + "SearchWithinDisplay"] = screen.frame.contains(searchPanel) && searchPanel.minY == searchBar.maxY + 8
                && searchPanel.minX == (target == .left ? screen.frame.minX + 16 : screen.frame.maxX - 16 - searchPanel.width)
        }
        launcher.collapse(); launcher.setBarPosition(.right); launcher.stop(); launcher.show(on: id)
        checks["barPositionSurvivesStopAndShow"] = NSRectFromString(launcher.snapshot()["barFrame"] as? String ?? "").maxX == screen.frame.maxX - 16
        launcher.setBarPosition(.center)
        checks["menuSizeDefaultsToStandard"] = launcher.menuSize == .standard
        probeDefaults.set("invalid", forKey: WorkspaceMenuSize.preferenceKey)
        checks["invalidMenuSizeFallsBackToStandard"] = launcher.menuSize == .standard
        for size in WorkspaceMenuSize.allCases {
            launcher.collapse(); launcher.setMenuSize(size); launcher.expand()
            let snapshot = launcher.snapshot()
            let bar = NSRectFromString(snapshot["barFrame"] as? String ?? "")
            let overlay = NSRectFromString(snapshot["overlayFrame"] as? String ?? "")
            let key = "menuSize-" + size.rawValue
            checks[key + "TouchHeight"] = (snapshot["barButtons"] as? [[String: Any]])?.allSatisfy { $0["height"] as? Double == 56 * Double(size.scale) } == true
            checks[key + "BarSizeAndBounds"] = bar.height == 80 * size.scale && bar.width == min(440 * size.scale, screen.frame.width - 32)
                && screen.frame.contains(bar) && screen.frame.contains(overlay)
            checks[key + "VisibleLabelsFit"] = (snapshot["buttons"] as? [[String: Any]])?.allSatisfy { $0["contentFits"] as? Bool == true } == true
            checks[key + "Saved"] = WorkspaceLauncher(defaults: probeDefaults).menuSize == size
            await checkBarHandlers(key)
            await capture(key + ".png", directory: directory)
            if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
            launcher.setProbeSearchText("keep_size_input")
            launcher.setMenuSize(size == .standard ? .large : .standard)
            checks[key + "ResizePreservesSearchAndFocus"] = launcher.snapshot()["searchText"] as? String == "keep_size_input"
                && launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == true
        }
        launcher.collapse(); launcher.setMenuSize(.standard)
        for (name, frame) in [("portrait", NSRect(x: -720, y: 20, width: 720, height: 1360)),
                              ("landscape", NSRect(x: 1800, y: -720, width: 1360, height: 720)),
                              ("narrow", NSRect(x: -360, y: -700, width: 360, height: 700))] {
            for width in [min(440, frame.width - 32), min(640, frame.width - 32)] {
                for position in WorkspaceBarPosition.allCases {
                    let x = position.originX(in: frame, width: width)
                    checks["bounds-\(name)-\(Int(width))-\(position.rawValue)"] = x >= frame.minX + 16 && x + width <= frame.maxX - 16
                }
            }
        }
        checks["appearanceDefaultsToSystem"] = WorkspaceAppearance.saved(in: probeDefaults) == .system
        probeDefaults.set("invalid", forKey: WorkspaceAppearance.preferenceKey)
        checks["invalidAppearanceFollowsSystem"] = WorkspaceAppearance.saved(in: probeDefaults) == .system
        let previous = NSWorkspace.shared.frontmostApplication
        let savedAppearance = NSApp.appearance
        let controller = WorkspaceController()
        controller.appearanceDefaults = probeDefaults
        controller.buildConsole(); controller.selectConsolePage(.settings)
        checks["aboutContainsVersionAndPermissions"] = controller.accessibilityStatus.stringValue.hasPrefix("辅助功能：")
            && controller.capturePermissionStatus.stringValue.hasPrefix("屏幕录制：")
        checks["menuSizeChoicesInSettings"] = (0..<2).map { controller.menuSizeControl.label(forSegment: $0) ?? "" } == ["标准", "大号"]
        checks["settingsPageSelected"] = controller.consolePage == .settings && controller.consolePageViews[.settings]?.isHidden == false
        checks["appearanceChoicesAndDefault"] = (0..<3).map { controller.appearanceControl.label(forSegment: $0) ?? "" } == ["跟随系统", "深色", "浅色"]
            && controller.appearanceControl.selectedSegment == 0
        for (index, mode) in WorkspaceAppearance.allCases.enumerated() {
            controller.appearanceControl.selectedSegment = index
            controller.appearanceControl.performClick(nil)
            await pause(150)
            let key = "appearance-" + mode.rawValue
            checks[key + "Saved"] = WorkspaceAppearance.saved(in: probeDefaults) == mode
            checks[key + "ApplicationAppearance"] = NSApp.appearance?.name == mode.appearance?.name
            if let name = mode.appearance?.bestMatch(from: [.aqua, .darkAqua])?.rawValue {
                let snapshot = launcher.snapshot()
                checks[key + "ExistingWindowsUpdate"] = controller.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue == name
                    && snapshot["barAppearance"] as? String == name && snapshot["menuAppearance"] as? String == name
            }
            checks[key + "ConsoleScreenshot"] = await controller.captureConsoleWindow(controller.window, to: directory.appendingPathComponent(key + ".png"))
            launcher.expand(); await capture(key + "-menu.png", directory: directory); launcher.collapse()
        }
        let restored = WorkspaceController(); restored.appearanceDefaults = probeDefaults; restored.buildConsole()
        checks["newConsoleRestoresAppearanceChoice"] = restored.appearanceControl.selectedSegment == 2
        restored.window.orderOut(nil); controller.window.orderOut(nil)
        NSApp.appearance = savedAppearance; previous?.activate(options: [])
    }

    private func checkSecondaryWindowHandlers() async {
        await selectMenu(true)
        let snapshot = launcher.snapshot()
        let buttons = snapshot["buttons"] as? [[String: Any]] ?? []
        let barID = (snapshot["barButtons"] as? [[String: Any]])?.first?["windowID"] as? Int
        let secondary = buttons.filter { ["适配窗口", "关闭窗口"].contains($0["title"] as? String ?? "") }
        checks["fitAndCloseExistOnlyInSecondaryPanel"] = secondary.count == 2 && secondary.allSatisfy { $0["windowID"] as? Int != barID }
        checks["secondaryWindowControlsFitAndHaveTouchHeight"] = secondary.allSatisfy { $0["contentFits"] as? Bool == true && $0["height"] as? Double == 56 }
        let before = [fitted, closed]
        for button in secondary { await click(button) }
        checks["secondaryFitAndCloseHandlersWork"] = [fitted, closed] == before.map { $0 + 1 }
        checks["closeWindowAndQuitAreSeparateActions"] = buttons.contains { $0["title"] as? String == "退出应用…" } && quitInvokedTarget.isEmpty
        let home = buttons.filter { $0["title"] as? String == "送回主屏" }
        checks["returnExistsOnlyInSecondaryPanel"] = home.count == 1 && home.first?["windowID"] as? Int != barID
        checks["returnButtonFitsAndHasTouchHeight"] = home.first?["contentFits"] as? Bool == true && home.first?["height"] as? Double == 56
        let beforeReturn = returned
        if let button = home.first { await click(button) }
        checks["returnButtonCallsHandler"] = returned == beforeReturn + 1
    }

    private func capture(_ name: String, directory: URL) async {
        guard CGPreflightScreenCaptureAccess() else { return }
        await pause(120)
        let snapshot = launcher.snapshot()
        let panels = snapshot["panels"] as? [[String: Any]] ?? []
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            for info in panels where info["visible"] as? Bool == true {
                guard let id = info["windowID"] as? Int,
                      let window = content.windows.first(where: { $0.windowID == CGWindowID(id) }) else { continue }
                let config = SCStreamConfiguration()
                config.width = Int(window.frame.width)
                config.height = Int(window.frame.height)
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
                let filename = id == snapshot["windowID"] as? Int ? name : name.replacingOccurrences(of: ".png", with: "-bar.png")
                if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try data.write(to: directory.appendingPathComponent(filename))
                }
            }
        } catch { result["captureError"] = error.localizedDescription }
    }

    private func openFixture(path: String, arguments: [String]) async throws -> NSRunningApplication {
        let executable = URL(fileURLWithPath: path)
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard bundle.pathExtension == "app" else { throw desktopError("测试窗口需要可启动的 App bundle") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.createsNewApplicationInstance = true
        return try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
    }

    private func checkWindowOperations(on id: CGDirectDisplayID, directory: URL) async {
        guard let fixturePath = desktopArgument("--window-fixture") else { return }
        let stateURL = directory.appendingPathComponent("fixture-state.json")
        func fixtureState() -> [String: Any] {
            guard let data = try? Data(contentsOf: stateURL),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return object
        }
        func startFixture(withMainSibling: Bool = false) async throws -> NSRunningApplication {
            var arguments = [String(id), stateURL.path]
            if let minimum = desktopArgument("--fixture-minimum-width") { arguments.append(minimum) }
            if withMainSibling { arguments.append("--main-window") }
            let process = try await openFixture(path: fixturePath, arguments: arguments)
            for _ in 0..<30 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == process.processIdentifier,
                   let window = axWindow(pid: process.processIdentifier), let frame = axFrame(window),
                   isWorkspaceWindowFrame(frame, in: CGDisplayBounds(id)) { return process }
                await pause(100)
            }
            if process.isRunning { process.terminate() }
            throw desktopError("测试窗口未获得焦点")
        }
        var fixture: NSRunningApplication?
        let original = NSWorkspace.shared.frontmostApplication
        defer {
            if let fixture, fixture.isRunning { fixture.terminate() }
            original?.activate(options: [])
        }
        do {
            fixture = try await startFixture(withMainSibling: true)
            let target = try WorkspaceWindowTarget.capture(on: id)
            guard target.application.processIdentifier == fixture?.processIdentifier else { throw desktopError("测试目标不是专用空窗口") }
            checks["fixtureTargetMatches"] = true
            await pause(200)
            let siblingFrame = fixtureState()["mainSiblingFrame"] as? String ?? ""
            let initialSize = axFrame(target.window)?.size
            let initialCursor = CGEvent(source: nil)?.location
            var homeTask: Task<Void, Never>?
            launcher.onSendWindowToMainDisplay = { [weak self] in
                homeTask = Task { @MainActor in
                    do {
                        let captured = try WorkspaceWindowTarget.capture(on: id)
                        guard captured.application.processIdentifier == fixture?.processIdentifier else { throw desktopError("送回目标不是专用空窗口") }
                        try await captured.sendToMainDisplay()
                    } catch { self?.result["returnError"] = error.localizedDescription }
                }
            }
            launcher.expand()
            await selectMenu(true)
            if let button = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "送回主屏" }) { await click(button) }
            await homeTask?.value
            await pause(200)
            checks["realReturnButtonMovesWindowToMain"] = axFrame(target.window).map { CGDisplayBounds(CGMainDisplayID()).contains($0) } == true
            checks["returnPreservesWindowSize"] = axFrame(target.window)?.size == initialSize
            checks["returnDoesNotMoveMainSibling"] = !siblingFrame.isEmpty && fixtureState()["mainSiblingFrame"] as? String == siblingFrame && fixtureState()["mainSiblingVisible"] as? Bool == true
            checks["returnDoesNotMinimizeCloseOrQuit"] = fixtureState()["minimized"] as? Bool == false && fixtureState()["closeRequested"] as? Bool == false && fixture?.isRunning == true
            checks["returnKeepsPointer"] = CGEvent(source: nil)?.location == initialCursor
            checks["returnKeepsApplicationFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture?.processIdentifier
            do { try await target.sendToMainDisplay(); checks["returnRejectsAlreadyReturnedWindow"] = false }
            catch { checks["returnRejectsAlreadyReturnedWindow"] = true }
            // Move only the disposable fixture to the main display and ensure
            // both new target capture and a previously captured target reject it.
            var position = CGPoint(x: CGDisplayBounds(CGMainDisplayID()).minX + 80, y: 100)
            let moved = AXValueCreate(.cgPoint, &position).map {
                AXUIElementSetAttributeValue(target.window, kAXPositionAttribute as CFString, $0)
            }
            await pause(200)
            checks["fixtureMovedForSafetyCheck"] = moved == .success
            do { _ = try WorkspaceWindowTarget.capture(on: id); checks["rejectsMainDisplayWindow"] = false }
            catch { checks["rejectsMainDisplayWindow"] = true }
            do { try target.perform(.minimize); checks["revalidatesMovedWindow"] = false }
            catch { checks["revalidatesMovedWindow"] = true }
            let controller = WorkspaceController()
            controller.launcher.show(on: id)
            controller.performWorkspaceWindowOperation(.minimize, target: target)
            checks["failedMinimizeDoesNotOpenApplications"] = !controller.launcher.isExpanded
            checks["failedMinimizeShowsNonblockingFeedback"] = controller.launcher.snapshot()["feedbackVisible"] as? Bool == true && controller.launcher.snapshot()["feedbackIgnoresMouse"] as? Bool == true
            controller.stop()
            let selectedMain = axApplicationWindow(pid: target.application.processIdentifier, workspaceBounds: CGDisplayBounds(id))
            checks["selectsExistingMainDisplayWindow"] = selectedMain.map { CFEqual($0, target.window) } == true
            let placed = try await presentWorkspaceApplication(target.application, on: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: selectedMain)
            checks["movesCapturedMainWindowToWorkspace"] = axFrame(placed).map { isWorkspaceWindowFrame($0, in: CGDisplayBounds(id)) } == true
            checks["doesNotForceFullScreen"] = axValue(placed, "AXFullScreen") as? Bool != true
            try await target.sendToMainDisplay()
            checks["returnClampsTallWindowToMain"] = axFrame(placed).map { CGDisplayBounds(CGMainDisplayID()).contains($0) } == true
            checks["secondReturnLeavesMainSiblingUnchanged"] = fixtureState()["mainSiblingFrame"] as? String == siblingFrame
            _ = try await placeApplication(target.application, on: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: placed)
            if desktopArgument("--fixture-minimum-width") != nil {
                checks["acceptsMinimumWidthConstraint"] = (axFrame(placed)?.width ?? 0) > CGDisplayBounds(id).width
                checks["reportsMinimumWidthConstraint"] = workspacePlacementMessage(placed, in: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset).contains("最小窗口尺寸")
            }
            var customSize = CGSize(width: 920, height: 500)
            if let value = AXValueCreate(.cgSize, &customSize) { AXUIElementSetAttributeValue(placed, kAXSizeAttribute as CFString, value) }
            await pause(200)
            let beforeRepeat = axFrame(placed)
            _ = try await presentWorkspaceApplication(target.application, on: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: placed)
            checks["reopeningKeepsWindowSize"] = axFrame(placed) == beforeRepeat
            launcher.onZoomApplication = { [weak self] action in
                if !performAppZoomShortcut(action, targetPID: target.application.processIdentifier) {
                    self?.result["zoomError"] = "fixture menu shortcut not found"
                }
            }
            launcher.expand()
            await selectMenu(true)
            if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]] {
                if let plus = buttons.first(where: { $0["title"] as? String == "⌘＋" }) { await click(plus) }
                if let minus = buttons.first(where: { $0["title"] as? String == "⌘－" }) { await click(minus) }
                if let reset = buttons.first(where: { $0["title"] as? String == "⌘0 还原" }) { await click(reset) }
            }
            checks["realApplicationZoomIn"] = fixtureState()["zoomIn"] as? Int == 1
            checks["realApplicationZoomOut"] = fixtureState()["zoomOut"] as? Int == 1
            checks["realApplicationZoomReset"] = fixtureState()["zoomReset"] as? Int == 1
            var fitTask: Task<Void, Never>?
            launcher.onFitWindow = { [weak self] in
                self?.result["fixtureFitButtonInvocations"] = (self?.result["fixtureFitButtonInvocations"] as? Int ?? 0) + 1
                fitTask = Task { @MainActor in
                    do {
                        try target.validate()
                        _ = try await placeApplication(target.application, on: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: target.window)
                    } catch { self?.result["fitError"] = error.localizedDescription }
                }
            }
            if let fit = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "适配窗口" }) { await click(fit) }
            await fitTask?.value
            checks["realFitWorksWhileExpanded"] = await waitFor {
                launcher.isExpanded && abs((axFrame(target.window)?.height ?? 0) - (CGDisplayBounds(id).height - 42 - WorkspaceLauncher.applicationBottomInset)) < 8
            }
            launcher.onMinimizeWindow = { [weak self] in
                do { try target.perform(.minimize) } catch { self?.result["minimizeError"] = error.localizedDescription }
            }
            if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
               let minimize = buttons.first(where: { $0["title"] as? String == "最小化" }) { await click(minimize) }
            await pause(700)
            checks["realWindowMinimized"] = fixtureState()["minimized"] as? Bool == true
            let minimizedWindow = axWorkspaceWindow(pid: target.application.processIdentifier, on: CGDisplayBounds(id))
            checks["findsMinimizedWorkspaceWindow"] = minimizedWindow != nil
            _ = try await placeApplication(target.application, on: CGDisplayBounds(id), bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: minimizedWindow)
            await pause(350)
            checks["realWindowRestored"] = fixtureState()["minimized"] as? Bool == false && fixtureState()["visible"] as? Bool == true
            target.application.activate(options: [])
            AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
            for _ in 0..<15 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.application.processIdentifier { break }
                await pause(100)
            }
            result["fixtureFrontmostBeforeClose"] = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            result["fixtureFrameBeforeClose"] = axFrame(target.window).map { NSStringFromRect($0) } ?? ""
            let closeTarget = try WorkspaceWindowTarget.capture(on: id)
            guard closeTarget.application.processIdentifier == fixture?.processIdentifier else { throw desktopError("关闭目标不是专用空窗口") }
            launcher.onCloseWindow = { [weak self] in
                self?.result["fixtureCloseButtonInvocations"] = (self?.result["fixtureCloseButtonInvocations"] as? Int ?? 0) + 1
                do { try closeTarget.perform(.close) } catch { self?.result["closeError"] = error.localizedDescription }
            }
            if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
               let close = buttons.first(where: { $0["title"] as? String == "关闭窗口" }) { await click(close) }
            checks["realCloseButtonInvokedOnce"] = result["fixtureCloseButtonInvocations"] as? Int == 1
            checks["realWindowClosed"] = await waitFor { fixtureState()["closeRequested"] as? Bool == true && fixtureState()["visible"] as? Bool == false }
            checks["closeDoesNotQuitApplication"] = fixture?.isRunning == true
            _ = target.application.terminate()
            await pause(350)
            if fixture?.isRunning == true { throw desktopError("关闭测试进程未正常退出") }
            fixture = try await startFixture()
            launcher.onPrepareQuitApplication = { [weak self] in
                do {
                    let captured = try WorkspaceWindowTarget.capture(on: id)
                    guard captured.application.processIdentifier == fixture?.processIdentifier else { throw desktopError("退出目标不是专用空窗口") }
                    return WorkspaceQuitAction(applicationName: "测试窗口") { [weak self] in
                        do { try captured.perform(.quit) } catch { self?.result["quitError"] = error.localizedDescription }
                    }
                } catch {
                    self?.result["quitError"] = error.localizedDescription
                    return nil
                }
            }
            launcher.expand()
            await selectMenu(true)
            let started = Date()
            if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
               let quit = buttons.first(where: { $0["title"] as? String == "退出应用…" }) { await click(quit) }
            checks["realQuitConfirmationOpensPromptly"] = Date().timeIntervalSince(started) < 1
            checks["realQuitWaitsForConfirmation"] = fixture?.isRunning == true && launcher.snapshot()["confirmingQuit"] as? Bool == true
            if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
               let confirm = buttons.first(where: { $0["title"] as? String == "确认退出" }) { await click(confirm) }
            for _ in 0..<30 {
                if fixture?.isRunning == false { break }
                await pause(100)
            }
            result["quitFixtureState"] = fixtureState()
            result["quitFixtureStillRunning"] = fixture?.isRunning ?? false
            checks["realApplicationNormalQuit"] = fixtureState()["terminateRequested"] as? Bool == true && fixture?.isRunning == false
        } catch {
            checks["realWindowOperationsCompleted"] = false
            result["windowOperationsError"] = error.localizedDescription
        }
    }

    private func checkMinimizeAndSwitch(on id: CGDirectDisplayID, directory: URL) async {
        guard let fixturePath = desktopArgument("--window-fixture") else { return }
        let original = NSWorkspace.shared.frontmostApplication
        var fixtures: [NSRunningApplication] = []
        let actions = WorkspaceWindowActions(launcher: launcher, displayID: { id })
        defer {
            actions.stop()
            for fixture in fixtures where fixture.isRunning { fixture.terminate() }
            original?.activate(options: [])
        }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<40 { if condition() { return true }; await pause(50) }
            return condition()
        }
        func start(_ name: String) async throws -> WorkspaceWindowTarget {
            var arguments = [String(id), directory.appendingPathComponent(name + ".json").path, "--main-window"]
            if name == "switch-second" { arguments.append("--different-accessibility-title") }
            let fixture = try await openFixture(path: fixturePath, arguments: arguments)
            fixtures.append(fixture)
            guard await wait({ NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier &&
                (try? WorkspaceWindowTarget.captureVisible(on: id))?.application.processIdentifier == fixture.processIdentifier }) else {
                throw desktopError("切换测试窗口未显示在最前面")
            }
            return try WorkspaceWindowTarget.capture(on: id)
        }
        func clickBar(_ title: String) async throws {
            guard let info = (launcher.snapshot()["barButtons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == title }) else {
                throw desktopError("缺少应用栏按钮：\(title)")
            }
            await click(info)
        }
        func topPID() -> pid_t? { (try? WorkspaceWindowTarget.captureVisible(on: id))?.application.processIdentifier }
        do {
            launcher.collapse()
            let first = try await start("switch-first")
            actions.remember(first)
            let second = try await start("switch-second")
            actions.remember(second)
            let secondElement = AXUIElementCreateApplication(second.application.processIdentifier)
            guard let sibling = (axValue(secondElement, kAXWindowsAttribute) as? [AXUIElement])?.first(where: {
                axFrame($0).map { !isWorkspaceWindowFrame($0, in: CGDisplayBounds(id)) } == true
            }) else { throw desktopError("切换测试缺少主屏同应用窗口") }
            let cgWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let visibleInfo = cgWindows.first { info in
                guard info[kCGWindowOwnerPID as String] as? pid_t == second.application.processIdentifier,
                      let data = info[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: data as CFDictionary) else { return false }
                return isWorkspaceWindowFrame(frame, in: CGDisplayBounds(id))
            }
            checks["fixtureHasDifferentWindowServerAndAXTitles"] = visibleInfo?[kCGWindowName as String] as? String != axValue(second.window, kAXTitleAttribute) as? String
            if let frame = axFrame(second.window) {
                let windows = [second.window, sibling]
                checks["uniqueFrameMatchesDifferentTitle"] = axWindowMatchingVisibleFrame(frame, title: "不同的浏览器标题", windows: windows).map { CFEqual($0, second.window) } == true
                checks["uniqueFrameMatchesMissingTitle"] = axWindowMatchingVisibleFrame(frame, title: nil, windows: windows).map { CFEqual($0, second.window) } == true
                checks["wrongFrameDoesNotMatchByTitle"] = axWindowMatchingVisibleFrame(frame.offsetBy(dx: 20, dy: 0), title: axValue(second.window, kAXTitleAttribute) as? String, windows: windows) == nil
            }
            let siblingFrame = axFrame(sibling)
            let cursor = CGEvent(source: nil)?.location
            let frames = [axFrame(first.window), axFrame(second.window)]
            checks["workspaceActionsRunWithHostInBackground"] = !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid()
            _ = try await presentWorkspaceApplication(first.application, on: CGDisplayBounds(id),
                bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: first.window)
            checks["openingExistingWorkspaceAppBringsItAboveOtherApp"] = topPID() == first.application.processIdentifier && NSWorkspace.shared.frontmostApplication?.processIdentifier == first.application.processIdentifier
            actions.remember(first)
            _ = try await presentWorkspaceApplication(second.application, on: CGDisplayBounds(id),
                bottomInset: WorkspaceLauncher.applicationBottomInset, preferredWindow: second.window)
            checks["openingSecondWorkspaceAppBringsItAboveFirst"] = topPID() == second.application.processIdentifier && NSWorkspace.shared.frontmostApplication?.processIdentifier == second.application.processIdentifier
            checks["openingExistingWorkspaceAppsPreservesFrames"] = frames == [axFrame(first.window), axFrame(second.window)]
            actions.remember(second)
            launcher.onSwitchPreviousApplication = { [weak self] in
                self?.result["fixtureSwitchButtonInvocations"] = (self?.result["fixtureSwitchButtonInvocations"] as? Int ?? 0) + 1
                actions.switchToPreviousApplication()
            }
            launcher.onMinimizeWindow = { [weak self] in
                // Refuse to run a destructive fixture action if a user's window
                // has become the top workspace window between test steps.
                guard let pid = topPID(), fixtures.contains(where: { $0.processIdentifier == pid }) else {
                    self?.checks["fixtureMinimizeTargetSafe"] = false; return
                }
                actions.perform(.minimize)
            }
            await pause(200)
            try await clickBar("切换")
            checks["switchReturnsToPreviousWorkspaceApp"] = await wait { !actions.isSwitching && topPID() == first.application.processIdentifier && NSWorkspace.shared.frontmostApplication?.processIdentifier == first.application.processIdentifier }
            guard checks["switchReturnsToPreviousWorkspaceApp"] == true else { throw desktopError("未切回第一个专用窗口") }
            try await clickBar("切换")
            checks["switchTogglesBackToCurrentWorkspaceApp"] = await wait { !actions.isSwitching && topPID() == second.application.processIdentifier && NSWorkspace.shared.frontmostApplication?.processIdentifier == second.application.processIdentifier }
            guard checks["switchTogglesBackToCurrentWorkspaceApp"] == true else { throw desktopError("未切回第二个专用窗口") }
            checks["switchPreservesBothWindowFrames"] = frames == [axFrame(first.window), axFrame(second.window)]
            checks["switchPreservesMainSibling"] = axFrame(sibling) == siblingFrame && axValue(sibling, kAXMinimizedAttribute) as? Bool != true
            AXUIElementPerformAction(sibling, kAXRaiseAction as CFString)
            checks["mainSiblingGetsFocusForMinimizeTest"] = await wait {
                axWindow(pid: second.application.processIdentifier).map { CFEqual($0, sibling) } == true
            }
            checks["visibleSelectionIgnoresMainDisplayFocus"] = topPID() == second.application.processIdentifier
            try await clickBar("最小化")
            checks["minimizeWorksWithMainDisplayFocus"] = await wait { axValue(second.window, kAXMinimizedAttribute) as? Bool == true }
            checks["minimizeLeavesMainSiblingVisible"] = axFrame(sibling) == siblingFrame && axValue(sibling, kAXMinimizedAttribute) as? Bool != true
            checks["successfulMinimizeKeepsMenuCollapsed"] = !launcher.isExpanded
            try await clickBar("最小化")
            checks["rapidSecondMinimizeDoesNotMinimizeUnderlyingApp"] = axValue(first.window, kAXMinimizedAttribute) as? Bool != true
            try await clickBar("切换")
            checks["switchRestoresPreviouslyMinimizedApp"] = await wait { !actions.isSwitching && topPID() == second.application.processIdentifier && axValue(second.window, kAXMinimizedAttribute) as? Bool == false }
            checks["restoringPreviousAppKeepsFrame"] = axFrame(second.window) == frames[1]
            launcher.expand()
            if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
            checks["searchFocusReadyForMinimizeTest"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == true
            await pause(650)
            try await clickBar("最小化")
            checks["minimizeWorksWhileSearchHasFocus"] = await wait { axValue(second.window, kAXMinimizedAttribute) as? Bool == true }
            checks["minimizeClosesSearchWithoutOpeningApplications"] = !launcher.isExpanded && launcher.snapshot()["searching"] as? Bool == false
            try await clickBar("切换")
            checks["switchRestoresAppAfterSearchMinimize"] = await wait { !actions.isSwitching && topPID() == second.application.processIdentifier }
            try await first.sendToMainDisplay()
            launcher.collapse()
            await pause(650)
            checks["staleTargetOperationRejected"] = !actions.perform(.minimize, target: first)
            checks["staleTargetFailureKeepsMenuCollapsed"] = !launcher.isExpanded && launcher.snapshot()["feedbackVisible"] as? Bool == true
            let returnedFrame = axFrame(first.window)
            do {
                try await activateWorkspaceWindow(first.application, window: first.window, on: CGDisplayBounds(id))
                checks["activationRejectsWindowMovedToMain"] = false
            } catch { checks["activationRejectsWindowMovedToMain"] = true }
            checks["failedActivationPreservesMainWindow"] = axFrame(first.window) == returnedFrame && axValue(first.window, kAXMinimizedAttribute) as? Bool != true
            let before = topPID()
            try await clickBar("切换")
            await pause(350)
            checks["switchRejectsPreviousWindowMovedToMain"] = topPID() == before && axValue(first.window, kAXMinimizedAttribute) as? Bool != true && !launcher.isExpanded
            checks["windowActionsKeepPhysicalPointer"] = CGEvent(source: nil)?.location == cursor
        } catch {
            checks["minimizeAndSwitchOperationsCompleted"] = false
            result["minimizeAndSwitchError"] = error.localizedDescription
        }
    }

    @objc private func tickQuitHeartbeat() { quitHeartbeat += 1 }

    private func checkApplicationOpening(on id: CGDirectDisplayID, directory: URL) async {
        guard let fixturePath = desktopArgument("--window-fixture") else { return }
        let source = URL(fileURLWithPath: fixturePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let original = NSWorkspace.shared.frontmostApplication
        var applications: [NSRunningApplication] = []
        var bundles: [URL] = []
        defer {
            let owned = NSWorkspace.shared.runningApplications.filter { application in
                bundles.contains { $0.resolvingSymlinksInPath().path == application.bundleURL?.resolvingSymlinksInPath().path }
            }
            for application in applications+owned where !application.isTerminated { application.terminate() }
            for bundle in bundles {
                let unregister = Process()
                unregister.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
                unregister.arguments = ["-u", bundle.path]
                try? unregister.run(); unregister.waitUntilExit()
                try? FileManager.default.removeItem(at: bundle)
            }
            original?.activate(options: [])
        }
        func makeBundle(_ name: String, ignoreReopen: Bool = false, oversized: Bool = false, desktopArea: Bool = false) throws -> (URL, URL) {
            let bundle = directory.appendingPathComponent(name+".app")
            let state = directory.appendingPathComponent(name+"-state.json")
            try FileManager.default.copyItem(at: source, to: bundle)
            bundles.append(bundle)
            let plist = bundle.appendingPathComponent("Contents/Info.plist")
            var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
            info["CFBundleIdentifier"] = "com.kozono.loupe.fixture.open."+UUID().uuidString.lowercased()
            info["WorkspaceFixtureDisplayID"] = CGMainDisplayID()
            info["WorkspaceFixtureStatePath"] = state.path
            info["WorkspaceFixtureInitialWindowDelay"] = ignoreReopen ? 0 : 1.2
            info["WorkspaceFixtureIgnoreReopen"] = ignoreReopen
            if desktopArea { info["WorkspaceFixtureNonWindowDisplayID"] = id }
            if oversized {
                info["WorkspaceFixtureMinimumWidth"] = CGDisplayBounds(id).width+280
                info["WorkspaceFixtureClampOversizedPosition"] = true
            }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
            let signing = Process()
            signing.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            signing.arguments = ["--force", "--sign", "-", "--identifier", info["CFBundleIdentifier"] as! String, bundle.path]
            signing.standardError = FileHandle.nullDevice
            try signing.run(); signing.waitUntilExit()
            guard signing.terminationStatus == 0 else { throw desktopError("专用打开测试窗口签名失败") }
            return (bundle, state)
        }
        func reopenCount(_ state: URL) -> Int {
            guard let data = try? Data(contentsOf: state),
                  let info = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return -1 }
            return info["reopenRequests"] as? Int ?? -1
        }
        do {
            let bounds = CGDisplayBounds(id)
            let (bundle, state) = try makeBundle("Opening Fixture", desktopArea: true)
            let opened = try await openWorkspaceApplication(at: bundle, on: bounds)
            applications.append(opened.application)
            let exposedWindows = axValue(AXUIElementCreateApplication(opened.application.processIdentifier),kAXWindowsAttribute) as? [AXUIElement] ?? []
            checks["openingFixtureExposesDesktopScrollArea"] = exposedWindows.contains { axValue($0,kAXRoleAttribute) as? String == kAXScrollAreaRole && axFrame($0).map { isWorkspaceWindowFrame($0,in:bounds) } == true }
            checks["workspaceSelectionRejectsNonWindowEntries"] = axWorkspaceWindow(pid:opened.application.processIdentifier,on:bounds) == nil
            checks["freshLaunchWaitsForDelayedWindow"] = axValue(opened.window,kAXRoleAttribute) as? String == kAXWindowRole
            result["openingRequestedBundle"] = bundle.path
            result["openingActualBundle"] = opened.application.bundleURL?.path ?? "missing"
            checks["freshLaunchUsesRequestedApplication"] = opened.application.bundleURL?.resolvingSymlinksInPath().path == bundle.resolvingSymlinksInPath().path
            let window = try await presentWorkspaceApplication(opened.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:opened.window)
            checks["freshLaunchMovesWindowToWorkspace"] = axFrame(window).map { isWorkspaceWindowFrame($0,in:bounds) } == true
            let frame = axFrame(window), reopens = reopenCount(state)
            let reused = try await openWorkspaceApplication(at:bundle,on:bounds)
            _ = try await presentWorkspaceApplication(reused.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:reused.window)
            checks["existingApplicationOpenReusesProcess"] = reused.application.processIdentifier == opened.application.processIdentifier
            checks["existingApplicationOpenReusesWindow"] = CFEqual(reused.window,window)
            checks["existingApplicationOpenKeepsSize"] = axFrame(window) == frame
            checks["existingApplicationOpenAvoidsReopenEvent"] = reopenCount(state) == reopens
            let target = WorkspaceWindowTarget(application:opened.application,window:window,displayID:id)
            try target.perform(.minimize)
            await pause(250)
            let minimized = try await openWorkspaceApplication(at:bundle,on:bounds)
            _ = try await presentWorkspaceApplication(minimized.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:minimized.window)
            checks["openingMinimizedApplicationRestoresSameWindow"] = CFEqual(minimized.window,window) && axValue(window,kAXMinimizedAttribute) as? Bool != true && axFrame(window)?.size == frame?.size
            try target.perform(.close)
            checks["windowlessFixtureHasNoWindow"] = await waitFor { axApplicationWindow(pid:opened.application.processIdentifier) == nil }
            let beforeReopen = reopenCount(state)
            let reopened = try await openWorkspaceApplication(at:bundle,on:bounds)
            let restored = try await presentWorkspaceApplication(reopened.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:reopened.window)
            checks["windowlessOpenDeliversReopenEvent"] = reopenCount(state) > beforeReopen
            checks["windowlessOpenKeepsOriginalProcess"] = reopened.application.processIdentifier == opened.application.processIdentifier
            checks["windowlessOpenCreatesVisibleWorkspaceWindow"] = axFrame(restored).map { isWorkspaceWindowFrame($0,in:bounds) } == true && (try? WorkspaceWindowTarget.captureVisible(on:id).application.processIdentifier) == opened.application.processIdentifier
            if checks["windowlessOpenCreatesVisibleWorkspaceWindow"] != true {
                var observations: [[String: Any]] = []
                for _ in 0..<6 {
                    let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
                    observations.append([
                        "axFrame": axFrame(restored).map { NSStringFromRect($0) } ?? "missing",
                        "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0,
                        "expectedPID": opened.application.processIdentifier,
                        "visiblePID": (try? WorkspaceWindowTarget.captureVisible(on:id).application.processIdentifier) ?? 0,
                        "windowServerFrames": records.filter { $0[kCGWindowOwnerPID as String] as? pid_t == opened.application.processIdentifier }.compactMap { $0[kCGWindowBounds as String] }
                    ])
                    await pause(50)
                }
                result["windowlessVisibilityFailureObservations"] = observations
            }
            let (ignoringBundle, _) = try makeBundle("Windowless Fixture",ignoreReopen:true)
            let ignoring = try await openWorkspaceApplication(at:ignoringBundle,on:bounds)
            applications.append(ignoring.application)
            let ignoringWindow = try await presentWorkspaceApplication(ignoring.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:ignoring.window)
            try WorkspaceWindowTarget(application:ignoring.application,window:ignoringWindow,displayID:id).perform(.close)
            checks["ignoringReopenFixtureHasNoWindow"] = await waitFor { axApplicationWindow(pid:ignoring.application.processIdentifier) == nil }
            let canceled = Task { @MainActor in try await openWorkspaceApplication(at:ignoringBundle,on:bounds) }
            await pause(200); canceled.cancel()
            do { _ = try await canceled.value; checks["windowlessOpenSupportsCancellation"] = false }
            catch is CancellationError { checks["windowlessOpenSupportsCancellation"] = true }
            catch { checks["windowlessOpenSupportsCancellation"] = false }
            do { _ = try await openWorkspaceApplication(at:ignoringBundle,on:bounds); checks["windowlessOpenReportsMissingWindow"] = false }
            catch { checks["windowlessOpenReportsMissingWindow"] = error.localizedDescription.contains("没有可用窗口") }
            checks["windowlessFailureDoesNotRelaunchOrQuit"] = !ignoring.application.isTerminated && NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == ignoringBundle.resolvingSymlinksInPath().path }.count == 1
            let (oversizedBundle, _) = try makeBundle("Oversized Fixture",oversized:true)
            let oversized = try await openWorkspaceApplication(at:oversizedBundle,on:bounds)
            applications.append(oversized.application)
            let oversizedWindow = try await presentWorkspaceApplication(oversized.application,on:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset,preferredWindow:oversized.window)
            checks["oversizedWindowClampedToDisplayEdgeIsAccepted"] = axFrame(oversizedWindow).map { $0.width > bounds.width && abs($0.minX-bounds.minX)<3 } == true
            checks["oversizedWindowIsActuallyPresented"] = (try? WorkspaceWindowTarget.captureVisible(on:id).application.processIdentifier) == oversized.application.processIdentifier && NSWorkspace.shared.frontmostApplication?.processIdentifier == oversized.application.processIdentifier
            checks["oversizedWindowPlacementReportsMinimumSize"] = workspacePlacementMessage(oversizedWindow,in:bounds,bottomInset:WorkspaceLauncher.applicationBottomInset).contains("最小窗口尺寸")
        } catch {
            checks["applicationOpeningChecksCompleted"] = false
            result["applicationOpeningError"] = error.localizedDescription
        }
    }

    private func run() async {
        guard let idText = desktopArgument("--launcher-probe"), let id = UInt32(idText),
              CGDisplayIsActive(id) != 0, id != CGMainDisplayID(),
              let path = desktopArgument("--probe-output") else { NSApp.terminate(nil); return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        result["probePID"] = getpid()
        let previousApplication = NSWorkspace.shared.frontmostApplication
        var focusFixture: NSRunningApplication?
        defer {
            if let focusFixture, focusFixture.isRunning { focusFixture.terminate() }
            previousApplication?.activate(options: [])
        }
        // A disposable regular app provides stable focus for search tests.
        // The probe itself is an accessory app and may be reported frontmost
        // during startup; a user's transient app is not a reliable baseline.
        if let fixturePath = desktopArgument("--window-fixture") {
            do {
                let process = try await openFixture(path: fixturePath, arguments: [String(id), directory.appendingPathComponent("focus-fixture-state.json").path])
                focusFixture = process
                for _ in 0..<30 {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == process.processIdentifier { break }
                    await pause(100)
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == process.processIdentifier else { throw desktopError("焦点测试窗口未获得前台") }
                checks["stableFocusFixtureReady"] = true
            } catch {
                if let focusFixture, focusFixture.isRunning { focusFixture.terminate() }
                checks["stableFocusFixtureReady"] = false
                result["focusFixtureError"] = error.localizedDescription
            }
        }
        let beforeDisplays = NSScreen.screens.map {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        launcher.onOpenApplication = { [weak self] _ in self?.opened += 1 }
        launcher.onFitWindow = { [weak self] in self?.fitted += 1 }
        launcher.onMinimizeWindow = { [weak self] in self?.minimized += 1 }
        launcher.onSwitchPreviousApplication = { [weak self] in self?.switched += 1 }
        launcher.onCloseWindow = { [weak self] in self?.closed += 1 }
        launcher.onSendWindowToMainDisplay = { [weak self] in self?.returned += 1 }
        launcher.onZoomApplication = { [weak self] action in self?.zoomActions.append(action) }
        launcher.onMoveCurrentApplication = { [weak self] in self?.moved += 1 }
        launcher.onPrepareQuitApplication = { [weak self] in
            guard let self else { return nil }
            let captured = quitTarget
            return WorkspaceQuitAction(applicationName: captured) { [weak self] in self?.quitInvokedTarget = captured }
        }
        launcher.show(on: id)
        await pause(350)
        let initial = launcher.snapshot()
        result["initial"] = initial
        if CommandLine.arguments.contains("--interface-only") {
            await checkInterfaceSettings(on: id, directory: directory)
            result["checks"] = checks; result["passed"] = checks.values.allSatisfy { $0 }
            result["final"] = launcher.snapshot()
            launcher.stop(); probeDefaults.removePersistentDomain(forName: probeSuite)
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: directory.appendingPathComponent("probe-result.json"))
            }
            NSApp.terminate(nil); return
        }
        if let buttons = initial["buttons"] as? [[String: Any]] {
            checks["compactTitlesFit"] = buttons.count == 3 && buttons.allSatisfy { $0["contentFits"] as? Bool == true }
            checks["compactButtonsFillWidth"] = buttons.reduce(0.0) { $0 + ($1["width"] as? Double ?? 0) } >= 360
            checks["compactTouchHeight"] = buttons.allSatisfy { $0["height"] as? Double == 56 }
        }
        checks["compactBarUsesShortWidth"] = NSRectFromString(initial["barFrame"] as? String ?? "").width == 440
        result["inputMethod"] = "Isolated AppKit window events; OPPO input requires phone acceptance"
        checks["visibleOnExistingDisplay"] = initial["visible"] as? Bool == true && initial["displayID"] as? UInt32 == id
        checks["cannotBecomeKey"] = initial["canBecomeKey"] as? Bool == false
        if let buttons = initial["buttons"] as? [[String: Any]], let expand = buttons.first {
            await click(expand)
        }
        checks["windowClickExpands"] = launcher.isExpanded
        checks["expandKeepsFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost
        result["expanded"] = launcher.snapshot()
        checkBarLayout("expanded", against: initial)
        await checkBarHandlers("expanded")
        await checkSecondaryWindowHandlers()
        fitted = 0; minimized = 0; closed = 0
        if let toggle = (initial["barButtons"] as? [[String: Any]])?.first { await click(toggle) }
        checks["samePositionSecondClickCollapses"] = !launcher.isExpanded && launcher.snapshot()["overlayVisible"] as? Bool == false
        checks["collapseRestoresApplicationLabel"] = (launcher.snapshot()["barButtons"] as? [[String: Any]])?.first?["title"] as? String == "应用"
        if let toggle = (initial["barButtons"] as? [[String: Any]])?.first { await click(toggle) }
        checks["samePositionThirdClickExpands"] = launcher.isExpanded
        await selectMenu(true)
        checks["compactHasThreeControls"] = (initial["buttons"] as? [[String: Any]])?.compactMap { $0["title"] as? String } == ["应用", "切换", "最小化"]
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]] {
            for title in ["⌘＋", "⌘－", "⌘0 还原"] {
                if let button = buttons.first(where: { $0["title"] as? String == title }) { await click(button) }
            }
        }
        checks["secondaryZoomButtonsCallHandlers"] = zoomActions == [16, 17, 18]
        await capture("expanded.png", directory: directory)
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let move = buttons.first(where: { $0["title"] as? String == "移入当前 App" }) { await click(move) }
        checks["moveCurrentApplicationCallsHandler"] = moved == 1
        await selectMenu(false)
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let app = buttons.first(where: { ($0["app"] as? String)?.isEmpty == false }) {
            await click(app)
        }
        checks["windowAppClickCallsHandler"] = opened == 1
        checks["appClickCollapses"] = !launcher.isExpanded
        checks["appClickKeepsFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost
        launcher.expand()
        let searchStarted = Date()
        if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
        checks["moreApplicationsReturnsPromptly"] = Date().timeIntervalSince(searchStarted) < 1
        checks["moreOpensSearchPanel"] = launcher.snapshot()["searching"] as? Bool == true
        checks["searchGetsKeyboardFocus"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == true
        checks["searchHasLargeTouchInput"] = launcher.snapshot()["searchInputBoxHeight"] as? Double == 64 && launcher.snapshot()["searchFieldFontSize"] as? Double == 22
        checkBarLayout("search", against: initial)
        result["searchBeforeBarClick"] = launcher.snapshot()
        await checkBarHandlers("search")
        result["searchAfterBarClick"] = launcher.snapshot()
        checks["barClicksKeepSearchFocus"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == true
        fitted = 0; minimized = 0; closed = 0
        quitHeartbeat = 0
        let searchHeartbeat = Timer(timeInterval: 0.01, target: self, selector: #selector(tickQuitHeartbeat), userInfo: nil, repeats: true)
        RunLoop.main.add(searchHeartbeat, forMode: .default)
        await pause(180)
        searchHeartbeat.invalidate()
        checks["searchKeepsDefaultRunLoopAlive"] = quitHeartbeat >= 3
        result["defaultTimerTicksDuringSearch"] = quitHeartbeat
        launcher.sendProbeSearchKey("f", keyCode: 3)
        await pause(80)
        checks["searchAcceptsActualKeyEvent"] = launcher.snapshot()["searchText"] as? String == "f"
        checks["typingDoesNotAutoOpenApp"] = opened == 1 && launcher.snapshot()["searching"] as? Bool == true
        for _ in 0..<20 {
            if launcher.snapshot()["catalogReady"] as? Bool == true { break }
            await pause(100)
        }
        launcher.setProbeSearchText("zzzz_loupe_no_such_app_9327")
        checks["searchNoMatchShowsNoAppButtons"] = (launcher.snapshot()["buttons"] as? [[String: Any]])?.allSatisfy { ($0["app"] as? String)?.isEmpty != false } == true
        launcher.setProbeSearchText("fInDeR")
        await pause(100)
        let matches = (launcher.snapshot()["buttons"] as? [[String: Any]])?.filter { ($0["app"] as? String)?.isEmpty == false } ?? []
        checks["searchMatchesEnglishBundleName"] = matches.contains { ($0["app"] as? String)?.hasSuffix("/Finder.app") == true }
        checks["searchLimitsResultCount"] = matches.count <= 6
        checks["searchFilteringKeepsKeyboardFocus"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == true
        await capture("search.png", directory: directory)
        if let match = matches.first { await click(match) }
        checks["searchSelectionUsesOpenHandler"] = opened == 2
        checks["searchSelectionRestoresNonKeyPanel"] = launcher.snapshot()["searching"] as? Bool == false && launcher.snapshot()["canBecomeKey"] as? Bool == false
        result["afterSearchSelection"] = launcher.snapshot()
        checks["searchSelectionRestoresPreviousApp"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost
        launcher.expand()
        if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
        launcher.sendProbeSearchKey("", keyCode: 53)
        await pause(100)
        checks["escapeReturnsFromSearch"] = launcher.snapshot()["searching"] as? Bool == false && launcher.isExpanded
        if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
        if let toggle = (initial["barButtons"] as? [[String: Any]])?.first { await click(toggle) }
        checks["barToggleClosesSearchAndOverlay"] = !launcher.isExpanded && launcher.snapshot()["searching"] as? Bool == false && launcher.snapshot()["overlayVisible"] as? Bool == false
        result["afterSearchToggle"] = launcher.snapshot()
        checks["barToggleReleasesSearchFocus"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == false && NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost
        launcher.expand()
        let preferences = WorkspaceAppPreferences(defaults: probeDefaults)
        let installed = DesktopApplication.installed().filter { !["com.kozono.loupe.host", "com.kozono.loupe.demo"].contains(Bundle(url: $0.url)?.bundleIdentifier ?? "") }
        if installed.count >= 9 {
            do {
                for index in 0..<4 { try preferences.set(installed[index].url, at: index) }
                launcher.refreshApplications()
                let fourPinHeight = NSRectFromString(launcher.snapshot()["overlayFrame"] as? String ?? "").height
                for index in 4..<6 { try preferences.set(installed[index].url, at: index) }
                checks["sixPinsPersistInSharedStore"] = WorkspaceAppPreferences(defaults: probeDefaults).pinnedURLs.count == 6
                do { try preferences.set(installed[6].url, at: 6); checks["pinCapacityEnforced"] = false } catch { checks["pinCapacityEnforced"] = true }
                do { try preferences.set(installed[0].url, at: 1); checks["duplicatePinsRejected"] = false } catch { checks["duplicatePinsRejected"] = true }
                let sections = preferences.sections(catalog: installed, recent: installed + installed)
                checks["sixPinsAndThreeUniqueRecent"] = sections.pinned.count == 6 && sections.recent.count == 3 && Set((sections.pinned + sections.recent).map { $0.url.path }).count == 9
                launcher.refreshApplications()
                let appButtons = (launcher.snapshot()["buttons"] as? [[String: Any]])?.filter { ($0["app"] as? String)?.isEmpty == false } ?? []
                checks["phonePanelHasSixPinnedAndAtMostNineUniqueApps"] = appButtons.count <= 9 && Set(appButtons.compactMap { $0["app"] as? String }).count == appButtons.count
                let pinnedPaths = Set(preferences.pinnedURLs.map(\.path))
                let pinnedButtons = appButtons.filter { pinnedPaths.contains($0["app"] as? String ?? "") }
                let pinnedRows = Dictionary(grouping: pinnedButtons, by: { $0["y"] as? Double ?? 0 })
                checks["sixPinnedButtonsUseThreeRowsOfTwo"] = pinnedButtons.count == 6 && pinnedRows.count == 3 && pinnedRows.values.allSatisfy { $0.count == 2 }
                checks["sixPinsAddOnlyOneRowToOverlay"] = NSRectFromString(launcher.snapshot()["overlayFrame"] as? String ?? "").height == fourPinHeight + 66
                checkBarLayout("sixPins", against: initial)
                checks["phoneAppsUseTwoPinnedAndThreeRecentColumns"] = appButtons.allSatisfy {
                    let minimumWidth = pinnedPaths.contains($0["app"] as? String ?? "") ? 290.0 : 194.0
                    return ($0["width"] as? Double ?? 0) >= minimumWidth && $0["height"] as? Double == 56
                }
                await capture("pinned.png", directory: directory)
                let initialOrder = preferences.pinnedURLs.map(\.path)
                try preferences.move(from: 0, to: 5)
                let reordered = Array(initialOrder.dropFirst()) + [initialOrder[0]]
                checks["pinDragMovePersistsOrder"] = WorkspaceAppPreferences(defaults: probeDefaults).pinnedURLs.map(\.path) == reordered
                launcher.refreshApplications()
                let movedButtons = (launcher.snapshot()["buttons"] as? [[String: Any]])?.compactMap { $0["app"] as? String }.filter { reordered.contains($0) } ?? []
                checks["pinMoveUpdatesLauncherOrder"] = movedButtons == reordered
                do { try preferences.move(from: -1, to: 0); checks["invalidPinMoveRejected"] = false } catch { checks["invalidPinMoveRejected"] = true }
                checks["invalidPinMoveKeepsOrder"] = preferences.pinnedURLs.map(\.path) == reordered
                try preferences.move(from: 5, to: 0)
                checks["pinMoveBackRestoresOrder"] = preferences.pinnedURLs.map(\.path) == initialOrder
                preferences.remove(at: 1)
                checks["unpinCompactsAndPersistsOrder"] = preferences.pinnedURLs.map(\.path) == [installed[0], installed[2], installed[3], installed[4], installed[5]].map { WorkspaceAppPreferences.canonical($0.url).path }
                preferences.remove(at: 4)
                launcher.refreshApplications()
                checks["fourPinsDoNotReserveEmptyThirdRow"] = preferences.pinnedURLs.count == 4 && NSRectFromString(launcher.snapshot()["overlayFrame"] as? String ?? "").height == fourPinHeight
            } catch { checks["pinConfigurationCompleted"] = false; result["pinError"] = error.localizedDescription }
        } else { checks["pinFixtureAvailable"] = false }
        launcher.expand()
        await selectMenu(true)
        let windowControlsFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0

        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let fit = buttons.first(where: { $0["title"] as? String == "适配窗口" }) {
            await click(fit)
        }
        checks["windowFitClickCallsHandler"] = fitted == 1
        checks["fitKeepsFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == windowControlsFrontmost
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]] {
            if let minimize = buttons.first(where: { $0["title"] as? String == "最小化" }) { await click(minimize) }
            if let close = buttons.first(where: { $0["title"] as? String == "关闭窗口" }) { await click(close) }
        }
        checks["minimizeClickCallsHandler"] = minimized == 1
        checks["closeClickCallsHandler"] = closed == 1
        checks["windowControlsKeepFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == windowControlsFrontmost
        launcher.expand()
        await selectMenu(true)
        let heartbeat = Timer(timeInterval: 0.02, target: self,
            selector: #selector(tickQuitHeartbeat), userInfo: nil, repeats: true)
        RunLoop.main.add(heartbeat, forMode: .default)
        let started = Date()
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let quit = buttons.first(where: { $0["title"] as? String == "退出应用…" }) { await click(quit) }
        result["quitConfirmationOpenMs"] = Date().timeIntervalSince(started) * 1000
        checks["quitButtonReturnsPromptly"] = Date().timeIntervalSince(started) < 0.6
        checks["quitWaitsForConfirmation"] = quitInvokedTarget.isEmpty && launcher.snapshot()["confirmingQuit"] as? Bool == true
        checkBarLayout("quit", against: initial)
        await checkBarHandlers("quit")
        await pause(160)
        heartbeat.invalidate()
        result["defaultTimerTicksDuringQuitConfirmation"] = quitHeartbeat
        checks["quitConfirmationKeepsDefaultRunLoopAlive"] = quitHeartbeat >= 3
        await capture("quit-confirmation.png", directory: directory)
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let cancel = buttons.first(where: { $0["title"] as? String == "取消" }) { await click(cancel) }
        checks["cancelDoesNotQuit"] = quitInvokedTarget.isEmpty && launcher.snapshot()["confirmingQuit"] as? Bool == false && launcher.isExpanded
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let quit = buttons.first(where: { $0["title"] as? String == "退出应用…" }) { await click(quit) }
        quitTarget = "changed-foreground"
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let confirm = buttons.first(where: { $0["title"] as? String == "确认退出" }) { await click(confirm) }
        checks["quitUsesCapturedTarget"] = quitInvokedTarget == "probe-app"
        launcher.onPrepareQuitApplication = { nil }
        launcher.expand()
        await selectMenu(true)
        if let buttons = launcher.snapshot()["buttons"] as? [[String: Any]],
           let quit = buttons.first(where: { $0["title"] as? String == "退出应用…" }) { await click(quit) }
        checks["quitUnavailableWithoutTarget"] = launcher.snapshot()["confirmingQuit"] as? Bool == false
        launcher.collapse()
        await capture("compact.png", directory: directory)
        if let focusFixture, focusFixture.isRunning {
            focusFixture.terminate()
            await pause(250)
        }
        await checkWindowOperations(on: id, directory: directory)
        await checkMinimizeAndSwitch(on: id, directory: directory)
        await checkApplicationOpening(on: id, directory: directory)
        launcher.expand()
        launcher.hide()
        checks["hideRemovesBothPanels"] = (launcher.snapshot()["panels"] as? [[String: Any]])?.allSatisfy { $0["visible"] as? Bool == false } == true
        checks["hideWorks"] = launcher.snapshot()["visible"] as? Bool == false
        launcher.show(on: id)
        checks["showWorks"] = launcher.snapshot()["visible"] as? Bool == true
        checks["showRestoresOnlyCompactBar"] = launcher.snapshot()["overlayVisible"] as? Bool == false && (launcher.snapshot()["buttons"] as? [[String: Any]])?.count == 3
        launcher.expand()
        if let more = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: { $0["title"] as? String == "更多应用" }) { await click(more) }
        launcher.hide()
        checks["hideSearchReleasesKeyboardFocus"] = launcher.snapshot()["searchHasKeyboardFocus"] as? Bool == false && (launcher.snapshot()["panels"] as? [[String: Any]])?.allSatisfy { $0["visible"] as? Bool == false } == true
        launcher.show(on: id)
        let afterDisplays = NSScreen.screens.map {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        }
        checks["displayListUnchanged"] = beforeDisplays == afterDisplays
        result["final"] = launcher.snapshot()
        result["checks"] = checks
        result["passed"] = checks.values.allSatisfy { $0 }
        result["beforeDisplays"] = beforeDisplays
        result["afterDisplays"] = afterDisplays
        launcher.stop()
        checks["stopRemovesPanel"] = launcher.snapshot()["visible"] as? Bool == false
        checks["stopRemovesBothPanels"] = (launcher.snapshot()["panels"] as? [[String: Any]])?.isEmpty == true
        launcher.show(on: id)
        checks["showAfterStopCreatesFreshBar"] = launcher.snapshot()["visible"] as? Bool == true && launcher.snapshot()["overlayVisible"] as? Bool == false && (launcher.snapshot()["barButtons"] as? [[String: Any]])?.count == 3
        launcher.stop()
        result["checks"] = checks
        result["passed"] = checks.values.allSatisfy { $0 }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("probe-result.json"))
        }
        probeDefaults.removePersistentDomain(forName: probeSuite)
        print("launcher probe: \(checks.values.allSatisfy { $0 } ? "PASS" : "FAIL")")
        NSApp.terminate(nil)
    }
}
