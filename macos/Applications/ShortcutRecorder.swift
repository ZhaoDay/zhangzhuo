import AppKit
import Carbon

/// An active HID tap consumes the recording gesture before global hotkeys see it.
/// The tap exists only while this button has keyboard focus in the editor sheet.
final class ShortcutRecorderButton: NSButton {
    var stroke: WorkspaceKeyStroke? { didSet { if !isRecording { updateTitle() } } }
    var onError: ((String) -> Void)?
    var onChange: ((WorkspaceKeyStroke?) -> Void)?
    private(set) var isRecording = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var resignObserver: NSObjectProtocol?
    private var finishingKey: CGKeyCode?

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        font = .systemFont(ofSize: 16, weight: .medium)
        target = self; action = #selector(beginRecording)
        identifier = NSUserInterfaceItemIdentifier("zhangzhuo-shortcut-recorder")
        toolTip = "点击后按下快捷键；Esc取消，单独按删除键清除。"
        updateTitle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }

    private func updateTitle() {
        title = stroke?.title ?? "点击录制快捷键"
        setAccessibilityLabel("快捷键：" + (stroke?.title ?? "未设置"))
    }

    @objc func beginRecording() {
        guard !isRecording, let window else { return }
        guard AXIsProcessTrusted() else { onError?("请先为掌桌开启辅助功能权限，再录制快捷键。"); return }
        guard window.isKeyWindow, NSApp.isActive else {
            onError?("请先点击编辑窗口，再录制快捷键。")
            return
        }
        window.makeFirstResponder(self)
        guard window.firstResponder === self else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let recorder = Unmanaged<ShortcutRecorderButton>.fromOpaque(context).takeUnretainedValue()
                return recorder.consume(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: context) else {
            onError?("无法录制快捷键，请检查掌桌的辅助功能权限。")
            return
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        isRecording = true; finishingKey = nil
        title = "按下快捷键…"
        setAccessibilityLabel("正在录制快捷键，按Esc取消")
        onError?("")
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: window, queue: .main) { [weak self] _ in self?.endRecording() }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func consume(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if isRecording, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard isRecording else { return false }
        guard window?.isKeyWindow == true, window?.firstResponder === self else { endRecording(); return false }
        if type == .flagsChanged { return true }
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if let finishingKey {
            if type == .keyUp, code == finishingKey { DispatchQueue.main.async { [weak self] in self?.endRecording() } }
            return true
        }
        guard type == .keyDown else { return true }
        let flags = event.flags.intersection(WorkspaceKeyStroke.modifierMask)
        if code == 53, flags.isEmpty { finishingKey = code; return true }
        if [51,117].contains(code), flags.isEmpty {
            stroke = nil; onChange?(nil); finishingKey = code; return true
        }
        guard ![54,55,56,57,58,59,60,61,62,63].contains(code) else { return true }
        let captured = WorkspaceKeyStroke(keyCode: code, modifiers: flags.rawValue, keyLabel: Self.keyLabel(code))
        guard captured.isValid else { return true }
        stroke = captured; onChange?(captured); finishingKey = code
        return true
    }

    func endRecording() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        tap = nil; source = nil; resignObserver = nil
        isRecording = false; finishingKey = nil; updateTitle()
    }
    override func resignFirstResponder() -> Bool { endRecording(); return super.resignFirstResponder() }
    deinit { endRecording() }

    private static func keyLabel(_ code: CGKeyCode) -> String {
        let special: [CGKeyCode: String] = [36:"↩",48:"⇥",49:"空格",51:"⌫",53:"Esc",65:"小数点",
            67:"*",69:"+",71:"Clear",75:"/",76:"⌤",78:"−",81:"=",82:"0",83:"1",84:"2",85:"3",
            86:"4",87:"5",88:"6",89:"7",91:"8",92:"9",96:"F5",97:"F6",98:"F7",99:"F3",100:"F8",
            101:"F9",103:"F11",105:"F13",106:"F16",107:"F14",109:"F10",111:"F12",113:"F15",
            114:"Help",115:"Home",116:"Page Up",117:"⌦",118:"F4",119:"End",120:"F2",121:"Page Down",
            122:"F1",123:"←",124:"→",125:"↓",126:"↑",64:"F17",79:"F18",80:"F19",90:"F20"]
        if let label = special[code] { return label }
        let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        if let property = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
            var dead: UInt32 = 0; var length = 0
            var buffer = [UniChar](repeating: 0, count: 8)
            let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, buffer.count, &length, &buffer)
            if result == noErr, length > 0 { return String(utf16CodeUnits: buffer, count: length).uppercased() }
        }
        return "键\(code)"
    }
}
