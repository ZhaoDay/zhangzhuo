import AppKit

/// One action path for the production controller and the isolated UI probe.
/// History is recorded on activation and explicit app selection, without polling.
@MainActor
final class WorkspaceWindowActions {
    private let launcher: WorkspaceLauncher
    private let displayID: () -> CGDirectDisplayID
    private var history: [WorkspaceWindowTarget] = []
    private var observer: NSObjectProtocol?
    private var activationTask: Task<Void, Never>?
    private var switchTask: Task<Void, Never>?
    private var lastMinimize: TimeInterval = -.infinity
    #if WORKSPACE_TESTING
    var isSwitching: Bool { switchTask != nil }
    #endif

    init(launcher: WorkspaceLauncher, displayID: @escaping () -> CGDirectDisplayID) {
        self.launcher = launcher
        self.displayID = displayID
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleActivationCapture() }
        }
    }

    private func scheduleActivationCapture() {
        activationTask?.cancel()
        activationTask = Task { @MainActor [weak self] in
            // Activation can arrive before AX publishes the new focused window.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self,
                  let target = try? WorkspaceWindowTarget.capture(on: displayID()) else { return }
            remember(target)
        }
    }

    func remember(_ target: WorkspaceWindowTarget) {
        guard target.displayID == displayID(), (try? target.validate(allowMinimized: true)) != nil else { return }
        history.removeAll { $0.application.processIdentifier == target.application.processIdentifier }
        history.insert(target, at: 0)
        history = Array(history.prefix(8))
    }

    func rememberCurrent() {
        if let target = try? WorkspaceWindowTarget.captureVisible(on: displayID()) { remember(target) }
    }

    @discardableResult
    func perform(_ operation: WorkspaceWindowOperation, target: WorkspaceWindowTarget? = nil) -> Bool {
        do {
            if case .minimize = operation,
               switchTask != nil || ProcessInfo.processInfo.systemUptime - lastMinimize < 0.6 { return false }
            let target = try target ?? (operation == .minimize
                ? WorkspaceWindowTarget.captureVisible(on: displayID())
                : WorkspaceWindowTarget.capture(on: displayID()))
            try target.perform(operation)
            switch operation {
            case .minimize:
                remember(target)
                lastMinimize = ProcessInfo.processInfo.systemUptime
                launcher.setStatus("窗口已最小化，点应用可重新打开")
            case .close: launcher.setStatus("已请求关闭窗口；未保存内容按 App 提示处理")
            case .quit: launcher.setStatus("已请求退出 \(target.application.localizedName ?? "App")")
            }
            launcher.collapse()
            return true
        } catch {
            print("workspace window \(operation) failed: \(error.localizedDescription)")
            launcher.showFeedback(error.localizedDescription)
            return false
        }
    }

    func switchToPreviousApplication() {
        guard switchTask == nil else { return }
        let id = displayID()
        let visible = WorkspaceWindowTarget.visibleTargets(on: id)
        let current = visible.first
        // Seed once when attaching to an already populated workspace. Later
        // switches use actual history; removing a previous window must not
        // silently select an unrelated app further down the window stack.
        if history.isEmpty { for target in visible.reversed() { remember(target) } }
        if let current { remember(current) }
        history.removeAll { $0.displayID != id || (try? $0.validate(allowMinimized: true)) == nil }
        guard let previous = history.first(where: { $0.application.processIdentifier != current?.application.processIdentifier }) else {
            launcher.showFeedback("请先在工作区打开另一个应用")
            return
        }
        launcher.collapse()
        switchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { switchTask = nil }
            do {
                try previous.validate(allowMinimized: true)
                if axValue(previous.window, kAXMinimizedAttribute) as? Bool == true {
                    guard AXUIElementSetAttributeValue(previous.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
                        throw desktopError("上一个应用暂时无法恢复")
                    }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                try Task.checkCancellation()
                guard displayID() == id else { return }
                try previous.validate()
                try await activateWorkspaceWindow(previous.application, window: previous.window, on: CGDisplayBounds(id))
                try Task.checkCancellation()
                guard displayID() == id else { return }
                try previous.validate()
                remember(previous)
                launcher.setStatus("已切换到 \(previous.application.localizedName ?? "上一个应用")")
            } catch {
                guard !Task.isCancelled else { return }
                launcher.showFeedback(error.localizedDescription)
                print("workspace switch failed: \(error.localizedDescription)")
            }
        }
    }

    func cancelPendingActions() {
        activationTask?.cancel(); activationTask = nil
        switchTask?.cancel(); switchTask = nil
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        resetSession()
    }

    func resetSession() {
        cancelPendingActions(); history.removeAll(); lastMinimize = -.infinity
    }
}
