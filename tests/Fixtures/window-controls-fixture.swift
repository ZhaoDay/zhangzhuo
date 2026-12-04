import AppKit
import ApplicationServices

final class FixtureDesktopArea: NSScrollView {
    override func accessibilityFrame() -> NSRect {
        let id = (Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureNonWindowDisplayID") as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }?.frame ?? .zero
    }
}

final class FixtureUnexposedWindow: NSWindow {}

final class FixtureApplication: NSApplication {
    private lazy var desktopArea: FixtureDesktopArea = {
        let area = FixtureDesktopArea()
        area.setAccessibilityParent(self)
        return area
    }()
    override func accessibilityWindows() -> [Any]? {
        let windows = (super.accessibilityWindows() ?? []).filter { !($0 is FixtureUnexposedWindow) }
        guard Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureNonWindowDisplayID") != nil else { return windows }
        return [desktopArea] + windows
    }
}

final class FixtureWindow: NSWindow {
    var alternateAccessibilityTitle: String?
    var refusesAccessibilityPosition = false
    var clampsOversizedPosition = false
    var stallsAfterDeminiaturize = false
    var restoreStalls = 0
    override func setAccessibilityMinimized(_ minimized: Bool) {
        super.setAccessibilityMinimized(minimized)
        if !minimized, stallsAfterDeminiaturize {
            restoreStalls += 1
            // Answer the setter, then simulate a browser's busy AX server
            // during restoration, longer than the inventory's 150 ms timeout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                Thread.sleep(forTimeInterval: 0.65)
            }
        }
    }
    private func clamped(_ point: NSPoint, size: NSSize) -> NSPoint {
        guard clampsOversizedPosition,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x:point.x+40,y:point.y+40)) }),
              size.width > screen.frame.width else { return point }
        return NSPoint(x:screen.frame.minX,y:point.y)
    }
    override func setFrameOrigin(_ position: NSPoint) {
        if !refusesAccessibilityPosition { super.setFrameOrigin(clamped(position,size:frame.size)) }
    }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if !refusesAccessibilityPosition {
            super.setFrame(frameRect, display: flag)
            if clampsOversizedPosition {
                let position = clamped(frame.origin,size:frame.size)
                if position != frame.origin { super.setFrameOrigin(position) }
            }
        }
    }
    override func accessibilityTitle() -> String? {
        alternateAccessibilityTitle ?? super.accessibilityTitle()
    }
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0 }
}

final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var mainSibling: NSWindow?
    var workspaceSiblings: [NSWindow] = []
    var unexposedWindow: NSWindow?
    var timer: Timer?
    let output = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2]
        : Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureStatePath") as? String ?? NSTemporaryDirectory()+"workspace-fixture.json")
    var reopenRequests = 0
    var closeRequested = false
    var zoomIn = 0
    var zoomOut = 0
    var zoomReset = 0
    var keyEvents: [[String: Any]] = []
    var keyMonitor: Any?
    var previewInput: NSTextField?
    var previewClicks = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--shortcut-keys") {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                self?.keyEvents.append(["type": event.type == .keyDown ? "down" : "up", "keyCode": event.keyCode,
                    "modifiers": event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue,
                    "keyWindow": NSApp.keyWindow?.windowNumber ?? 0])
                self?.write()
                return event
            }
        }
        let delay = (Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureInitialWindowDelay") as? NSNumber)?.doubleValue ?? 0
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now()+delay) { [weak self] in self?.createInitialWindow() }
        } else { createInitialWindow() }
    }
    func createInitialWindow() {
        let id = CommandLine.arguments.count > 1 ? UInt32(CommandLine.arguments[1])!
            : (Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureDisplayID") as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { NSApp.terminate(nil); return }
        window = FixtureWindow(contentRect: NSRect(x: screen.frame.minX + 30, y: screen.frame.maxY - 400, width: 400, height: 320),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Loupe 窗口按钮专用测试"
        (window as? FixtureWindow)?.clampsOversizedPosition = Bundle.main.object(forInfoDictionaryKey:"WorkspaceFixtureClampOversizedPosition") as? Bool == true
        if CommandLine.arguments.contains("--different-accessibility-title") {
            (window as? FixtureWindow)?.alternateAccessibilityTitle = "浏览器窗口的辅助功能标题"
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        if CommandLine.arguments.count > 3, let width = Double(CommandLine.arguments[3]) {
            window.minSize = NSSize(width: width, height: 180)
        } else if let width = Bundle.main.object(forInfoDictionaryKey:"WorkspaceFixtureMinimumWidth") as? NSNumber {
            window.minSize = NSSize(width:width.doubleValue,height:180)
        }
        window.setFrame(NSRect(x: screen.frame.minX + 30, y: screen.frame.maxY - 400, width: 400, height: 320), display: true)
        window.contentView?.addSubview(NSTextField(labelWithString: "只用于测试的空窗口"))
        if CommandLine.arguments.contains("--preview-input") {
            let input = NSTextField(frame: NSRect(x: 24, y: 220, width: 300, height: 30))
            input.setAccessibilityLabel("Preview input")
            window.contentView?.addSubview(input); previewInput = input
            let button = NSButton(title: "Preview click", target: self, action: #selector(recordPreviewClick))
            button.frame = NSRect(x: 24, y: 165, width: 160, height: 36)
            window.contentView?.addSubview(button)
        }
        if CommandLine.arguments.contains("--return-all-windows") {
            for (index, title) in ["Loupe 批量遮挡窗口", "Loupe 批量最小化窗口", "Loupe 批量拒绝移动窗口"].enumerated() {
                let transientRestore = index == 1 && CommandLine.arguments.contains("--transient-ax-restore")
                let height: CGFloat = transientRestore ? screen.frame.height - 100 : 320
                let sibling = FixtureWindow(contentRect: NSRect(x: screen.frame.minX + 30,
                    y: screen.frame.maxY - height - 80, width: 400, height: height),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
                sibling.title = title
                sibling.isReleasedWhenClosed = false
                sibling.orderFront(nil)
                sibling.setFrame(NSRect(x: screen.frame.minX + 30,
                    y: screen.frame.maxY - height - 80, width: 400, height: height), display: true)
                sibling.refusesAccessibilityPosition = index == 2 && !CommandLine.arguments.contains("--allow-all-window-moves")
                sibling.stallsAfterDeminiaturize = transientRestore
                workspaceSiblings.append(sibling)
            }
            workspaceSiblings[1].miniaturize(nil)
        }
        if CommandLine.arguments.contains("--hidden-unexposed-window") || CommandLine.arguments.contains("--visible-unexposed-window") {
            let internalWindow = FixtureUnexposedWindow(contentRect: NSRect(x: screen.frame.minX + 40,
                y: screen.frame.maxY - 500, width: 420, height: 320),
                styleMask: [.borderless], backing: .buffered, defer: false)
            internalWindow.title = "Loupe 不公开辅助功能的内部窗口"
            internalWindow.isReleasedWhenClosed = false
            internalWindow.orderFront(nil)
            if CommandLine.arguments.contains("--hidden-unexposed-window") { internalWindow.orderOut(nil) }
            unexposedWindow = internalWindow
        }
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
    @objc func recordPreviewClick() { previewClicks += 1; write() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { closeRequested = true; return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopenRequests += 1
        if Bundle.main.object(forInfoDictionaryKey: "WorkspaceFixtureIgnoreReopen") as? Bool != true,
           let window, !flag {
            closeRequested = false
            window.makeKeyAndOrderFront(nil)
        }
        write()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { write(terminate: true); return .terminateNow }
    func write(terminate: Bool = false) {
        let value: [String: Any] = ["pid": getpid(), "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, "minimized": window?.isMiniaturized ?? false,
            "visible": window?.isVisible ?? false, "closeRequested": closeRequested, "terminateRequested": terminate,
            "reopenRequests": reopenRequests,
            "keyEvents": keyEvents,
            "previewText": previewInput?.stringValue ?? "", "previewClicks": previewClicks,
            "windowID": window?.windowNumber ?? 0,
            "unexposedWindowID": unexposedWindow?.windowNumber ?? 0,
            "unexposedWindowVisible": unexposedWindow?.isVisible ?? false,
            "restoreStalls": workspaceSiblings.reduce(0) { $0 + (($1 as? FixtureWindow)?.restoreStalls ?? 0) },
            "frame": window.map { NSStringFromRect($0.frame) } ?? "",
            "screenID": window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber ?? 0,
            "screenFrame": window?.screen.map { NSStringFromRect($0.frame) } ?? "",
            "mainSiblingFrame": mainSibling.map { NSStringFromRect($0.frame) } ?? "",
            "mainSiblingVisible": mainSibling?.isVisible ?? false,
            "workspaceWindows": workspaceSiblings.map {
                ["title": $0.title, "frame": NSStringFromRect($0.frame), "minimized": $0.isMiniaturized, "visible": $0.isVisible] as [String: Any]
            }]
            .merging(["zoomIn": zoomIn, "zoomOut": zoomOut, "zoomReset": zoomReset, "fullScreen": window?.styleMask.contains(.fullScreen) ?? false]) { first, _ in first }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output, options: .atomic)
        }
    }
}
let app = FixtureApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
app.delegate = fixture
app.run()
