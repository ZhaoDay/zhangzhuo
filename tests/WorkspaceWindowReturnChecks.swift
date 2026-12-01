import AppKit
import ApplicationServices

@MainActor
extension WorkspaceController {
    /// Owns a test display and restricts inventory and the actual console button
    /// to disposable fixture processes. Other apps are never batch-test targets.
    func runReturnAllConsoleTest(output: URL) async {
        let defaults = UserDefaults.standard
        let savedPreview = defaults.object(forKey: "localPreviewEnabled")
        let original = NSWorkspace.shared.frontmostApplication
        var fixtures: [NSRunningApplication] = []
        var checks: [String: Bool] = [:]
        var details: [String: Any] = [:]
        let id = workspace.displayID, revision = workspace.revision
        let readiness = oppoPreparedRevision
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<160 { if condition() { return true }; await pause(50) }
            return condition()
        }
        func openFixture(_ name: String, extra: [String] = []) async throws -> NSRunningApplication {
            guard let path = desktopArgument("--preview-fixture-app") else { throw desktopError("测试窗口缺失") }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = [String(id), output.deletingLastPathComponent().appendingPathComponent(name + ".json").path] + extra
            let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
            fixtures.append(app)
            guard await wait({ axWorkspaceWindow(pid: app.processIdentifier, on: workspace.bounds) != nil }) else {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
                details["fixtureNotReady"] = ["pid": app.processIdentifier, "terminated": app.isTerminated,
                    "bounds": NSStringFromRect(workspace.bounds), "active": CGDisplayIsActive(id), "AXError": error.rawValue,
                    "windows": (value as? [AXUIElement] ?? []).map {
                        ["title": axValue($0, kAXTitleAttribute) as? String ?? "", "role": axValue($0, kAXRoleAttribute) as? String ?? "",
                         "frame": axFrame($0).map(NSStringFromRect) ?? ""]
                    }]
                throw desktopError("测试窗口没有出现在工作区")
            }
            await pause(350)
            return app
        }
        func named(_ title: String, in app: NSRunningApplication) -> AXUIElement? {
            let windows = axValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
            return windows.first { axValue($0, kAXTitleAttribute) as? String == title }
        }
        defer {
            for fixture in fixtures { kill(fixture.processIdentifier, SIGCONT); fixture.terminate() }
            if let savedPreview { defaults.set(savedPreview, forKey: "localPreviewEnabled") }
            else { defaults.removeObject(forKey: "localPreviewEnabled") }
            original?.activate(options: [])
        }
        var heartbeat = 0
        let heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { _ in heartbeat += 1 }
        defer { heartbeatTimer.invalidate() }
        do {
            previewEnabled = false
            reconcilePreview()
            _ = await wait { streamer == nil && client == nil && timer == nil && previewTask == nil }
            let first = try await openFixture("multi", extra: ["--return-all-windows", "--main-window"])
            let second = try await openFixture("second")
            returnTestApplications = [first, second]
            guard let minimized = named("Loupe 批量最小化窗口", in: first),
                  let covered = named("Loupe 批量遮挡窗口", in: first),
                  let refused = named("Loupe 批量拒绝移动窗口", in: first),
                  let mainSibling = named("Loupe 主屏同应用专用测试", in: first) else {
                throw desktopError("批量测试窗口缺失")
            }
            let inventory = try await WorkspaceWindowReturn.inventory(on: id, applications: [first, second])
            details["inventory"] = inventory.targets.map {
                ["pid": $0.application.processIdentifier, "title": axValue($0.window, kAXTitleAttribute) as? String ?? "",
                 "frame": axFrame($0.window).map(NSStringFromRect) ?? "", "minimized": axValue($0.window, kAXMinimizedAttribute) as? Bool == true] as [String: Any]
            }
            details["inventoryFailures"] = inventory.failures.map { "\($0.applicationName)：\($0.reason)" }
            details["refusedBeforeAX"] = axFrame(refused).map(NSStringFromRect) ?? ""
            checks["inventoryIncludesAllFiveWorkspaceWindows"] = inventory.targets.count == 5 && inventory.failures.isEmpty
            checks["inventoryIncludesMinimizedWindow"] = inventory.targets.contains { CFEqual($0.window, minimized) }
                && axValue(minimized, kAXMinimizedAttribute) as? Bool == true
            checks["inventoryIncludesCoveredSameAppWindow"] = inventory.targets.contains { CFEqual($0.window, covered) }
            checks["inventoryExcludesMainSibling"] = !inventory.targets.contains { CFEqual($0.window, mainSibling) }
            let successful = inventory.targets.filter { !CFEqual($0.window, refused) }
            let sizes = successful.map { axFrame($0.window)?.size }
            func systemWindows() -> [[String: Any]] {
                let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                return list.filter { [first.processIdentifier, second.processIdentifier].contains($0[kCGWindowOwnerPID as String] as? pid_t ?? 0) }
                    .map { ["id": $0[kCGWindowNumber as String] ?? 0, "pid": $0[kCGWindowOwnerPID as String] ?? 0,
                            "title": $0[kCGWindowName as String] ?? "", "bounds": $0[kCGWindowBounds as String] ?? [:]] }
            }
            details["systemBefore"] = systemWindows()
            let mainSiblingBefore = axFrame(mainSibling)
            let refusedBefore = axFrame(refused)
            let main = CGDisplayBounds(CGMainDisplayID())
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            _ = await wait { NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }
            window.contentView?.layoutSubtreeIfNeeded()
            let frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let cursorBefore = CGEvent(source: nil)?.location
            let row = returnAllButton.superview as? NSStackView
            checks["consoleGroupsReturnButtonsTogether"] = row?.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
                == ["回到主屏", "全部送回主屏"]
            checks["consoleReturnButtonTitleFits"] = returnAllButton.bounds.width >= (returnAllButton.cell?.cellSize.width ?? .infinity)
                && returnAllButton.bounds.height >= 32
            let heartbeatBefore = heartbeat
            returnAllButton.performClick(nil)
            checks["clickStartsAsyncReturnAndDisablesButton"] = returnAllTask != nil && !returnAllButton.isEnabled
            returnAllButton.performClick(nil)
            let nonMinimized = successful.first { axValue($0.window, kAXMinimizedAttribute) as? Bool != true }
            performWorkspaceWindowOperation(.minimize, target: nonMinimized)
            checks["concurrentMinimizeIsBlocked"] = nonMinimized.map { axValue($0.window, kAXMinimizedAttribute) as? Bool != true } == true
            checks["consoleReturnCompletes"] = await wait { returnAllTask == nil }
            checks["returnLeavesRunLoopResponsive"] = heartbeat - heartbeatBefore >= 8
            checks["allFourMovableWindowsReachMain"] = successful.count == 4 && successful.allSatisfy {
                axFrame($0.window).map { main.contains($0) } == true
            }
            checks["returnPreservesMinimizedState"] = axValue(minimized, kAXMinimizedAttribute) as? Bool == true
            checks["returnPreservesFittingWindowSizes"] = zip(successful, sizes).allSatisfy { axFrame($0.0.window)?.size == $0.1 }
            let positions = successful.compactMap { axFrame($0.window)?.origin }
            checks["returnedWindowsHaveDistinctPositions"] = positions.count == 4 && Set(positions.map { "\($0.x),\($0.y)" }).count == 4
            checks["sameAppMainWindowIsUnchanged"] = axFrame(mainSibling) == mainSiblingBefore
            checks["unmovableWindowStaysInWorkspace"] = axFrame(refused) == refusedBefore
            checks["failureDoesNotStopOtherApplication"] = axWorkspaceWindow(pid: second.processIdentifier, on: workspace.bounds) == nil
            checks["resultShowsSuccessCountAndFailureApp"] = returnAllStatus.stringValue.hasPrefix("已送回 4 个窗口\n未完成：")
                && returnAllStatus.toolTip?.contains("App 未接受窗口位置") == true
            checks["buttonEnabledAfterPartialFailure"] = returnAllButton.isEnabled && returnAllButton.title == "全部送回主屏"
            checks["returnKeepsFocus"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostBefore
            let cursorAfter = CGEvent(source: nil)?.location
            checks["returnKeepsMouse"] = cursorAfter == cursorBefore
            details["cursorBefore"] = cursorBefore.map { NSStringFromPoint($0) } ?? "unavailable"
            details["cursorAfter"] = cursorAfter.map { NSStringFromPoint($0) } ?? "unavailable"
            checks["workspaceAndReadinessUnchanged"] = workspace.displayID == id && workspace.revision == revision
                && oppoPreparedRevision == readiness && oppoTask == nil
            checks["returnAddsNoPreviewOrPolling"] = streamer == nil && client == nil && server == nil && timer == nil
            details["partialResult"] = returnAllStatus.stringValue
            details["partialErrors"] = returnAllStatus.toolTip ?? ""
            details["systemAfter"] = systemWindows()
            let after = successful.map { axFrame($0.window) }
            returnAllButton.performClick(nil)
            _ = await wait { returnAllTask == nil }
            checks["secondReturnDoesNotMoveMainWindowsAgain"] = zip(successful, after).allSatisfy { axFrame($0.0.window) == $0.1 }
                && axFrame(mainSibling) == mainSiblingBefore && returnAllStatus.stringValue.hasPrefix("已送回 0 个窗口\n未完成：")
            // A stopped fixture exercises a real AX timeout on the worker.
            let stalled = try await openFixture("stalled")
            let healthy = try await openFixture("healthy")
            guard let healthyWindow = axWorkspaceWindow(pid: healthy.processIdentifier, on: workspace.bounds) else {
                throw desktopError("健康测试窗口缺失")
            }
            kill(stalled.processIdentifier, SIGSTOP)
            let stalledHeartbeat = heartbeat
            let stalledReport = try await WorkspaceWindowReturn.sendAll(on: id, applications: [stalled, healthy])
            kill(stalled.processIdentifier, SIGCONT)
            checks["AXTimeoutReportedWithoutStoppingBatch"] = stalledReport.returnedCount == 1 && stalledReport.failures.count == 1
                && axFrame(healthyWindow).map { main.contains($0) } == true
            checks["AXTimeoutDoesNotBlockMainRunLoop"] = heartbeat - stalledHeartbeat >= 6
            details["timeoutResult"] = stalledReport.message
            let stalledWindow = axWorkspaceWindow(pid: stalled.processIdentifier, on: workspace.bounds)
            let stalledBefore = stalledWindow.flatMap(axFrame)
            var validContext = true
            do {
                _ = try await WorkspaceWindowReturn.sendAll(on: id, applications: [stalled], isCurrent: { validContext },
                    progress: { _, _ in validContext = false })
                checks["changedContextRejectsBatch"] = false
            } catch { checks["changedContextRejectsBatch"] = stalledWindow.flatMap(axFrame) == stalledBefore }
            do {
                _ = try await WorkspaceWindowReturn.sendAll(on: CGMainDisplayID(), applications: [first, second])
                checks["rejectsMainDisplayAsSource"] = false
            } catch { checks["rejectsMainDisplayAsSource"] = axFrame(mainSibling) == mainSiblingBefore }
            let empty = try await WorkspaceWindowReturn.sendAll(on: id, applications: [healthy])
            checks["emptyWorkspaceReturnsUsefulResult"] = empty.returnedCount == 0 && empty.failures.isEmpty
                && empty.message == "虚拟屏没有需要送回的应用窗口"
            sendAllWorkspaceWindowsHome()
            let canceled = returnAllTask
            stopSession()
            await canceled?.value
            checks["stopCancelsReturnWithoutMovingMoreWindows"] = returnAllTask == nil && !returnAllButton.isEnabled
                && returnAllStatus.isHidden && stalledWindow.flatMap(axFrame) == stalledBefore
        } catch {
            checks["returnTestCompleted"] = false
            details["error"] = error.localizedDescription
        }
        let result: [String: Any] = ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 },
            "checks": checks, "details": details, "displayID": id]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output, options: .atomic)
        }
        for fixture in fixtures { kill(fixture.processIdentifier, SIGCONT); fixture.terminate() }
        await pause(200)
        NSApp.terminate(nil)
    }
}
