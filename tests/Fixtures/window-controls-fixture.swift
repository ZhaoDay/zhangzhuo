import AppKit
import ApplicationServices

final class FixtureWindow: NSWindow {
    var alternateAccessibilityTitle: String?
    override func accessibilityTitle() -> String? {
        alternateAccessibilityTitle ?? super.accessibilityTitle()
    }
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0 }
}

final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var mainSibling: NSWindow?
    var timer: Timer?
    let output = URL(fileURLWithPath: CommandLine.arguments[2])
    var closeRequested = false
    var zoomIn = 0
    var zoomOut = 0
    var zoomReset = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        let id = UInt32(CommandLine.arguments[1])!
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { NSApp.terminate(nil); return }
        window = FixtureWindow(contentRect: NSRect(x: screen.frame.minX + 30, y: screen.frame.maxY - 400, width: 400, height: 320),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Loupe 窗口按钮专用测试"
        if CommandLine.arguments.contains("--different-accessibility-title") {
            (window as? FixtureWindow)?.alternateAccessibilityTitle = "浏览器窗口的辅助功能标题"
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        if CommandLine.arguments.count > 3, let width = Double(CommandLine.arguments[3]) {
            window.minSize = NSSize(width: width, height: 180)
        }
        window.setFrame(NSRect(x: screen.frame.minX + 30, y: screen.frame.maxY - 400, width: 400, height: 320), display: true)
        window.contentView?.addSubview(NSTextField(labelWithString: "只用于测试的空窗口"))
        if CommandLine.arguments.contains("--main-window"), let main = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
        }) {
            mainSibling = NSWindow(contentRect: NSRect(x: main.visibleFrame.minX + 60,
                y: main.visibleFrame.maxY - 340, width: 420, height: 260),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            mainSibling?.title = "Loupe 主屏同应用专用测试"
            mainSibling?.isReleasedWhenClosed = false
            mainSibling?.orderFront(nil)
        }
        window.makeKeyAndOrderFront(nil)
        window.setFrame(NSRect(x: screen.frame.minX + 30, y: screen.frame.maxY - 400, width: 400, height: 320), display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.window.makeKeyAndOrderFront(nil)
            self?.write()
        }
        let menu = NSMenu()
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let view = NSMenu()
        for (title, selector, key) in [("Larger", #selector(increase), "+"), ("Smaller", #selector(decrease), "-"), ("Default Size", #selector(resetZoom), "0")] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = [.command]
            view.addItem(item)
        }
        viewItem.submenu = view
        menu.addItem(viewItem)
        NSApp.mainMenu = menu
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.write() }
        write()
    }
    @objc func increase() { zoomIn += 1; write() }
    @objc func decrease() { zoomOut += 1; write() }
    @objc func resetZoom() { zoomReset += 1; write() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { closeRequested = true; return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { write(terminate: true); return .terminateNow }
    func write(terminate: Bool = false) {
        let value: [String: Any] = ["pid": getpid(), "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, "minimized": window?.isMiniaturized ?? false,
            "visible": window?.isVisible ?? false, "closeRequested": closeRequested, "terminateRequested": terminate,
            "frame": window.map { NSStringFromRect($0.frame) } ?? "",
            "mainSiblingFrame": mainSibling.map { NSStringFromRect($0.frame) } ?? "",
            "mainSiblingVisible": mainSibling?.isVisible ?? false]
            .merging(["zoomIn": zoomIn, "zoomOut": zoomOut, "zoomReset": zoomReset, "fullScreen": window?.styleMask.contains(.fullScreen) ?? false]) { first, _ in first }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output, options: .atomic)
        }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
app.delegate = fixture
app.run()
