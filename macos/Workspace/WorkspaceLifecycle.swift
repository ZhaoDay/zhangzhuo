import AppKit

@MainActor
extension WorkspaceController {
    func refreshWorkspaceStatus() {
        if !workspaceEnabled { state.stringValue = "工作区已停用" }
        else if isDisablingWorkspace { state.stringValue = "正在送回窗口并停用工作区…" }
        else if isPreparingWorkspace { state.stringValue = "正在准备工作区…" }
        else if workspace.isOnline, virtualBounds == workspace.bounds {
            state.stringValue = workspaceLifecycleFailure ? "停用未完成 · 工作区继续运行"
                : "工作区已就绪 · \(Int(workspace.bounds.width))×\(Int(workspace.bounds.height))"
        }
        updateWorkspaceControls()
    }

    func showWorkspaceLifecycleStatus(_ message: String, failed: Bool = false) {
        workspaceLifecycleFailure = failed
        workspaceLifecycleStatus.stringValue = message
        workspaceLifecycleStatus.textColor = failed ? .labelColor : .secondaryLabelColor
        workspaceLifecycleStatus.isHidden = false
        window.contentView?.layoutSubtreeIfNeeded()
        workspaceLifecycleStatus.scrollToVisible(workspaceLifecycleStatus.bounds)
    }

    func updateWorkspaceControls() {
        let busy = isPreparingWorkspace || returnAllTask != nil || oppoTask != nil || toDeskTask != nil
        let online = workspace.isOnline && virtualBounds == workspace.bounds
        workspaceToggleButton?.title = isDisablingWorkspace ? "正在停用…" : (online ? "停用工作区" : "启用工作区")
        workspaceToggleButton?.isEnabled = !busy
        ratio.isEnabled = !busy
        deviceProfileControl.isEnabled = !busy
        saveDeviceProfileButton?.isEnabled = !busy
        deleteDeviceProfileButton?.isEnabled = !busy && deviceProfiles.selected != nil
    }

    @objc func toggleWorkspace() {
        guard !isPreparingWorkspace, returnAllTask == nil, oppoTask == nil, toDeskTask == nil else { return }
        if workspace.isOnline, virtualBounds == workspace.bounds { beginWindowReturn(disableAfter: true) }
        else {
            workspaceEnabled = true
            lifecycleDefaults.set(true, forKey: "workspaceEnabled")
            showWorkspaceLifecycleStatus("启用后，请在远控应用中重新选择工作区。")
            restart()
        }
    }

    @objc func sendAllWorkspaceWindowsHome() { beginWindowReturn(disableAfter: false) }

    func beginWindowReturn(disableAfter: Bool) {
        guard returnAllTask == nil else { return }
        guard workspace.isOnline, virtualBounds == workspace.bounds else {
            returnAllStatus.stringValue = "请等工作区准备完成"
            returnAllStatus.isHidden = false
            return
        }
        launchTask?.cancel(); launchTask = nil
        windowActions.cancelPendingActions()
        let current = generation
        let id = workspace.displayID
        let revision = workspace.revision
        isDisablingWorkspace = disableAfter
        let progressLabel = disableAfter ? workspaceLifecycleStatus : returnAllStatus
        if disableAfter { showWorkspaceLifecycleStatus("正在查找工作区窗口…") }
        progressLabel.stringValue = "正在查找工作区窗口…"
        progressLabel.toolTip = nil; progressLabel.isHidden = false
        returnAllButton?.isEnabled = false; returnAllButton?.title = "正在送回…"
        returnAllTask = Task { @MainActor in
            defer {
                if generation == current {
                    returnAllTask = nil; isDisablingWorkspace = false
                    returnAllButton?.title = "全部送回主屏"
                    updateConnectionRecoveryReadiness(); refreshWorkspaceStatus(); reconcilePreview()
                }
            }
            do {
                #if WORKSPACE_TESTING
                let applications = returnTestApplications
                #else
                let applications: [NSRunningApplication]? = nil
                #endif
                let isCurrent = {
                    self.generation == current && self.workspace.displayID == id && self.workspace.revision == revision
                }
                let report = try await WorkspaceWindowReturn.sendAll(on: id, applications: applications, layoutMemory: layoutMemory,
                    isCurrent: isCurrent, progress: { completed, total in
                        progressLabel.stringValue = "正在送回窗口 \(completed)/\(total)…"
                    })
                guard isCurrent(), !Task.isCancelled else { return }
                if disableAfter {
                    guard report.failures.isEmpty else {
                        showWorkspaceLifecycleStatus("未能停用工作区，工作区已保留。\n"
                            + report.message + "\n" + (report.details ?? "请稍后重试。"), failed: true)
                        progressLabel.toolTip = report.details
                        return
                    }
                    // Recheck after the move: an app may create another window
                    // while the first inventory is being processed.
                    if let pendingPreview = previewTask { await pendingPreview.value }
                    guard isCurrent(), !Task.isCancelled else { return }
                    let remaining = try await WorkspaceWindowReturn.inventory(on: id, applications: applications)
                    guard isCurrent(), !Task.isCancelled else { return }
                    guard remaining.targets.isEmpty, remaining.failures.isEmpty else {
                        let reasons = remaining.failures.map { "\($0.applicationName)：\($0.reason)" }
                        showWorkspaceLifecycleStatus("未能停用工作区，仍有窗口未送回。\n"
                            + (reasons.isEmpty ? "有应用新建了窗口，请重试。" : reasons.joined(separator: "\n")), failed: true)
                        return
                    }
                    returnAllTask = nil
                    stopSession(); workspace.stop(); windowActions.resetSession()
                    controlledApp = nil
                    workspaceEnabled = false
                    lifecycleDefaults.set(false, forKey: "workspaceEnabled")
                    showWorkspaceLifecycleStatus("已送回窗口并释放虚拟屏。需要时可重新启用。")
                    refreshWorkspaceStatus(); updateConnectionRecoveryReadiness(); reconcilePreview()
                } else {
                    if let app = controlledApp, axWorkspaceWindow(pid: app.processIdentifier, on: virtualBounds) == nil { controlledApp = nil }
                    controlDesktop()
                    returnAllStatus.stringValue = report.message; returnAllStatus.toolTip = report.details
                    launcher.setStatus(report.message.replacingOccurrences(of: "\n", with: " · "))
                    launcher.collapse()
                }
            } catch {
                guard generation == current, !Task.isCancelled else { return }
                if disableAfter {
                    showWorkspaceLifecycleStatus("未能停用工作区，工作区已保留。\n" + error.localizedDescription, failed: true)
                } else { progressLabel.stringValue = error.localizedDescription }
            }
        }
        refreshWorkspaceStatus(); updateConnectionRecoveryReadiness(); reconcilePreview()
    }
}
