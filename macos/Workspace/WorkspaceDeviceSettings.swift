import AppKit
import ApplicationServices

@MainActor
extension WorkspaceController {
    var workspaceLayoutKey: String {
        deviceProfiles.layoutKey(ratio: presets[max(0, ratio.indexOfSelectedItem)].0)
    }
    func configureWorkspaceLayout() {
        if workspace.isOnline, virtualBounds == workspace.bounds {
            let bounds = workspace.bounds
            let area = CGRect(x: bounds.minX + 12, y: bounds.minY + 30,
                width: bounds.width - 24, height: bounds.height - 42 - launcher.requiredApplicationBottomInset)
            layoutMemory.context = .init(key: workspaceLayoutKey, displayID: workspace.displayID, bounds: bounds, area: area)
        } else { layoutMemory.context = nil }
        let zoom = deviceProfiles.zoom(for: workspaceLayoutKey, fallback: deviceProfiles.selected?.previewZoom ?? 1)
        canvas.setZoom(CGFloat(zoom))
    }
    func saveLocalWindowGeometry() {
        guard !usesDemo, !isRestoringWindowGeometry else { return }
        if let window {
            localWindowMemory.save(window, key: WorkspaceLocalWindowMemory.consoleKey, excludingDisplayID: workspace.displayID)
        }
        if let previewWindow, let key = previewWindowLayoutKey {
            localWindowMemory.save(previewWindow, key: "workspacePreviewFrame:\(key)", excludingDisplayID: workspace.displayID)
            deviceProfiles.rememberZoom(Double(canvas.zoomScale), for: key)
        }
    }
    func refreshDeviceProfileControl() {
        deviceProfileControl.removeAllItems()
        deviceProfileControl.addItem(withTitle: "当前配置")
        for profile in deviceProfiles.profiles {
            let changed = profile.id == deviceProfiles.selectedID &&
                (profile.ratio != presets[max(0, ratio.indexOfSelectedItem)].0
                 || profile.barPosition != launcher.barPosition || profile.menuSize != launcher.menuSize)
            deviceProfileControl.addItem(withTitle: profile.name + (changed ? "（已调整）" : ""))
        }
        let index = deviceProfiles.profiles.firstIndex { $0.id == deviceProfiles.selectedID }
        deviceProfileControl.selectItem(at: index.map { $0 + 1 } ?? 0)
        deleteDeviceProfileButton?.isEnabled = index != nil && !isPreparingWorkspace && returnAllTask == nil
    }
    @objc func changeDeviceProfile(_ sender: NSPopUpButton) {
        guard !isPreparingWorkspace, returnAllTask == nil else { refreshDeviceProfileControl(); return }
        let index = sender.indexOfSelectedItem - 1
        guard deviceProfiles.profiles.indices.contains(index) else {
            saveLocalWindowGeometry(); layoutMemory.captureWorkspaceLayouts()
            deviceProfiles.selectedID = nil
            configureWorkspaceLayout()
            previewWindowAspect = nil
            if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
            refreshDeviceProfileControl(); return
        }
        let profile = deviceProfiles.profiles[index]
        guard let ratioIndex = presets.firstIndex(where: { $0.0 == profile.ratio }) else {
            state.stringValue = "预设比例暂不支持，请重新保存"; refreshDeviceProfileControl(); return
        }
        saveLocalWindowGeometry()
        deviceProfiles.selectedID = profile.id
        launcher.setBarPosition(profile.barPosition); launcher.setMenuSize(profile.menuSize)
        barPositionControl.selectedSegment = WorkspaceBarPosition.allCases.firstIndex(of: profile.barPosition) ?? 1
        menuSizeControl.selectedSegment = WorkspaceMenuSize.allCases.firstIndex(of: profile.menuSize) ?? 0
        ratio.selectItem(at: ratioIndex)
        UserDefaults.standard.set(profile.ratio, forKey: "workspacePreset")
        refreshDeviceProfileControl()
        if workspaceEnabled { restart() }
        else {
            configureWorkspaceLayout()
            previewWindowAspect = nil
            if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
        }
    }
    @objc func saveDeviceProfile() {
        guard !isPreparingWorkspace, returnAllTask == nil else { return }
        let alert = NSAlert()
        alert.messageText = "保存设备预设"
        alert.informativeText = "保存当前比例、底栏位置、菜单尺寸和本机预览缩放。同名预设会更新。"
        alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
        let field = NSTextField(string: deviceProfiles.selected?.name ?? "")
        field.placeholderString = "例如：手机竖屏、平板"; field.frame = NSRect(x: 0, y: 0, width: 280, height: 26)
        field.setAccessibilityLabel("预设名称"); alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            do {
                saveLocalWindowGeometry(); layoutMemory.captureWorkspaceLayouts()
                try deviceProfiles.save(name: field.stringValue, ratio: presets[ratio.indexOfSelectedItem].0,
                    barPosition: launcher.barPosition, menuSize: launcher.menuSize, previewZoom: Double(canvas.zoomScale))
                deviceProfiles.rememberZoom(Double(canvas.zoomScale), for: workspaceLayoutKey)
                configureWorkspaceLayout()
                layoutMemory.captureWorkspaceLayouts()
                if let previewWindow {
                    localWindowMemory.save(previewWindow, key: "workspacePreviewFrame:\(workspaceLayoutKey)",
                        excludingDisplayID: workspace.displayID)
                }
                previewWindowAspect = nil
                if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
                refreshDeviceProfileControl()
            } catch { state.stringValue = error.localizedDescription }
        }
    }
    @objc func deleteDeviceProfile() {
        guard !isPreparingWorkspace, returnAllTask == nil, let profileID = deviceProfiles.selectedID else { return }
        do {
            saveLocalWindowGeometry(); layoutMemory.captureWorkspaceLayouts()
            let zoom = Double(canvas.zoomScale)
            try deviceProfiles.deleteSelected()
            deviceProfiles.rememberZoom(zoom, for: workspaceLayoutKey)
            if let previewWindow {
                localWindowMemory.save(previewWindow, key: "workspacePreviewFrame:\(workspaceLayoutKey)",
                    excludingDisplayID: workspace.displayID)
            }
            configureWorkspaceLayout(); layoutMemory.captureWorkspaceLayouts()
            layoutMemory.removeLayouts(for: profileID)
            previewWindowAspect = nil
            if !previewWindowClosed { adaptPreviewWindowToWorkspace() }
            refreshDeviceProfileControl()
        } catch { state.stringValue = error.localizedDescription }
    }
    func restoreManagedWorkspaceWindows(generation current: UUID) async {
        let candidates = pendingLayoutWindows; pendingLayoutWindows = []
        let original = NSWorkspace.shared.frontmostApplication
        defer { if !candidates.isEmpty { original?.activate(options: []) } }
        var failures = [String]()
        for (app, window) in candidates {
            guard self.generation == current, !Task.isCancelled else { return }
            guard !app.isTerminated else { continue }
            let minimized = axValue(window, kAXMinimizedAttribute) as? Bool == true
            do {
                try await waitForWindowPlacementToSettle(window, application: app)
                _ = try await placeApplication(app, on: virtualBounds, bottomInset: launcher.requiredApplicationBottomInset,
                    preferredWindow: window, layoutMemory: layoutMemory)
            } catch {
                if !(error is CancellationError) { failures.append(app.localizedName ?? "App") }
            }
            if minimized, !app.isTerminated {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        if !failures.isEmpty {
            showWorkspaceLifecycleStatus("部分窗口未移回工作区：\(Array(Set(failures)).sorted().joined(separator: "、"))。可从应用菜单重新打开。")
        }
    }
}
