import AppKit

func postKey(_ key: CGKeyCode, flags: CGEventFlags = [], targetPID: pid_t? = nil) {
    let source = CGEventSource(stateID: .hidSystemState)
    if let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true) {
        down.flags = flags
        if let targetPID { down.postToPid(targetPID) } else { down.post(tap: .cghidEventTap) }
    }
    if let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) {
        up.flags = flags
        if let targetPID { up.postToPid(targetPID) } else { up.post(tap: .cghidEventTap) }
    }
}

func postText(_ text: String, targetPID: pid_t? = nil) {
    let source = CGEventSource(stateID: .hidSystemState)
    for character in text {
        var units = Array(String(character).utf16)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            if let targetPID { down.postToPid(targetPID) } else { down.post(tap: .cghidEventTap) }
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            if let targetPID { up.postToPid(targetPID) } else { up.post(tap: .cghidEventTap) }
        }
    }
}

func postAction(_ code: UInt8, targetPID: pid_t? = nil) {
    func key(_ key: CGKeyCode, flags: CGEventFlags = []) {
        postKey(key, flags: flags, targetPID: targetPID)
    }
    switch code {
    case 1: key(53)                        // esc
    case 2: key(8, flags: .maskControl)    // ctrl-c
    case 3: key(2, flags: .maskControl)    // ctrl-d
    case 4: key(36)                        // return
    case 5: key(51)                        // delete
    case 6: key(48)                        // tab
    case 7: key(126)                       // up
    case 8: key(125)                       // down
    case 9: key(123)                       // left
    case 10: key(124)                      // right
    case 11: key(8, flags: .maskCommand)   // cmd-c
    case 12: key(9, flags: .maskCommand)   // cmd-v
    case 13: key(13, flags: .maskCommand)  // cmd-w
    case 14: key(49, flags: .maskCommand)  // cmd-space (Spotlight)
    case 15: key(48, flags: .maskCommand)  // cmd-tab (app switcher)
    case 16: key(24, flags: [.maskCommand, .maskShift]) // cmd-plus
    case 17: key(27, flags: .maskCommand)  // cmd-minus
    case 18: key(29, flags: .maskCommand)  // cmd-0 (default zoom)
    default: break
    }
}
