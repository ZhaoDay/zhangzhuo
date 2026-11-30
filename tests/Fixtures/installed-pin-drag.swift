import AppKit
import ApplicationServices
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let application = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kozono.loupe.host").first!
let originalPointer = CGEvent(source: nil)?.location
func paths() -> [String] {
    CFPreferencesAppSynchronize("com.kozono.loupe.host" as CFString)
    return CFPreferencesCopyAppValue("launcherPinnedApplications" as CFString, "com.kozono.loupe.host" as CFString) as? [String] ?? []
}
func post(_ type: CGEventType, _ point: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap) }
func drag(_ start: CGPoint, _ end: CGPoint) {
    post(.mouseMoved,start); Thread.sleep(forTimeInterval:0.08); post(.leftMouseDown,start);Thread.sleep(forTimeInterval:0.08)
    for step in 1...15 { let t=CGFloat(step)/15;post(.leftMouseDragged,CGPoint(x:start.x+(end.x-start.x)*t,y:start.y+(end.y-start.y)*t));Thread.sleep(forTimeInterval:0.035) }
    post(.leftMouseUp,end);Thread.sleep(forTimeInterval:0.25)
}
let before = paths()
application.activate(options: [])
Thread.sleep(forTimeInterval:0.2)
// Handle centers and row bounds from the installed console's AX snapshot.
let first = CGPoint(x:1039,y:518), last = CGPoint(x:1039,y:644)
var after = before, restored = before
var checks: [String:Bool] = ["fourUserPinsAvailable":before.count==4]
if before.count == 4 {
    drag(first,CGPoint(x:1120,y:657));after=paths()
    let expected = [before[1],before[2],before[3],before[0]]
    checks["installedDragPersistsOrder"] = after == expected
    if after == expected { drag(last,CGPoint(x:1120,y:504));restored=paths();checks["installedDragRestoresOriginalOrder"] = restored == before }
}
if let originalPointer { CGWarpMouseCursorPosition(originalPointer) }
let result:[String:Any] = ["passed":checks.values.allSatisfy{$0},"checks":checks,"before":before,"after":after,"restored":restored]
try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output)
