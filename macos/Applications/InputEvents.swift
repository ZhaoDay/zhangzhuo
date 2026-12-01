import AppKit

func moveShortcutPointerToWorkspace(_ displayID: CGDirectDisplayID) throws {
    let bounds = CGDisplayBounds(displayID)
    guard displayID != 0, CGDisplayIsActive(displayID) == 1, !bounds.isEmpty,
          let cursor = CGEvent(source: nil)?.location else {
        throw desktopError("工作区不可用，请重试。")
    }
    let point = bounds.contains(cursor) ? cursor : CGPoint(x: bounds.midX, y: bounds.midY)
    guard let moved = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState),
        mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
        throw desktopError("无法将鼠标移入工作区，请重试。")
    }
    guard CGWarpMouseCursorPosition(point) == .success else {
        throw desktopError("无法将鼠标移入工作区，请重试。")
    }
    // Deliver the move before the hotkey so pointer-based tools choose this display.
    moved.post(tap: .cghidEventTap)
}

func postShortcut(_ stroke: WorkspaceKeyStroke, targetPID: pid_t? = nil) {
    let source = CGEventSource(stateID: .privateState)
    let modifiers: [(CGEventFlags, CGKeyCode)] = [(.maskControl, 59), (.maskAlternate, 58),
        (.maskShift, 56), (.maskCommand, 55), (.maskSecondaryFn, 63)]
    let held = modifiers.filter { stroke.flags.contains($0.0) }
    var flags = CGEventFlags()
    func deliver(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        if modifier { event.type = .flagsChanged }
        event.flags = flags
        if let targetPID { event.postToPid(targetPID) } else { event.post(tap: .cghidEventTap) }
    }
    for (flag, code) in held { flags.insert(flag); deliver(code, down: true, flags: flags, modifier: true) }
    deliver(stroke.keyCode, down: true, flags: stroke.flags)
    deliver(stroke.keyCode, down: false, flags: stroke.flags)
    // Explicit releases also finish system gestures such as the app switcher.
    for (flag, code) in held.reversed() { flags.remove(flag); deliver(code, down: false, flags: flags, modifier: true) }
}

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
