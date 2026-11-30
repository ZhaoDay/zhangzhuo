import AppKit
import ApplicationServices
let args = CommandLine.arguments
let output = URL(fileURLWithPath: args[1])
let action = args.count > 2 ? args[2] : "snapshot"
let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kozono.loupe.host").first!
let root = AXUIElementCreateApplication(app.processIdentifier)
func value(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(el, key as CFString, &result)
    return result
}
func list(_ el: AXUIElement, _ key: String) -> [AXUIElement] { value(el, key) as? [AXUIElement] ?? [] }
func string(_ el: AXUIElement, _ key: String) -> String { value(el, key) as? String ?? "" }
func geometry(_ el: AXUIElement, _ key: String) -> String {
    guard let v = value(el, key), CFGetTypeID(v) == AXValueGetTypeID() else { return "" }
    let ax = v as! AXValue
    if AXValueGetType(ax) == .cgPoint { var p = CGPoint.zero; AXValueGetValue(ax, .cgPoint, &p); return "\(p.x),\(p.y)" }
    if AXValueGetType(ax) == .cgSize { var p = CGSize.zero; AXValueGetValue(ax, .cgSize, &p); return "\(p.width),\(p.height)" }
    return ""
}
func flat(_ el: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    guard depth < 24 else { return [] }
    return [el] + list(el, kAXChildrenAttribute).flatMap { flat($0, depth + 1) }
}
let windows = list(root,kAXWindowsAttribute)
let console = windows.first { string($0,kAXTitleAttribute) == "掌桌 · 控制台" }
if action == "close", let win = console, let close = value(win,kAXCloseButtonAttribute) {
    AXUIElementPerformAction(close as! AXUIElement,kAXPressAction as CFString)
}
if action == "toggle-tools", let win = console,
   let button = flat(win).first(where: { string($0,kAXTitleAttribute).hasPrefix("本机工具") }) {
    AXUIElementPerformAction(button,kAXPressAction as CFString)
}
if action == "select-recommended", let win = console,
   let popup = flat(win).first(where: { string($0,kAXRoleAttribute) == kAXPopUpButtonRole }) {
    AXUIElementPerformAction(popup,kAXPressAction as CFString)
    Thread.sleep(forTimeInterval: 0.2)
    if let item = flat(popup).first(where: { string($0,kAXTitleAttribute) == "9:17（推荐）" }) {
        AXUIElementPerformAction(item,kAXPressAction as CFString)
    }
}
if action == "return-home", let win = console,
   let button = flat(win).first(where: { string($0,kAXTitleAttribute) == "回到主屏" }) {
    AXUIElementPerformAction(button,kAXPressAction as CFString)
    Thread.sleep(forTimeInterval: 1.8)
}
if action == "toggle-pins", let win = console,
   let button = flat(win).first(where: { string($0,kAXTitleAttribute).hasPrefix("固定应用（") }) {
    AXUIElementPerformAction(button,kAXPressAction as CFString)
    Thread.sleep(forTimeInterval: 0.2)
}
let cursor = CGEvent(source: nil)?.location ?? .zero
let dockLists: [[String: Any]] = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first.map { app in
    let dock = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(dock, 0.25)
    return flat(dock).filter { string($0,kAXRoleAttribute) == kAXListRole }.map {
        ["position":geometry($0,kAXPositionAttribute),"size":geometry($0,kAXSizeAttribute)]
    }
} ?? []
let screens = NSScreen.screens.map { screen -> [String:Any] in
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    return ["id":id,"width":CGDisplayPixelsWide(id),"height":CGDisplayPixelsHigh(id),"frame":NSStringFromRect(screen.frame)]
}
let elements = console.map { flat($0).map { element -> [String:Any] in
    ["role": string(element,kAXRoleAttribute),"title":string(element,kAXTitleAttribute),
     "value":string(element,kAXValueAttribute),"description":string(element,kAXDescriptionAttribute),
     "position":geometry(element,kAXPositionAttribute),"size":geometry(element,kAXSizeAttribute)]
} } ?? []
let cgWindows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly],kCGNullWindowID) as? [[String:Any]] ?? []).filter {
    ($0[kCGWindowOwnerPID as String] as? Int) == Int(app.processIdentifier)
}.map { item -> [String:Any] in
    ["id":item[kCGWindowNumber as String] ?? 0,"name":item[kCGWindowName as String] ?? "", "bounds":item[kCGWindowBounds as String] ?? [:],"layer":item[kCGWindowLayer as String] ?? 0]
}
let result: [String:Any] = ["pid":app.processIdentifier,"displays":screens,"elements":elements,"windows":cgWindows,"action":action,"cursor":["x":cursor.x,"y":cursor.y],"dockLists":dockLists]
try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output)
print("saved \(output.path); displays=\(screens.count), AX elements=\(elements.count)")
