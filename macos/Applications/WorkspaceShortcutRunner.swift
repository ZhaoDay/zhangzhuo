import AppKit

@MainActor
final class WorkspaceShortcutRunner {
    private let launcher: WorkspaceLauncher
    private let preferences: WorkspaceShortcutPreferences
    private let displayID: () -> CGDirectDisplayID
    private let isReady: () -> Bool
    private var task: Task<Void, Never>?

    init(launcher: WorkspaceLauncher, preferences: WorkspaceShortcutPreferences,
         displayID: @escaping () -> CGDirectDisplayID, isReady: @escaping () -> Bool) {
        self.launcher = launcher; self.preferences = preferences
        self.displayID = displayID; self.isReady = isReady
    }

    func cancel() { task?.cancel(); task = nil }

    func perform(_ id: UUID) {
        guard isReady(), let button = preferences.enabledButtons.first(where: { $0.id == id }) else { return }
        do {
            guard AXIsProcessTrusted() else { throw desktopError("请为掌桌开启辅助功能权限。") }
            let screen = displayID()
            guard screen != 0, CGDisplayIsActive(screen) == 1 else { return }
            let target: WorkspaceWindowTarget?
            if button.scope == .application {
                guard let visible = WorkspaceWindowTarget.visibleTargets(on: screen).first else {
                    throw desktopError("请先打开工作区里的应用窗口。")
                }
                target = visible
            } else { target = nil }
            cancel()
            launcher.collapse()
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    // Let menu tracking finish before emitting a new key sequence.
                    try await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, self.isReady(), self.displayID() == screen,
                          self.preferences.enabledButtons.contains(button) else { return }
                    if let target {
                        try target.validate()
                        guard let visible = WorkspaceWindowTarget.visibleTargets(on: screen).first,
                              visible.application.processIdentifier == target.application.processIdentifier,
                              CFEqual(visible.window, target.window) else {
                            throw desktopError("当前工作区应用已变化，请重试。")
                        }
                        let focused = try? WorkspaceWindowTarget.capture(on: screen)
                        if focused?.application.processIdentifier != target.application.processIdentifier
                            || focused.map({ CFEqual($0.window, target.window) }) != true {
                            try await activateWorkspaceWindow(target.application, window: target.window, on: CGDisplayBounds(screen))
                        }
                        let recipient = try WorkspaceWindowTarget.capture(on: screen)
                        guard CFEqual(recipient.window, target.window), !Task.isCancelled,
                              self.isReady(), self.displayID() == screen,
                              self.preferences.enabledButtons.contains(button) else { return }
                    }
                    if button.shouldMovePointerToWorkspace { try moveShortcutPointerToWorkspace(screen) }
                    postShortcut(button.stroke, targetPID: target?.application.processIdentifier)
                } catch is CancellationError { }
                catch { self.launcher.showFeedback(error.localizedDescription) }
            }
        } catch { launcher.showFeedback(error.localizedDescription) }
    }
}
