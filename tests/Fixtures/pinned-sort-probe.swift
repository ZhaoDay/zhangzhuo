import AppKit
import ApplicationServices

@MainActor
final class SortProbe: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let list = PinnedApplicationList()
    var handles: [PinnedApplicationDragHandle] = []
    var labels: [NSTextField] = []
    var order = ["A", "B", "C", "D"]
    var moves: [[Int]] = []
    var checks: [String: Bool] = [:]
    let output = URL(fileURLWithPath: CommandLine.arguments[1])
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 120, y: 250, width: 420, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Loupe 排序专用测试"
        window.isReleasedWhenClosed = false
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 12; list.itemCount = 4
        list.frame = NSRect(x: 20, y: 20, width: 380, height: 260)
        window.contentView?.addSubview(list)
        for index in 0..<4 {
            let handle = PinnedApplicationDragHandle(); handle.list = list; handle.index = index; handle.canDrag = true
            let label = NSTextField(labelWithString: order[index]); label.font = .systemFont(ofSize: 18)
            let row = NSStackView(views: [handle, label]); row.orientation = .horizontal; row.spacing = 12
            list.addArrangedSubview(row)
            NSLayoutConstraint.activate([row.widthAnchor.constraint(equalTo: list.widthAnchor), row.heightAnchor.constraint(equalToConstant: 44), handle.widthAnchor.constraint(equalToConstant: 24), handle.heightAnchor.constraint(equalToConstant: 40)])
            handles.append(handle); labels.append(label); handle.applicationName = order[index]
        }
        list.onMove = { [weak self] source, destination in
            guard let self else { return }
            let name = order.remove(at: source); order.insert(name, at: destination); moves.append([source, destination])
            for index in 0..<4 { labels[index].stringValue = order[index]; handles[index].applicationName = order[index] }
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        window.contentView?.layoutSubtreeIfNeeded()
        Task { @MainActor in await run() }
    }
    func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    func global(_ local: NSPoint) -> CGPoint {
        let point = window.convertPoint(toScreen: local)
        return CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }
    func post(_ type: CGEventType, at point: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap) }
    func drag(from source: Int, to destination: Int) async {
        let start = global(handles[source].convert(NSPoint(x: 12, y: 20), to: nil))
        let row = list.arrangedSubviews[destination]
        let upper = list.isFlipped ? row.frame.minY + 3 : row.frame.maxY - 3
        let lower = list.isFlipped ? row.frame.maxY - 3 : row.frame.minY + 3
        let local = list.convert(NSPoint(x: 120, y: destination > source ? lower : upper), to: nil)
        let end = global(local)
        post(.mouseMoved, at: start); await pause(80); post(.leftMouseDown, at: start); await pause(80)
        for step in 1...15 {
            let t = CGFloat(step) / 15
            post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x-start.x)*t, y: start.y + (end.y-start.y)*t)); await pause(35)
        }
        post(.leftMouseUp, at: end); await pause(200)
    }
    func run() async {
        await pause(300)
        let originalPointer = CGEvent(source: nil)?.location
        checks["accessibilityTrusted"] = AXIsProcessTrusted()
        await drag(from: 0, to: 3)
        checks["actualDragFirstToLast"] = order == ["B", "C", "D", "A"] && moves == [[0,3]]
        await drag(from: 3, to: 0)
        checks["actualDragLastToFirst"] = order == ["A", "B", "C", "D"] && moves == [[0,3],[3,0]]
        let result: [String: Any] = ["passed": checks.values.allSatisfy { $0 }, "checks": checks, "order": order, "moves": moves]
        if let originalPointer { CGWarpMouseCursorPosition(originalPointer) }
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]).write(to: output)
        window.close(); NSApp.terminate(nil)
    }
}
@main struct Main {
    @MainActor static func main() { let app = NSApplication.shared; let delegate = SortProbe(); app.delegate = delegate; app.setActivationPolicy(.regular); app.run() }
}
