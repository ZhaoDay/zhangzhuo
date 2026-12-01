import AppKit
import ScreenCaptureKit

@MainActor
final class WorkspaceShortcutProbe: NSObject, NSApplicationDelegate {
    private var checks: [String: Bool] = [:]
    private var globalEvents: [[String: Any]] = []
    private var modifierEvents: [UInt64] = []
    private var pointerEvents: [CGPoint] = []
    private var eventSequence: [String] = []
    private var listener: CFMachPort?
    private var listenerSource: CFRunLoopSource?
    private var hostWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in await run() }
    }
    private func selectOperations(_ launcher: WorkspaceLauncher) async {
        guard let info = (launcher.snapshot()["buttons"] as? [[String: Any]])?.first(where: {
            $0["title"] as? String == "窗口与快捷"
        }) else { return }
        launcher.sendProbeClick(info); await pause()
    }

    private func pause(_ ms: UInt64 = 180) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    private func focusEditor(_ editor: WorkspaceShortcutEditor) async throws {
        NSApp.activate(ignoringOtherApps: true)
        editor.window.makeKeyAndOrderFront(nil)
        for _ in 0..<30 {
            if NSApp.isActive && editor.window.isKeyWindow { return }
            await pause(50)
        }
        throw desktopError("专用编辑器未取得活动焦点，停止录制测试")
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func button(_ id: String, in view: NSView) -> NSButton? {
        descendants(view).first { $0.identifier?.rawValue == id } as? NSButton
    }
    private func startListener() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.mouseMoved.rawValue)
        listener = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(mask), callback: { _, type, event, context in
                if let context, type == .keyDown || type == .keyUp || type == .flagsChanged || type == .mouseMoved {
                    let probe = Unmanaged<WorkspaceShortcutProbe>.fromOpaque(context).takeUnretainedValue()
                    if event.getIntegerValueField(.eventSourceUnixProcessID) == getpid() {
                        probe.eventSequence.append(type == .mouseMoved ? "move" : type == .flagsChanged ? "modifier" : type == .keyDown ? "down" : "up")
                        if type == .mouseMoved {
                            probe.pointerEvents.append(event.location)
                            return Unmanaged.passUnretained(event)
                        }
                        if type == .flagsChanged {
                            probe.modifierEvents.append(event.flags.intersection(WorkspaceKeyStroke.modifierMask).rawValue)
                            return Unmanaged.passUnretained(event)
                        }
                        probe.globalEvents.append(["type": type == .keyDown ? "down" : "up",
                            "keyCode": event.getIntegerValueField(.keyboardEventKeycode),
                            "x": event.location.x, "y": event.location.y,
                            "modifiers": event.flags.intersection(WorkspaceKeyStroke.modifierMask).rawValue])
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let listener {
            listenerSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, listener, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), listenerSource, .commonModes)
            CGEvent.tapEnable(tap: listener, enable: true)
        }
    }
    private func keyCount(_ code: Int) -> Int { globalEvents.filter { $0["keyCode"] as? Int64 == Int64(code) }.count }
    private func capture(_ windowID: Int, to path: URL) async {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { Int($0.windowID) == windowID && $0.owningApplication?.processID == getpid() }) else { return }
        let config = SCStreamConfiguration()
        let filter = SCContentFilter(desktopIndependentWindow: window)
        config.width = Int(window.frame.width * CGFloat(filter.pointPixelScale)); config.height = Int(window.frame.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: path)
    }

    private func run() async {
        guard let idText = desktopArgument("--shortcut-probe"), let id = UInt32(idText),
              id != CGMainDisplayID(), CGDisplayIsActive(id) != 0,
              let outputPath = desktopArgument("--probe-output"),
              let fixturePath = desktopArgument("--window-fixture") else { NSApp.terminate(nil); return }
        let directory = URL(fileURLWithPath: outputPath)
        let suiteName = "com.kozono.loupe.shortcuts-probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        let preferences = WorkspaceShortcutPreferences(defaults: defaults)
        let launcher = WorkspaceLauncher(defaults: defaults)
        var display = id
        let runner = WorkspaceShortcutRunner(launcher: launcher, preferences: preferences,
            displayID: { display }, isReady: { true })
        var fixture: NSRunningApplication?
        let previousApp = NSWorkspace.shared.frontmostApplication
        let previousPointer = CGEvent(source: nil)?.location
        let initialDisplays = NSScreen.screens.map { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }
        defer {
            runner.cancel(); launcher.stop()
            hostWindow?.orderOut(nil); hostWindow = nil
            fixture?.terminate()
            if let listener { CGEvent.tapEnable(tap: listener, enable: false); CFMachPortInvalidate(listener) }
            if let listenerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), listenerSource, .commonModes) }
            defaults.removePersistentDomain(forName: suiteName)
            previousApp?.activate(options: [])
            if let previousPointer { CGWarpMouseCursorPosition(previousPointer) }
        }
        startListener()
        checks["globalListenerAvailable"] = listener != nil
        let stroke = WorkspaceKeyStroke(keyCode: 38,
            modifiers: CGEventFlags([.maskControl, .maskAlternate]).rawValue, keyLabel: "J")
        checks["defaultConfigurationEmpty"] = preferences.buttons.isEmpty
        do {
            for n in 0..<4 { try preferences.save(WorkspaceShortcutButton(name: "测试\(n+1)", stroke: stroke, scope: .application)) }
            let ids = preferences.buttons.map(\.id)
            let first = preferences.buttons[0]
            var oldItem = try JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as! [String:Any]
            oldItem.removeValue(forKey: "movePointerToWorkspace")
            let oldData = try JSONSerialization.data(withJSONObject: [oldItem])
            defaults.set(oldData, forKey: WorkspaceShortcutPreferences.storageKey)
            checks["legacyButtonsKeepIdentityAndDefaultPointerOff"] = preferences.buttons.first == first && preferences.buttons.first?.movePointerToWorkspace == false
            for n in 1..<4 { try preferences.save(WorkspaceShortcutButton(id: ids[n], name: "测试\(n+1)", stroke: stroke, scope: .application)) }
            checks["fourButtonsPersistAcrossInstances"] = WorkspaceShortcutPreferences(defaults: defaults).buttons.map(\.id) == ids && ids.count == 4
            do { try preferences.save(WorkspaceShortcutButton(name: "第五个", stroke: stroke, scope: .global)); checks["fifthButtonRejected"] = false }
            catch { checks["fifthButtonRejected"] = preferences.buttons.count == 4 }
            try preferences.move(from: 0, to: 3)
            checks["reorderPersistsIdentity"] = preferences.buttons.map(\.id) == Array(ids.dropFirst()) + [ids[0]]
            try preferences.setEnabled(false, id: ids[1])
            checks["disabledItemRetainsOrderAndConfiguration"] = preferences.buttons.first?.id == ids[1] && preferences.enabledButtons.count == 3
            try preferences.remove(ids[1])
            checks["deleteCompactsWithoutAffectingOthers"] = preferences.buttons.map(\.id) == [ids[2],ids[3],ids[0]]
            var invalid = preferences.buttons[0]; invalid.name = "   "
            do { try preferences.save(invalid); checks["blankNameRejected"] = false } catch { checks["blankNameRejected"] = true }
            invalid.name = "过长的名称" + String(repeating: "字", count: 17)
            do { try preferences.save(invalid); checks["longNameRejected"] = false } catch { checks["longNameRejected"] = true }
            invalid.name = "坏按键"
            invalid.stroke = WorkspaceKeyStroke(keyCode: 200, modifiers: 0, keyLabel: "坏")
            do { try preferences.save(invalid); checks["invalidKeyRejected"] = false } catch { checks["invalidKeyRejected"] = true }
            defaults.set(Data("invalid JSON".utf8), forKey: WorkspaceShortcutPreferences.storageKey)
            checks["corruptPreferencesReadAsEmpty"] = preferences.buttons.isEmpty
            defaults.removeObject(forKey: WorkspaceShortcutPreferences.storageKey)

            let settings = WorkspaceShortcutSettings(defaults: defaults)
            settings.onChange = { launcher.refreshApplications() }
            let host = NSWindow(contentRect: NSRect(x: 120, y: 160, width: 300, height: 460),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false; host.title = "快捷按钮专用检查"
            host.appearance = NSAppearance(named: .darkAqua)
            let root = NSView(); host.contentView = root
            settings.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(settings)
            NSLayoutConstraint.activate([settings.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
                settings.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
                settings.topAnchor.constraint(equalTo: root.topAnchor, constant: 24)])
            hostWindow = host; host.makeKeyAndOrderFront(nil)
            settings.expandForTesting()
            launcher.onShortcutButton = { runner.perform($0) }
            launcher.show(on: id); launcher.expand(); await selectOperations(launcher)
            await pause()
            checks["emptyConfigurationAddsNoMenuButtons"] = (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).allSatisfy { ($0["shortcutID"] as? String ?? "").isEmpty }
            button("zhangzhuo-shortcut-add", in: settings)?.performClick(nil)
            await pause()
            guard let editor = settings.testEditor else { throw desktopError("快捷按钮编辑器没有打开") }
            try await focusEditor(editor)
            editor.name.stringValue = "自定义键"
            editor.scope.selectItem(at: 1)
            editor.scopeChanged(nil)
            checks["globalEditorOffersPointerOptionOffByDefault"] = editor.movePointer.isEnabled && editor.movePointer.state == .off
            editor.recorder.beginRecording()
            await pause(80)
            checks["recorderStartsOnlyWithEditorFocus"] = editor.recorder.isRecording && editor.window.isKeyWindow && editor.window.firstResponder === editor.recorder
            let beforeRecording = keyCount(38)
            if editor.recorder.isRecording { postKey(38, flags: stroke.flags) }
            await pause(200)
            checks["recordedPhysicalKeyAndModifiers"] = editor.recorder.stroke?.keyCode == stroke.keyCode && editor.recorder.stroke?.modifiers == stroke.modifiers
            checks["recordingDoesNotReachGlobalHotkeys"] = keyCount(38) == beforeRecording
            checks["recordingReleasesTapAfterKeyUp"] = !editor.recorder.isRecording
            editor.save(nil); await pause(220)
            guard var custom = preferences.buttons.first else { throw desktopError("编辑器没有保存配置") }
            checks["editorSavesNameKeyAndScope"] = custom.name == "自定义键" && custom.scope == .global && custom.stroke.keyCode == 38
            let customID = custom.id
            checks["saveRefreshesVisibleMenuImmediately"] = (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).contains { $0["shortcutID"] as? String == customID.uuidString && $0["title"] as? String == custom.name }
            button("zhangzhuo-shortcut-enabled-\(customID)", in: settings)?.performClick(nil)
            await pause()
            checks["disableHidesMenuWithoutDeletingConfiguration"] = preferences.buttons.count == 1 && preferences.enabledButtons.isEmpty && (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).allSatisfy { ($0["shortcutID"] as? String ?? "").isEmpty }
            button("zhangzhuo-shortcut-enabled-\(customID)", in: settings)?.performClick(nil)
            await pause()
            checks["reenableRestoresMenuButton"] = preferences.enabledButtons.count == 1 && (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).contains { $0["shortcutID"] as? String == customID.uuidString }
            button("zhangzhuo-shortcut-edit-\(customID)", in: settings)?.performClick(nil)
            await pause()
            guard let editing = settings.testEditor else { throw desktopError("修改编辑器没有打开") }
            try await focusEditor(editing)
            editing.recorder.beginRecording(); await pause(80)
            if editing.recorder.isRecording { postKey(53) }
            await pause()
            checks["escapeCancelsRecordingWithoutChangingKey"] = !editing.recorder.isRecording && editing.recorder.stroke == custom.stroke
            try await focusEditor(editing)
            editing.recorder.beginRecording(); await pause(80)
            checks["deleteRecordingStartsWithEditorFocus"] = editing.recorder.isRecording
            if editing.recorder.isRecording { postKey(51) }
            await pause()
            checks["deleteClearsRecording"] = !editing.recorder.isRecording && editing.recorder.stroke == nil
            editing.save(nil)
            checks["missingShortcutKeepsEditorOpen"] = editing.window.sheetParent === host && preferences.buttons.first == custom
            editing.recorder.stroke = custom.stroke
            try await focusEditor(editing)
            editing.recorder.beginRecording(); await pause(80)
            editing.window.makeFirstResponder(editing.name)
            checks["focusChangeStopsRecording"] = !editing.recorder.isRecording
            editing.name.stringValue = "取消的修改"; editing.cancel(nil); await pause()
            checks["cancelLeavesSavedConfigurationUntouched"] = preferences.buttons.first == custom

            for n in 0..<3 { try preferences.save(WorkspaceShortcutButton(name: "备用\(n+1)", stroke: stroke, scope: .global)) }
            settings.reload(); launcher.refreshApplications(); launcher.expand(); await selectOperations(launcher); await pause()
            host.contentView?.layoutSubtreeIfNeeded()
            let customButtons = (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).filter { !($0["shortcutID"] as? String ?? "").isEmpty }
            let rows = Dictionary(grouping: customButtons, by: { $0["y"] as? Double ?? 0 })
            checks["fourEnabledButtonsUseTwoRowsTwoColumns"] = rows.count == 2 && rows.values.allSatisfy { $0.count == 2 }
            checks["customButtonsHaveTouchHeightAndFitText"] = customButtons.count == 4 && customButtons.allSatisfy { $0["height"] as? Double == 56 && $0["contentFits"] as? Bool == true }
            checks["addingStopsAtFourInConsole"] = button("zhangzhuo-shortcut-add", in: settings)?.isEnabled == false
            let handles = descendants(settings).compactMap { $0 as? PinnedApplicationDragHandle }
            checks["configuredButtonsExposeDragHandles"] = handles.count == 4 && handles.allSatisfy(\.canDrag)
            checks["consoleRowsStayWithinSidebar"] = descendants(settings).filter { $0.identifier?.rawValue.hasPrefix("zhangzhuo-shortcut-edit-") == true }.allSatisfy { settings.bounds.contains($0.convert($0.bounds, to: settings)) && $0.bounds.height >= 44 }
            await capture(host.windowNumber, to: directory.appendingPathComponent("console-settings.png"))
            if let panelID = launcher.snapshot()["windowID"] as? Int { await capture(panelID, to: directory.appendingPathComponent("workspace-menu.png")) }
            let beforeGlobal = keyCount(38)
            let beforeDefaultPointerEvents = pointerEvents.count
            if let info = customButtons.first(where: { $0["shortcutID"] as? String == customID.uuidString }) { launcher.sendProbeClick(info) }
            await pause(320)
            checks["globalShortcutEmitsDownAndUp"] = keyCount(38) == beforeGlobal + 2
            checks["globalShortcutKeepsRecordedModifiers"] = globalEvents.suffix(2).allSatisfy { $0["modifiers"] as? UInt64 == stroke.modifiers }
            checks["globalShortcutReleasesModifierKeys"] = modifierEvents.suffix(4) == [CGEventFlags.maskControl.rawValue, stroke.modifiers, CGEventFlags.maskControl.rawValue, 0]
            checks["shortcutCollapsesExpandedMenu"] = launcher.snapshot()["expanded"] as? Bool == false && launcher.snapshot()["visible"] as? Bool == true
            checks["defaultGlobalShortcutDoesNotMovePointer"] = pointerEvents.count == beforeDefaultPointerEvents

            button("zhangzhuo-shortcut-edit-\(customID)", in: settings)?.performClick(nil)
            await pause()
            guard let pointerEditor = settings.testEditor else { throw desktopError("鼠标选项编辑器没有打开") }
            pointerEditor.scope.selectItem(at: 0); pointerEditor.scopeChanged(nil)
            checks["applicationEditorDisablesGlobalPointerOption"] = !pointerEditor.movePointer.isEnabled
            pointerEditor.scope.selectItem(at: 1); pointerEditor.scopeChanged(nil)
            pointerEditor.movePointer.state = .on
            await capture(pointerEditor.window.windowNumber, to: directory.appendingPathComponent("editor-pointer.png"))
            pointerEditor.save(nil); await pause()
            custom = preferences.buttons.first!
            checks["pointerOptionPersistsWithExistingButtonIdentity"] = custom.id == customID && custom.movePointerToWorkspace && WorkspaceShortcutPreferences(defaults: defaults).buttons.first?.movePointerToWorkspace == true
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            CGWarpMouseCursorPosition(CGPoint(x: mainBounds.midX, y: mainBounds.midY))
            let sequenceStart = eventSequence.count, pointerStart = pointerEvents.count, keysStart = keyCount(38), keyEventStart = globalEvents.count
            runner.perform(customID); await pause(320)
            let bounds = CGDisplayBounds(id)
            let newPointerEvents = Array(pointerEvents.dropFirst(pointerStart))
            checks["enabledOptionMovesPointerIntoWorkspace"] = newPointerEvents.count == 1 && bounds.contains(newPointerEvents[0]) && CGEvent(source: nil).map { bounds.contains($0.location) } == true
            checks["pointerMovePrecedesGlobalKeySequence"] = eventSequence.dropFirst(sequenceStart).first == "move" && keyCount(38) == keysStart + 2
            let emittedPointerKeys = Array(globalEvents.dropFirst(keyEventStart))
            checks["globalKeyEventsUseWorkspacePointerPosition"] = emittedPointerKeys.count == 2 && emittedPointerKeys.allSatisfy { event in
                guard let x = event["x"] as? CGFloat, let y = event["y"] as? CGFloat else { return false }
                return bounds.contains(CGPoint(x: x, y: y))
            }
            let inside = CGPoint(x: bounds.minX + 40, y: bounds.minY + 120)
            CGWarpMouseCursorPosition(inside)
            try moveShortcutPointerToWorkspace(id); await pause(100)
            checks["pointerAlreadyInWorkspaceKeepsLocation"] = pointerEvents.last.map { abs($0.x-inside.x) <= 1 && abs($0.y-inside.y) <= 1 } == true
            let cancelPointerEvents = pointerEvents.count, cancelKeys = keyCount(38)
            runner.perform(customID); runner.cancel(); await pause(250)
            checks["cancelledGlobalShortcutDoesNotMovePointerOrSendKey"] = pointerEvents.count == cancelPointerEvents && keyCount(38) == cancelKeys
            do { try moveShortcutPointerToWorkspace(0); checks["invalidDisplayRejectsPointerMove"] = false }
            catch { checks["invalidDisplayRejectsPointerMove"] = pointerEvents.count == cancelPointerEvents }
            if let previousPointer { CGWarpMouseCursorPosition(previousPointer) }

            let configuration = NSWorkspace.OpenConfiguration()
            let fixtureState = directory.appendingPathComponent("fixture-state.json")
            configuration.arguments = [String(id), fixtureState.path, "--shortcut-keys", "--main-window"]
            configuration.createsNewApplicationInstance = true
            let fixtureURL = URL(fileURLWithPath: fixturePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            fixture = try await NSWorkspace.shared.openApplication(at: fixtureURL, configuration: configuration)
            await pause(450)
            guard let fixture, WorkspaceWindowTarget.visibleTargets(on: id).first?.application.processIdentifier == fixture.processIdentifier else {
                throw desktopError("专用工作区窗口没有置顶，停止按键检查")
            }
            func fixtureKeys() -> [[String:Any]] {
                guard let data = try? Data(contentsOf: fixtureState),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return [] }
                return json["keyEvents"] as? [[String:Any]] ?? []
            }
            custom.scope = .application
            try preferences.save(custom); settings.reload(); launcher.refreshApplications(); launcher.expand(); await selectOperations(launcher); await pause()
            // A main-screen console owns focus; application scope still selects the visible workspace app.
            host.makeKeyAndOrderFront(nil); await pause(100)
            let beforeTargeted = fixtureKeys().count
            let beforeTargetedGlobal = keyCount(38)
            let beforeApplicationPointerEvents = pointerEvents.count
            if let info = (launcher.snapshot()["buttons"] as? [[String:Any]])?.first(where: { $0["shortcutID"] as? String == customID.uuidString }) { launcher.sendProbeClick(info) }
            for _ in 0..<30 {
                if fixtureKeys().count >= beforeTargeted + 2 { break }
                await pause(80)
            }
            let delivered = Array(fixtureKeys().dropFirst(beforeTargeted))
            checks["applicationScopeDeliversToWorkspaceFixture"] = delivered.count == 2 && delivered.allSatisfy { ($0["keyCode"] as? Int) == 38 }
            checks["applicationScopePreservesModifierCombination"] = delivered.count == 2 && delivered.allSatisfy { $0["modifiers"] as? UInt64 == UInt64(NSEvent.ModifierFlags([.control,.option]).rawValue) }
            checks["applicationScopeDoesNotEmitGlobalHotkey"] = keyCount(38) == beforeTargetedGlobal
            checks["applicationScopeIgnoresStoredGlobalPointerOption"] = pointerEvents.count == beforeApplicationPointerEvents
            if let data = try? Data(contentsOf: fixtureState),
               let state = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
               let workspaceWindowID = state["windowID"] as? Int {
                checks["applicationScopeFocusesWorkspaceDocument"] = delivered.count == 2 && delivered.allSatisfy { $0["keyWindow"] as? Int == workspaceWindowID }
            }
            let beforeCancelled = fixtureKeys().count
            runner.perform(customID); runner.cancel(); await pause(250)
            checks["sessionCancellationPreventsDelayedDelivery"] = fixtureKeys().count == beforeCancelled
            runner.perform(customID); try preferences.setEnabled(false, id: customID); await pause(250)
            checks["disabledDuringDelayPreventsDelivery"] = fixtureKeys().count == beforeCancelled
            try preferences.setEnabled(true, id: customID)
            runner.perform(customID); display = 0; await pause(250)
            checks["displayChangePreventsDelayedDelivery"] = fixtureKeys().count == beforeCancelled
            display = id
            button("zhangzhuo-shortcut-edit-\(customID)", in: settings)?.performClick(nil)
            await pause()
            if let editor = settings.testEditor {
                editor.name.stringValue = "改名后的键"
                editor.save(nil); await pause()
                checks["editingPreservesIdentityAndUpdatesMenuName"] = preferences.buttons.first?.id == customID && preferences.buttons.first?.name == "改名后的键"
            } else { checks["editingPreservesIdentityAndUpdatesMenuName"] = false }
            try preferences.move(from: 0, to: 3); settings.reload(); launcher.refreshApplications(); launcher.expand(); await selectOperations(launcher); await pause()
            let finalButtons = (launcher.snapshot()["buttons"] as? [[String:Any]] ?? []).filter { !($0["shortcutID"] as? String ?? "").isEmpty }
            checks["reorderedConfigurationMatchesMenu"] = finalButtons.compactMap { $0["shortcutID"] as? String } == preferences.enabledButtons.map { $0.id.uuidString }
            let apps = WorkspaceAppPreferences(defaults: defaults)
            for (index, path) in ["/System/Library/CoreServices/Finder.app", "/System/Applications/TextEdit.app", "/System/Applications/System Settings.app", "/System/Applications/App Store.app", "/System/Applications/Calculator.app", "/System/Applications/Preview.app"].enumerated() {
                try apps.set(URL(fileURLWithPath: path), at: index)
            }
            // Paging reduces the normal menu height; force an actual short viewport.
            launcher.testMenuHeightLimit = 400
            launcher.show(on: CGMainDisplayID()); launcher.expand(); await selectOperations(launcher); await pause()
            let menu = NSRectFromString(launcher.snapshot()["overlayFrame"] as? String ?? "")
            let mainScreen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID() }
            checks["largeMenuStaysInsideShortDisplay"] = mainScreen?.frame.contains(menu) == true
            checks["shortMenuHeightIsClamped"] = menu.height == 400
            let menuWindow = NSApp.windows.first { $0.windowNumber == launcher.snapshot()["windowID"] as? Int }
            checks["overflowingMenuProvidesScrollView"] = menuWindow?.contentView.map { descendants($0).contains { $0 is NSScrollView } } == true
            checks["probeCreatesNoVirtualDisplays"] = initialDisplays == NSScreen.screens.map { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }
        } catch { checks["probeCompleted"] = false; print("shortcut probe: \(error)") }
        if let sheet = hostWindow?.attachedSheet { hostWindow?.endSheet(sheet, returnCode: .cancel); sheet.orderOut(nil) }
        let result: [String:Any] = ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks,
            "globalEvents": globalEvents, "menu": launcher.snapshot()]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("probe-result.json"))
        }
        runner.cancel(); launcher.stop()
        hostWindow?.orderOut(nil)
        fixture?.terminate()
        defaults.removePersistentDomain(forName: suiteName)
        previousApp?.activate(options: [])
        NSApp.terminate(nil)
    }
}
