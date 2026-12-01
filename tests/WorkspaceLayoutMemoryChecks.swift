import AppKit
import ApplicationServices

@MainActor
extension WorkspaceController {
    func runLayoutMemoryTest(output: URL) async {
        let standard = UserDefaults.standard
        let keys = ["workspacePreset", "workspaceEnabled", "workspaceBarPosition", "workspaceMenuSize", "localPreviewEnabled", "localPreviewFPS"]
        let saved = keys.map { standard.object(forKey: $0) }
        let domain = "com.kozono.loupe.layout-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let originalApp = NSWorkspace.shared.frontmostApplication
        var apps: [NSRunningApplication] = []
        var checks: [String: Bool] = [:], frames: [String: String] = [:]
        var errorMessage = ""
        var watchedWindow: AXUIElement?
        var watchedApp: NSRunningApplication?
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<240 { if condition() { return true }; await pause(50) }
            return condition()
        }
        func near(_ frame: CGRect?, _ expected: CGRect) -> Bool {
            guard let frame else { return false }
            return abs(frame.minX - expected.minX) < 4 && abs(frame.minY - expected.minY) < 4
                && abs(frame.width - expected.width) < 4 && abs(frame.height - expected.height) < 4
        }
        func named(_ title: String, app: NSRunningApplication) -> AXUIElement? {
            (axValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement])?
                .first { axValue($0, kAXTitleAttribute) as? String == title }
        }
        func setFrame(_ window: AXUIElement, _ frame: CGRect) async throws {
            for _ in 0..<2 {
                var position = frame.origin, size = frame.size
                guard let p = AXValueCreate(.cgPoint, &position), let s = AXValueCreate(.cgSize, &size) else { throw desktopError("测试坐标无效") }
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
                await pause(100)
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
                await pause(100)
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
                await pause(150)
            }
        }
        func select(_ id: UUID, expected: CGSize) async throws {
            refreshDeviceProfileControl()
            guard let index = deviceProfiles.profiles.firstIndex(where: { $0.id == id }) else { throw desktopError("预设缺失") }
            deviceProfileControl.selectItem(at: index + 1)
            changeDeviceProfile(deviceProfileControl)
            guard await wait({ !isPreparingWorkspace && workspace.isOnline && workspace.bounds.size == expected && startTask == nil }) else {
                throw desktopError("预设切换未完成：\(state.stringValue)")
            }
        }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { standard.set(value, forKey: key) } else { standard.removeObject(forKey: key) }
            }
            for app in apps where !app.isTerminated { app.terminate() }
            defaults.removePersistentDomain(forName: domain)
            originalApp?.activate(options: [])
        }
        do {
            previewEnabled = false; reconcilePreview()
            _ = await wait { streamer == nil && previewTask == nil }
            let profiles = WorkspaceDeviceProfiles(defaults: defaults)
            let phone = try profiles.save(name: "手机竖屏", ratio: "9:17", barPosition: .left, menuSize: .large, previewZoom: 1.25)
            let landscape = try profiles.save(name: "横屏设备", ratio: "17:9", barPosition: .right, menuSize: .standard, previewZoom: 1)
            checks["profilesPersistNamesAndSettings"] = WorkspaceDeviceProfiles(defaults: defaults).profiles == [phone, landscape]
            let updated = try profiles.save(name: "手机竖屏", ratio: "9:17", barPosition: .left, menuSize: .large, previewZoom: 1.25)
            checks["sameNameUpdatesExistingProfile"] = updated.id == phone.id && profiles.profiles.count == 2
            do { _ = try profiles.save(name: " ", ratio: "9:17", barPosition: .center, menuSize: .standard, previewZoom: 1); checks["emptyNameRejected"] = false }
            catch { checks["emptyNameRejected"] = true }
            deviceProfiles = profiles
            layoutMemory = WorkspaceWindowLayoutMemory(defaults: defaults)
            localWindowMemory = WorkspaceLocalWindowMemory(defaults: defaults)
            try await select(phone.id, expected: CGSize(width: 720, height: 1360))
            checks["profileAppliesMenuPositionAndSize"] = launcher.barPosition == .left && launcher.menuSize == .large
            checks["profileAppliesPreviewZoom"] = canvas.zoomScale == 1.25
            guard let fixturePath = desktopArgument("--preview-fixture-app") else { throw desktopError("测试窗口缺失") }
            let fixtureState = output.deletingLastPathComponent().appendingPathComponent("fixture.json")
            let config = NSWorkspace.OpenConfiguration(); config.createsNewApplicationInstance = true
            config.arguments = [String(workspace.displayID), fixtureState.path, "--main-window"]
            let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: fixturePath), configuration: config)
            apps.append(app)
            guard await wait({ named("Loupe 窗口按钮专用测试", app: app) != nil }),
                  let target = named("Loupe 窗口按钮专用测试", app: app),
                  let sibling = named("Loupe 主屏同应用专用测试", app: app),
                  let area = WorkspaceWindowLayoutMemory.mainScreenArea() else { throw desktopError("专用窗口未准备完成") }
            watchedWindow = target; watchedApp = app
            try await setFrame(target, CGRect(x: area.minX + 75, y: area.minY + 95, width: 880, height: 620))
            guard let home = axFrame(target), let siblingBefore = axFrame(sibling),
                  isWorkspaceWindowFrame(home, in: CGDisplayBounds(CGMainDisplayID())) else { throw desktopError("主屏测试位置未生效") }
            frames["home"] = NSStringFromRect(home)
            _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                preferredWindow: target, layoutMemory: layoutMemory)
            checks["firstMoveFitsWorkspace"] = near(axFrame(target), layoutMemory.context!.area)
            frames["firstMove"] = axFrame(target).map(NSStringFromRect) ?? ""
            frames["firstMoveTarget"] = NSStringFromRect(layoutMemory.context!.area)
            checks["mainLayoutCapturedBeforeMove"] = near(layoutMemory.homeFrame(app, window: target, area: area), home)
            checks["siblingDoesNotInheritAnotherWindowLayout"] = layoutMemory.homeFrame(app, window: sibling, area: area) == nil
            _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                preferredWindow: sibling, layoutMemory: layoutMemory)
            try await WorkspaceWindowTarget(application: app, window: sibling, displayID: workspace.displayID)
                .sendToMainDisplay(preserveMinimized: true, layoutMemory: layoutMemory)
            checks["secondWindowRestoresItsOwnMainLayout"] = near(axFrame(sibling), siblingBefore)
            checks["secondWindowTransferPreservesFirstWindowRecord"] = near(layoutMemory.homeFrame(app, window: target, area: area), home)
            let custom = CGRect(x: virtualBounds.minX + 70, y: virtualBounds.minY + 80, width: 510, height: 760)
            try await setFrame(target, custom)
            guard let portrait = axFrame(target) else { throw desktopError("竖屏测试位置缺失") }
            frames["portraitManual"] = NSStringFromRect(portrait)
            try await WorkspaceWindowTarget(application: app, window: target, displayID: workspace.displayID)
                .sendToMainDisplay(preserveMinimized: true, layoutMemory: layoutMemory)
            checks["returnRestoresMainPositionAndSize"] = near(axFrame(target), home)
            checks["returnKeepsMainSiblingUntouched"] = near(axFrame(sibling), siblingBefore)
            _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                preferredWindow: target, layoutMemory: layoutMemory)
            checks["reenterRestoresManualPortraitLayout"] = near(axFrame(target), portrait)
            _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                preferredWindow: target, layoutMemory: layoutMemory, restoreLayout: false)
            let fittedPortrait = axFrame(target)!
            checks["explicitFitReplacesRememberedLayout"] = near(fittedPortrait, layoutMemory.context!.area)
            AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            guard await wait({ axValue(target, kAXMinimizedAttribute) as? Bool == true }) else { throw desktopError("未能最小化测试窗口") }
            let oldDisplay = workspace.displayID
            try await select(landscape.id, expected: CGSize(width: 1360, height: 720))
            frames["landscapeAfterSwitch"] = axFrame(target).map(NSStringFromRect) ?? ""
            frames["landscapeTarget"] = NSStringFromRect(layoutMemory.context!.area)
            frames["landscapeStatus"] = workspaceLifecycleStatus.stringValue
            checks["ratioSwitchRecreatesDisplayAndRehomesManagedWindow"] = workspace.displayID != oldDisplay
                && axFrame(target).map { isWorkspaceWindowFrame($0, in: virtualBounds) } == true
            checks["ratioSwitchKeepsMinimizedState"] = axValue(target, kAXMinimizedAttribute) as? Bool == true
            checks["landscapeFirstLayoutFitsItsOwnArea"] = near(axFrame(target), layoutMemory.context!.area)
            checks["landscapeMenuSettingsIndependent"] = launcher.barPosition == .right && launcher.menuSize == .standard
            AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            await pause(200)
            try await setFrame(target, CGRect(x: virtualBounds.minX + 60, y: virtualBounds.minY + 50, width: 880, height: 410))
            let manualLandscape = axFrame(target)!
            frames["landscapeManual"] = NSStringFromRect(manualLandscape)
            try await select(phone.id, expected: CGSize(width: 720, height: 1360))
            checks["portraitProfileRestoresOwnLayout"] = near(axFrame(target), fittedPortrait)
            checks["portraitProfileRestoresOwnZoom"] = canvas.zoomScale == 1.25
            checks["switchingProfilesKeepsMainSiblingUntouched"] = near(axFrame(sibling), siblingBefore)
            try await select(landscape.id, expected: CGSize(width: 1360, height: 720))
            checks["landscapeProfileRestoresOwnManualLayout"] = near(axFrame(target), manualLandscape)
            let reloaded = WorkspaceWindowLayoutMemory(defaults: defaults)
            reloaded.context = layoutMemory.context
            checks["survivingWindowMemoryPersistsAcrossMemoryReload"] = near(reloaded.homeFrame(app, window: target, area: area), home)
            AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            await pause(200)
            try await WorkspaceWindowTarget(application: app, window: target, displayID: workspace.displayID)
                .sendToMainDisplay(preserveMinimized: true, layoutMemory: reloaded)
            checks["minimizedReturnRestoresMainLayout"] = near(axFrame(target), home)
            checks["minimizedReturnPreservesMinimizedState"] = axValue(target, kAXMinimizedAttribute) as? Bool == true
            checks["allTransfersKeepSiblingUntouched"] = near(axFrame(sibling), siblingBefore)
            let fixtureInfo = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureState)) as? [String: Any] ?? [:]
            checks["transfersNeverSendApplicationZoomShortcuts"] = ["zoomIn", "zoomOut", "zoomReset"].allSatisfy { fixtureInfo[$0] as? Int == 0 }
            let source = WorkspaceSavedFrame(frame: home, area: area)
            let smallArea = CGRect(x: -500, y: 25, width: 500, height: 400)
            checks["changedScreenClampsSavedFrame"] = source.fitted(to: smallArea).map(smallArea.contains) == true
            checks["sameScreenRestoresExactFrame"] = source.fitted(to: area) == home
            showPreviewWindow()
            previewWindow?.setContentSize(NSSize(width: 850, height: 650))
            previewWindow?.contentView?.layoutSubtreeIfNeeded()
            canvas.setZoom(2); saveLocalWindowGeometry()
            let previewFrame = previewWindow!.frame
            let previewKey = previewWindowLayoutKey!
            checks["previewZoomPersistsByProfile"] = WorkspaceDeviceProfiles(defaults: defaults).zoom(for: previewKey) == 2
                && profiles.zoom(for: "\(phone.id.uuidString):9:17") == 1.25
            previewWindow?.close(); previewWindow = nil; previewWindowAspect = nil
            showPreviewWindow()
            checks["previewRecreationRestoresManualWindowFrame"] = previewWindow?.frame == previewFrame
            window.setContentSize(NSSize(width: 900, height: 760))
            selectConsolePage(.shortcuts); saveLocalWindowGeometry()
            let consoleFrame = window.frame
            let freshKeys = ["workspacePreset", WorkspaceBarPosition.preferenceKey, WorkspaceMenuSize.preferenceKey]
            let freshSettings = freshKeys.map { standard.object(forKey: $0) }
            let fresh = WorkspaceController()
            fresh.workspaceEnabled = false
            fresh.localWindowMemory = WorkspaceLocalWindowMemory(defaults: defaults)
            fresh.deviceProfiles = WorkspaceDeviceProfiles(defaults: defaults)
            fresh.buildConsole()
            checks["consoleRecreationRestoresWindowFrame"] = fresh.window.frame == consoleFrame
            checks["consoleRecreationRestoresLastPage"] = fresh.consolePage == .shortcuts
            let previousSelection = profiles.selectedID
            fresh.deviceProfileControl.selectItem(at: 1)
            fresh.changeDeviceProfile(fresh.deviceProfileControl)
            checks["disabledWorkspaceCanApplyProfileWithoutCreatingDisplay"] = !fresh.workspace.isOnline
                && fresh.layoutMemory.context == nil && fresh.canvas.zoomScale == 1.25
                && fresh.launcher.barPosition == .left && fresh.launcher.menuSize == .large
                && fresh.presets[fresh.ratio.indexOfSelectedItem].0 == "9:17"
            fresh.window.close(); fresh.stop()
            profiles.selectedID = previousSelection
            for (key, value) in zip(freshKeys, freshSettings) {
                if let value { standard.set(value, forKey: key) } else { standard.removeObject(forKey: key) }
            }
            selectConsolePage(.workspace)
            window.contentView?.layoutSubtreeIfNeeded()
            checks["profileControlsHaveReachableTouchTargets"] = deviceProfileControl.bounds.width >= 140
                && (saveDeviceProfileButton?.bounds.height ?? 0) >= 32 && (deleteDeviceProfileButton?.bounds.height ?? 0) >= 32
            checks["workspaceProfileScreenshot"] = await captureConsoleWindow(window,
                to: output.deletingLastPathComponent().appendingPathComponent("device-profiles.png"))
            _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                preferredWindow: target, layoutMemory: layoutMemory)
            let deletedKey = "\(landscape.id.uuidString):17:9"
            let beforeDeletionZoom = canvas.zoomScale
            let beforeDeletionPreviewFrame = previewWindow!.frame
            deleteDeviceProfile()
            frames["deletionPreviewBefore"] = NSStringFromRect(beforeDeletionPreviewFrame)
            frames["deletionPreviewAfter"] = previewWindow.map { NSStringFromRect($0.frame) } ?? ""
            frames["deletionConfiguration"] = "selected=\(profiles.selectedID?.uuidString ?? "current") zoom=\(canvas.zoomScale)/\(beforeDeletionZoom) bounds=\(workspace.bounds) bar=\(launcher.barPosition) menu=\(launcher.menuSize)"
            checks["selectedProfileDeletionKeepsCurrentConfiguration"] = profiles.selectedID == nil
                && workspace.bounds.size == CGSize(width: 1360, height: 720)
                && launcher.barPosition == .right && launcher.menuSize == .standard
                && canvas.zoomScale == beforeDeletionZoom && previewWindow?.frame == beforeDeletionPreviewFrame
            checks["selectedProfileDeletionRemovesPreviewRecords"] = defaults.dictionary(forKey: WorkspaceDeviceProfiles.previewZoomKey)?[deletedKey] == nil
                && defaults.data(forKey: "workspacePreviewFrame:\(deletedKey)") == nil
            let entries = (defaults.data(forKey: WorkspaceWindowLayoutMemory.preferenceKey)
                .flatMap { try? JSONDecoder().decode([WorkspaceWindowLayoutMemory.Entry].self, from: $0) }) ?? []
            checks["selectedProfileDeletionRemovesOnlyItsWindowLayouts"] = !entries.isEmpty
                && entries.allSatisfy { !$0.workspaces.keys.contains { $0.hasPrefix(landscape.id.uuidString + ":") } }
                && entries.contains { $0.workspaces["\(phone.id.uuidString):9:17"] != nil }
                && entries.contains { $0.workspaces["current:17:9"] != nil }
            profiles.selectedID = phone.id
            try profiles.deleteSelected()
            checks["profileDeletionPersistsEmptyList"] = WorkspaceDeviceProfiles(defaults: defaults).profiles.isEmpty
                && profiles.selectedID == nil
            app.terminate()
            guard await wait({ app.isTerminated }) else { throw desktopError("专用窗口未退出") }
            checks["terminatedApplicationsArePruned"] = WorkspaceWindowLayoutMemory(defaults: defaults).rememberedWindowCount == 0
        } catch {
            checks["layoutTestCompleted"] = false; errorMessage = error.localizedDescription
            if let watchedWindow { frames["failureAX"] = axFrame(watchedWindow).map(NSStringFromRect) ?? "" }
            if let watchedApp {
                let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                for window in list where window[kCGWindowOwnerPID as String] as? pid_t == watchedApp.processIdentifier {
                    if let raw = window[kCGWindowBounds as String] as? [String: Any], let frame = CGRect(dictionaryRepresentation: raw as CFDictionary) {
                        frames["failureCG\(window[kCGWindowNumber as String] ?? 0)"] = NSStringFromRect(frame)
                    }
                }
            }
        }
        let result: [String: Any] = ["checks": checks, "passed": !checks.isEmpty && checks.values.allSatisfy { $0 },
            "frames": frames, "error": errorMessage]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
