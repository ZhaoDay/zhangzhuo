import AppKit
import ApplicationServices

func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
}
func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func findButton(_ element: AXUIElement, _ title: String, depth: Int = 0) -> AXUIElement? {
    guard depth < 14 else { return nil }
    if value(element, kAXRoleAttribute) as? String == kAXButtonRole,
       [value(element, kAXTitleAttribute) as? String, value(element, kAXDescriptionAttribute) as? String].contains(title) { return element }
    for child in (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        if let found = findButton(child, title, depth: depth + 1) { return found }
    }
    return nil
}
func fail(_ message: String) -> NSError { NSError(domain: "Loupe.InstalledHomeProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
func findText(_ element: AXUIElement, _ text: String, depth: Int = 0) -> Bool {
    guard depth < 14 else { return false }
    if value(element, kAXRoleAttribute) as? String == kAXStaticTextRole,
       value(element, kAXValueAttribute) as? String == text { return true }
    return ((value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { findText($0, text, depth: depth + 1) }
}
let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let stateURL = directory.appendingPathComponent("installed-fixture-state.json")
func state() -> [String: Any] {
    guard let data = try? Data(contentsOf: stateURL) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}
var result: [String: Any] = [:]
var checks: [String: Bool] = [:]
let previous = NSWorkspace.shared.frontmostApplication
let fixture = Process()
do {
    defer {
        if fixture.isRunning { fixture.terminate() }
        previous?.activate(options: [])
    }
    guard AXIsProcessTrusted(), let loupe = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kozono.loupe.host").first,
          loupe.executableURL?.path == FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/掌桌.app/Contents/MacOS/Loupe").path else { throw fail("未找到获授权的已安装掌桌") }
    let mainID = CGMainDisplayID()
    let virtuals = NSScreen.screens.filter { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value != mainID }
    guard virtuals.count == 1, let id = (virtuals[0].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
          let main = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == mainID }) else { throw fail("需要唯一 Loupe 虚拟屏") }
    fixture.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    fixture.arguments = [String(id), stateURL.path, "--main-window"]
    try fixture.run()
    for _ in 0..<30 { if NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier { break }; pause(0.1) }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier else { throw fail("专用窗口没有获得焦点") }
    pause(0.2)
    let initial = state()
    let initialFrame = NSRectFromString(initial["frame"] as? String ?? "")
    guard virtuals[0].frame.contains(initialFrame) else { throw fail("专用窗口不在 Loupe 屏") }
    let app = AXUIElementCreateApplication(loupe.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.25)
    func windows() -> [AXUIElement] { (value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
    guard let bar = windows().first(where: { value($0, kAXTitleAttribute) as? String == "掌桌 应用栏" }) else { throw fail("没有找到实际应用栏") }
    if let expand = findButton(bar, "应用") {
        guard AXUIElementPerformAction(expand, kAXPressAction as CFString) == .success else { throw fail("应用按钮没有接受点击") }
        pause(0.2)
    }
    guard let menu = windows().first(where: { value($0, kAXTitleAttribute) as? String == "掌桌 应用菜单" }),
          let send = findButton(menu, "送回主屏") else { throw fail("没有找到实际送回主屏按钮") }
    let pointer = CGEvent(source: nil)?.location
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier else { throw fail("点击前目标不是专用进程") }
    guard AXUIElementPerformAction(send, kAXPressAction as CFString) == .success else { throw fail("送回主屏按钮没有接受点击") }
    for _ in 0..<30 { if main.frame.contains(NSRectFromString(state()["frame"] as? String ?? "")) { break }; pause(0.1) }
    pause(0.4)
    let final = state(), finalFrame = NSRectFromString(final["frame"] as? String ?? "")
    checks["actualInstalledButtonReturnsWindow"] = main.frame.contains(finalFrame) && finalFrame.width > 80
    checks["preservesWindowSize"] = finalFrame.size == initialFrame.size
    checks["mainSiblingUnchanged"] = final["mainSiblingFrame"] as? String == initial["mainSiblingFrame"] as? String && final["mainSiblingVisible"] as? Bool == true
    checks["doesNotCloseMinimizeOrQuit"] = fixture.isRunning && final["closeRequested"] as? Bool == false && final["minimized"] as? Bool == false
    checks["preservesPointer"] = CGEvent(source: nil)?.location == pointer
    checks["collapsesSecondaryMenu"] = findButton(bar, "应用") != nil
    if let console = windows().first(where: { (value($0, kAXTitleAttribute) as? String)?.contains("控制台") == true }) {
        let closedTitle = "固定应用（4/4） ▸", openTitle = "固定应用（4/4） ▾"
        let wasClosed = findButton(console, closedTitle) != nil
        if let expand = findButton(console, closedTitle) { AXUIElementPerformAction(expand, kAXPressAction as CFString); pause(0.2) }
        let names = ["Claude", "Google Chrome", "ChatGPT", "Visual Studio Code"]
        checks["pinNamesAreSeparateFromNumbers"] = names.allSatisfy { findButton(console, $0) != nil }
        checks["pinNumbersAreOutsideButtons"] = (1...4).allSatisfy { findText(console, "\($0).") }
        if wasClosed, let collapse = findButton(console, openTitle) { AXUIElementPerformAction(collapse, kAXPressAction as CFString) }
    } else { checks["installedConsoleAvailable"] = false }
    result["initial"] = initial; result["final"] = final; result["loupePID"] = loupe.processIdentifier; result["displayID"] = id
} catch { checks["completed"] = false; result["error"] = error.localizedDescription }
result["checks"] = checks; result["passed"] = !checks.isEmpty && checks.values.allSatisfy { $0 }
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("installed-home-result.json"))
print("installed home probe: \(result["passed"] as? Bool == true ? "PASS" : "FAIL")")
