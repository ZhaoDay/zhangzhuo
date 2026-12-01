import AppKit
import ApplicationServices

@main
struct WorkspaceApp {
    static var retained: AppDelegate?
    #if WORKSPACE_TESTING
    static var retainedDemo: WorkspaceDemoDelegate?
    static var retainedLauncherProbe: WorkspaceLauncherProbe?
    static var retainedShortcutProbe: WorkspaceShortcutProbe?
    static var retainedRecoveryProbe: WorkspaceConnectionRecoveryProbe?
    #endif

    @MainActor
    static func main() {
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        freopen(logs.appendingPathComponent("Loupe.log").path, "a", stdout)
        freopen(logs.appendingPathComponent("Loupe.log").path, "a", stderr)
        setvbuf(stdout, nil, _IONBF, 0)
        let app = NSApplication.shared
        WorkspaceAppearance.saved().apply()
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            app.applicationIconImage = NSImage(contentsOf: url)
        }
        #if WORKSPACE_TESTING
        if CommandLine.arguments.contains("--desktop-demo") {
            let delegate = WorkspaceDemoDelegate()
            retainedDemo = delegate; app.delegate = delegate
            app.setActivationPolicy(.accessory); app.run(); return
        }
        if CommandLine.arguments.contains("--recovery-probe") {
            let delegate = WorkspaceConnectionRecoveryProbe()
            retainedRecoveryProbe = delegate; app.delegate = delegate
            app.setActivationPolicy(.accessory); app.run(); return
        }
        if CommandLine.arguments.contains("--launcher-probe") {
            let delegate = WorkspaceLauncherProbe()
            retainedLauncherProbe = delegate; app.delegate = delegate
            app.setActivationPolicy(.accessory); app.run(); return
        }
        if CommandLine.arguments.contains("--shortcut-probe") {
            let delegate = WorkspaceShortcutProbe()
            retainedShortcutProbe = delegate; app.delegate = delegate
            // The editor is a console sheet; exercise the production activation policy.
            app.setActivationPolicy(.regular); app.run(); return
        }
        #endif
        if CommandLine.arguments.contains("--host") {
            print("The legacy Android streaming host has been archived. Open the workspace normally.")
            return
        }
        let delegate = AppDelegate()
        retained = delegate; app.delegate = delegate
        app.setActivationPolicy(.regular); app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var controller: WorkspaceController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 20, height: 20); image.isTemplate = true
            statusItem.button?.image = image
        }
        statusItem.button?.setAccessibilityLabel(AppBranding.name)
        let menu = NSMenu(); menu.delegate = self; statusItem.menu = menu
        print("launch: screenRecording=\(CGPreflightScreenCaptureAccess()) accessibility=\(AXIsProcessTrusted()) at \(Bundle.main.bundlePath)")
        showConsole()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func handleWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.controller?.recoverAfterWake() }
    }
    func applicationWillTerminate(_ notification: Notification) { controller?.stop() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConsole(); return true
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: controller?.workspaceSummary ?? AppBranding.name + " 工作区", action: nil, keyEquivalent: "")
        status.isEnabled = false; menu.addItem(status)
        let console = NSMenuItem(title: "显示控制台", action: #selector(showConsole), keyEquivalent: "")
        console.target = self; menu.addItem(console); menu.addItem(.separator())
        menu.addItem(withTitle: "退出 " + AppBranding.name, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }
    @objc private func showConsole() {
        if NSApp.mainMenu == nil {
            let main = NSMenu(); let item = NSMenuItem(); let submenu = NSMenu(title: AppBranding.name)
            submenu.addItem(withTitle: "退出 " + AppBranding.name, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.submenu = submenu; main.addItem(item); NSApp.mainMenu = main
        }
        if controller == nil {
            controller = WorkspaceController()
            #if WORKSPACE_TESTING
            if desktopArgument("--lifecycle-test-output") != nil || desktopArgument("--layout-test-output") != nil { controller?.workspaceEnabled = true }
            #endif
        }
        controller?.show()
    }
}
