import AppKit
import ApplicationServices

@MainActor
extension WorkspaceController {
    func runWorkspaceLifecycleTest(output: URL) async {
        let defaults = UserDefaults.standard
        let keys = ["workspaceEnabled", "workspacePreset", "localPreviewEnabled", "workspaceMenuSize"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let original = NSWorkspace.shared.frontmostApplication
        var fixtures: [NSRunningApplication] = []
        var checks: [String: Bool] = [:]
        var errorMessage = ""
        var diagnostics: [String: Any] = [:]
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<160 { if condition() { return true }; await pause(50) }; return condition()
        }
        func named(_ name: String, in app: NSRunningApplication) -> AXUIElement? {
            (axValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement])?
                .first { axValue($0, kAXTitleAttribute) as? String == name }
        }
        func open(_ name: String, extra: [String] = []) async throws -> NSRunningApplication {
            guard let path = desktopArgument("--preview-fixture-app") else { throw desktopError("测试窗口缺失") }
            let config = NSWorkspace.OpenConfiguration(); config.createsNewApplicationInstance = true
            config.arguments = [String(workspace.displayID), output.deletingLastPathComponent().appendingPathComponent(name + ".json").path] + extra
            let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
            fixtures.append(app)
            guard await wait({ axWorkspaceWindow(pid: app.processIdentifier, on: workspace.bounds) != nil }) else {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                var raw: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &raw)
                diagnostics = ["bounds": NSStringFromRect(workspace.bounds), "AXError": error.rawValue,
                    "windows": (raw as? [AXUIElement] ?? []).map {
                        ["title": axValue($0, kAXTitleAttribute) as? String ?? "", "role": axValue($0,kAXRoleAttribute) as? String ?? "",
                         "frame": axFrame($0).map(NSStringFromRect) ?? ""]
                    }]
                throw desktopError("测试窗口未准备完成")
            }
            return app
        }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            for app in fixtures where !app.isTerminated { app.terminate() }
            original?.activate(options: [])
        }
        do {
            previewEnabled = false; reconcilePreview()
            _ = await wait { streamer == nil && previewTask == nil }
            let readyText = state.stringValue
            checks["workspaceStatusSeparateFromPreview"] = readyText.contains("工作区已就绪") && previewStatus.stringValue.contains("仅暂停本机预览")
            let id = workspace.displayID
            let first = try await open("refused", extra: ["--return-all-windows", "--main-window", "--visible-unexposed-window"])
            guard let refused = named("Loupe 批量拒绝移动窗口", in: first),
                  let mainSibling = named("Loupe 主屏同应用专用测试", in: first) else { throw desktopError("测试窗口缺失") }
            let mainBefore = axFrame(mainSibling)
            returnTestApplications = [first]
            let visibleInventory = try await WorkspaceWindowReturn.inventory(on: id, applications: [first])
            checks["visibleUnexposedWindowBlocksDisable"] = visibleInventory.failures.contains { $0.reason.contains("无法识别") }
            workspaceToggleButton?.performClick(nil)
            checks["stopStartsAsynchronousWindowReturn"] = returnAllTask != nil && !workspaceToggleButton!.isEnabled
            checks["failedStopCompletes"] = await wait { returnAllTask == nil }
            checks["refusedWindowPreservesDisplay"] = workspace.displayID == id && workspace.isOnline && workspaceEnabled
                && workspaceLifecycleStatus.stringValue.contains("保留")
            checks["failedStopRestoresControls"] = workspaceToggleButton?.isEnabled == true && workspaceToggleButton?.title == "停用工作区"
            checks["failedStopShowsReasonInline"] = workspaceLifecycleStatus.stringValue.contains("无法识别")
                && workspaceLifecycleStatus.stringValue.contains("App 未接受窗口位置")
            window.contentView?.layoutSubtreeIfNeeded()
            let statusFrame = workspaceLifecycleStatus.convert(workspaceLifecycleStatus.bounds, to: window.contentView)
            checks["failedStopMessageIsVisible"] = !workspaceLifecycleStatus.isHidden && workspaceLifecycleStatus.bounds.height > 0
                && window.contentView?.bounds.intersects(statusFrame) == true
            checks["failedStopTopStatusIsExplicit"] = state.stringValue.contains("停用未完成")
            checks["failedStopReasonCaptured"] = await captureConsoleWindow(window,
                to: output.deletingLastPathComponent().appendingPathComponent("stop-failure.png"))
            checks["mainScreenSiblingProtectedOnFailure"] = axFrame(mainSibling) == mainBefore
            first.terminate()
            guard await wait({ first.isTerminated }) else { throw desktopError("专用拒绝窗口进程未退出") }
            let healthy = try await open("minimized", extra: ["--return-all-windows", "--allow-all-window-moves", "--main-window", "--hidden-unexposed-window", "--transient-ax-restore"])
            guard let target = named("Loupe 批量最小化窗口", in: healthy) else { throw desktopError("测试窗口缺失") }
            guard let healthyMain = named("Loupe 主屏同应用专用测试", in: healthy) else { throw desktopError("主屏专用窗口缺失") }
            let healthyMainBefore = axFrame(healthyMain)
            guard await wait({ axValue(target, kAXMinimizedAttribute) as? Bool == true }) else { throw desktopError("专用窗口未最小化") }
            let fixtureStateURL = output.deletingLastPathComponent().appendingPathComponent("minimized.json")
            let ghostReady = await wait {
                guard let data = try? Data(contentsOf: fixtureStateURL),
                      let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let windowID = info["unexposedWindowID"] as? Int, windowID > 0 else { return false }
                let cg = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                return cg.contains { $0[kCGWindowNumber as String] as? Int == windowID
                    && $0[kCGWindowIsOnscreen as String] as? Bool != true }
            }
            checks["hiddenInternalWindowExistsInSystemList"] = ghostReady
            let ghostInventory = try await WorkspaceWindowReturn.inventory(on: id, applications: [healthy])
            checks["hiddenInternalWindowDoesNotBlockInventory"] = ghostInventory.targets.count == 4 && ghostInventory.failures.isEmpty
            returnTestApplications = [healthy]
            workspaceToggleButton?.performClick(nil)
            checks["stopReleasesDisplay"] = await wait { returnAllTask == nil && !workspace.isOnline && workspace.displayID == 0 }
            if checks["stopReleasesDisplay"] != true {
                diagnostics["stopStatus"] = workspaceLifecycleStatus.stringValue
                diagnostics["previewPending"] = previewTask != nil
                throw desktopError("工作区未释放")
            }
            checks["oldDisplayNoLongerActive"] = await wait {
                var displays = [CGDirectDisplayID](repeating: 0, count: 32)
                var count: UInt32 = 0
                guard CGGetActiveDisplayList(32, &displays, &count) == .success else { return false }
                return !displays.prefix(Int(count)).contains(id)
            }
            checks["stopKeepsConsoleAndRemovesLauncher"] = window.isVisible && !consoleClosed && launcher.snapshot()["visible"] as? Bool != true
            checks["minimizedWindowReturnedWithoutRestoring"] = axValue(target, kAXMinimizedAttribute) as? Bool == true
                && axFrame(target).map { isWorkspaceWindowFrame($0, in: CGDisplayBounds(CGMainDisplayID())) } == true
            let fixtureState = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureStateURL)) as? [String: Any]
            checks["temporaryAXTimeoutDuringRestoreWasExercised"] = (fixtureState?["restoreStalls"] as? Int ?? 0) > 0
            checks["tallMinimizedWindowFitsMainAfterTemporaryAXTimeout"] = axFrame(target).map {
                CGDisplayBounds(CGMainDisplayID()).contains($0)
            } == true
            checks["mainScreenSiblingProtectedOnSuccess"] = axFrame(healthyMain) == healthyMainBefore
            checks["disabledPreferenceSaved"] = !defaults.bool(forKey: "workspaceEnabled") && !workspaceEnabled
            checks["disabledStateAndButton"] = state.stringValue == "工作区已停用" && workspaceToggleButton?.title == "启用工作区"
                && workspaceToggleButton?.isEnabled == true
            checks["disabledStateCaptured"] = await captureConsoleWindow(window,
                to: output.deletingLastPathComponent().appendingPathComponent("stop-success.png"))
            menuSizeControl.selectedSegment = 1; menuSizeControl.performClick(nil)
            checks["menuSizeWhileDisabledKeepsLauncherHidden"] = launcher.menuSize == .large && launcher.snapshot()["visible"] as? Bool != true
            ratio.selectItem(at: 5); changeRatio(); recoverAfterWake(); await pause(500)
            checks["ratioAndWakeKeepDisabledDisplayStopped"] = workspace.displayID == 0 && !isPreparingWorkspace && startTask == nil
            let restored = WorkspaceController(); restored.show(); await pause(500)
            checks["newControllerHonorsDisabledPreference"] = !restored.workspaceEnabled && restored.workspace.displayID == 0 && restored.state.stringValue == "工作区已停用"
            restored.window.orderOut(nil)
            workspaceToggleButton?.performClick(nil)
            let preparingGeneration = generation
            workspaceToggleButton?.performClick(nil)
            checks["repeatedEnableDoesNotRestartPreparation"] = generation == preparingGeneration && isPreparingWorkspace
            checks["enableRestoresWorkspace"] = await wait { workspace.isOnline && !isPreparingWorkspace && virtualBounds == workspace.bounds }
            checks["enableRestoresSettingsAndLauncher"] = defaults.bool(forKey: "workspaceEnabled") && workspace.bounds.size == CGSize(width: 1280, height: 720)
                && launcher.snapshot()["visible"] as? Bool == true && workspaceLifecycleStatus.stringValue.contains("重新选择")
            checks["enableAppliesMenuSizeChosenWhileDisabled"] = (launcher.snapshot()["barButtons"] as? [[String: Any]])?.allSatisfy { $0["height"] as? Double == 70 } == true
            workspaceToggleButton?.performClick(nil)
            checks["emptyWorkspaceCanBeDisabledAgain"] = await wait { workspace.displayID == 0 && returnAllTask == nil }
            checks["noCaptureResourcesAfterStop"] = streamer == nil && client == nil && timer == nil && previewTask == nil
        } catch { checks["lifecycleTestCompleted"] = false; errorMessage = error.localizedDescription }
        let result: [String: Any] = ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks, "error": errorMessage,"diagnostics":diagnostics]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        for app in fixtures where !app.isTerminated { app.terminate() }
        await pause(200)
        NSApp.terminate(nil)
    }
}
