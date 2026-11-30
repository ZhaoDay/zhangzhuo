import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

struct DesktopDemoInfo: Codable {
    var session: String
    var pid: Int32
    var windowID: Int
    var displayID: UInt32
    var clicks: Int
    var escape: Int
    var controlC: Int
    var text: String
    var animated: Bool
    var buttonX: Double
    var buttonY: Double
    var editorX: Double
    var editorY: Double
    var animationX: Double
    var animationY: Double
    var markerX: Double
    var markerY: Double
}

private final class DemoButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class DemoMarker: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 19.0 / 255, green: 153.0 / 255, blue: 230.0 / 255, alpha: 1).setFill()
        bounds.fill()
    }
}

@MainActor
final class WorkspaceDemoDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var window: NSWindow!
    private var editor: NSTextView!
    private var button: NSButton!
    private var animationButton: NSButton!
    private var status: NSTextField!
    private var clock: NSTextField!
    private var timer: Timer?
    private var monitor: Any?
    private var clicks = 0
    private var escape = 0
    private var controlC = 0
    private var animated = true
    private var tick = 0
    private let marker = DemoMarker(frame: NSRect(x: 4, y: 4, width: 18, height: 18))
    private let session = desktopArgument("--demo-session") ?? ""
    private let infoPath = desktopArgument("--demo-info") ?? "/tmp/loupe-demo.json"
    private let displayID = UInt32(desktopArgument("--demo-display") ?? "0") ?? 0
    private let parentPID = Int32(desktopArgument("--demo-parent") ?? "0") ?? 0
    private var visibilityPath: URL { URL(fileURLWithPath: infoPath).appendingPathExtension("visibility") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else { print("desktop demo: virtual display not found"); NSApp.terminate(nil); return }
        window = NSWindow(contentRect: screen.frame.insetBy(dx: 18, dy: 18),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false, screen: screen)
        window.title = "Loupe 虚拟屏示例"
        window.isReleasedWhenClosed = false
        window.sharingType = .readOnly
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.075, blue: 0.11, alpha: 1)
        let root = NSView()
        window.contentView = root
        let title = label("你好，虚拟小屏", size: 34, weight: .semibold)
        let subtitle = label("通过预览点击、输入和控制", size: 23)
        subtitle.textColor = .secondaryLabelColor
        button = DemoButton(title: "点我测试：0 次", target: self, action: #selector(clicked))
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 27, weight: .medium)
        button.heightAnchor.constraint(equalToConstant: 58).isActive = true
        status = label("Esc 0 次   ·   Ctrl+C 0 次", size: 23)
        clock = label("实时画面", size: 23)
        clock.font = .monospacedSystemFont(ofSize: 23, weight: .regular)
        animationButton = DemoButton(title: "暂停画面（测静态重连）", target: self, action: #selector(toggleAnimation))
        animationButton.bezelStyle = .rounded
        animationButton.font = .systemFont(ofSize: 23)
        animationButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let editorTitle = label("输入区 · 支持中文", size: 25, weight: .medium)
        editor = NSTextView()
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 27, weight: .regular)
        editor.textColor = .white
        editor.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1)
        editor.insertionPointColor = .white
        editor.textContainerInset = NSSize(width: 14, height: 14)
        editor.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        let stack = NSStackView(views: [title, subtitle, button, status, clock, animationButton, editorTitle, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = screen.frame.height < 900 ? 12 : 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        root.addSubview(marker)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        window.setFrame(screen.frame.insetBy(dx: 18, dy: 18), display: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(editor)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type != .keyDown {
                // postToPid delivers a mouse event without WindowServer assigning
                // an AppKit window. Rebind it inside this isolated test scene.
                if event.window == nil {
                    return NSEvent.mouseEvent(with: event.type,
                        location: self.window.convertPoint(fromScreen: event.locationInWindow),
                        modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                        windowNumber: self.window.windowNumber, context: nil,
                        eventNumber: event.eventNumber, clickCount: max(1, event.clickCount), pressure: event.pressure)
                }
                return event
            }
            if event.keyCode == 53 {
                self.escape += 1; self.refreshStatus(); return nil
            }
            if event.modifierFlags.contains(.control), event.keyCode == 8 {
                self.controlC += 1; self.refreshStatus(); return nil
            }
            return event
        }
        timer = Timer.scheduledTimer(timeInterval: 1.0 / 30, target: self,
            selector: #selector(tickDemo), userInfo: nil, repeats: true)
        publish()
        print("desktop demo: ready on display \(displayID), pid \(getpid()), visible \(window.isVisible), activeSpace \(window.isOnActiveSpace), frame \(window.frame)")
        let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber))
        print("desktop demo WindowServer: \(String(describing: windows))")
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = .white
        return field
    }
    @objc private func tickDemo() {
        if parentPID > 0, kill(parentPID, 0) != 0 { NSApp.terminate(nil); return }
        tick += 1
        if tick == 30 {
            print("desktop demo settled: screen \(String(describing: window.screen?.frame)), occlusion \(window.occlusionState.rawValue), visible \(window.isVisible)")
            print("desktop demo settled WindowServer: \(String(describing: CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber))))")
        }
        if animated {
            let dots = String(repeating: "●", count: (tick / 3) % 12 + 1)
            clock.stringValue = String(format: "%05.1f s  %@", Double(tick) / 30, dots)
        }
        if tick % 6 == 0 {
            if let state = try? String(contentsOf: visibilityPath, encoding: .utf8) {
                if state == "hidden", window.isVisible { window.orderOut(nil) }
                if state == "visible", !window.isVisible { window.orderFrontRegardless() }
            }
            publish()
        }
    }
    @objc private func clicked() { clicks += 1; button.title = "点我测试：\(clicks) 次"; publish() }
    @objc private func toggleAnimation() {
        animated.toggle()
        animationButton.title = animated ? "暂停画面（测静态重连）" : "恢复实时画面"
        publish()
    }
    private func refreshStatus() { status.stringValue = "Esc \(escape) 次   ·   Ctrl+C \(controlC) 次"; publish() }
    func textDidChange(_ notification: Notification) { publish() }
    private func quartzCenter(_ view: NSView) -> CGPoint {
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let screenPoint = window.convertPoint(toScreen: point)
        return CGPoint(x: screenPoint.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screenPoint.y)
    }
    private func publish() {
        guard window != nil else { return }
        let buttonPoint = quartzCenter(button!)
        let editorPoint = quartzCenter(editor!)
        let animationPoint = quartzCenter(animationButton!)
        let markerPoint = quartzCenter(marker)
        let info = DesktopDemoInfo(session: session, pid: getpid(), windowID: window.windowNumber,
            displayID: displayID, clicks: clicks, escape: escape, controlC: controlC,
            text: editor.string, animated: animated, buttonX: buttonPoint.x, buttonY: buttonPoint.y,
            editorX: editorPoint.x, editorY: editorPoint.y, animationX: animationPoint.x, animationY: animationPoint.y,
            markerX: markerPoint.x, markerY: markerPoint.y)
        if let data = try? JSONEncoder().encode(info) { try? data.write(to: URL(fileURLWithPath: infoPath), options: .atomic) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
