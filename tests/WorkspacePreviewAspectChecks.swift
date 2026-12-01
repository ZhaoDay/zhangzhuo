import AppKit
import ApplicationServices
import CoreVideo

@MainActor
extension WorkspaceController {
    func runPreviewAspectTest(output: URL) async {
        let defaults = UserDefaults.standard
        let keys = ["workspacePreset", "workspaceEnabled", "localPreviewEnabled", "localPreviewFPS"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let original = NSWorkspace.shared.frontmostApplication
        var fixtures: [NSRunningApplication] = []
        var checks: [String: Bool] = [:], geometry: [[String: Any]] = []
        var errorMessage = ""
        let directory = output.deletingLastPathComponent().appendingPathComponent("aspect-ui")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<180 { if condition() { return true }; await pause(50) }; return condition()
        }
        func ready(_ size: CGSize) -> Bool {
            guard workspace.isOnline, !isPreparingWorkspace, workspace.bounds.size == size,
                  let frame = canvas.videoFrame else { return false }
            return CVPixelBufferGetWidth(frame.pixels) == Int(size.width)
                && CVPixelBufferGetHeight(frame.pixels) == Int(size.height)
        }
        func find(_ element: AXUIElement, title: String, depth: Int = 0) -> AXUIElement? {
            guard depth < 15 else { return nil }
            if [axValue(element, kAXTitleAttribute) as? String, axValue(element, kAXDescriptionAttribute) as? String].contains(title) { return element }
            for child in axValue(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = find(child, title: title, depth: depth + 1) { return found }
            }
            return nil
        }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            for app in fixtures where !app.isTerminated { app.terminate() }
            original?.activate(options: [])
        }
        do {
            previewEnabled = true; previewFPS = 30; previewFailed = false
            selectConsolePage(.preview); showPreviewWindow()
            guard let detached = previewWindow else { throw desktopError("独立预览未创建") }
            for (index, preset) in presets.enumerated() {
                let name = preset.0, size = CGSize(width: preset.1, height: preset.2)
                ratio.selectItem(at: index); changeRatio()
                checks[name + "-liveFrameReady"] = await wait { ready(size) }
                guard checks[name + "-liveFrameReady"] == true else { throw desktopError("比例 \(name) 的实时预览未准备完成") }
                detached.contentView?.layoutSubtreeIfNeeded(); resetZoom(); canvas.displayIfNeeded()
                let image = canvas.displayedImageRect, area = canvas.bounds
                checks[name + "-imageKeepsAspect"] = abs(image.width / image.height - size.width / size.height) < 0.001
                checks[name + "-imageIsComplete"] = area.insetBy(dx: -1, dy: -1).contains(image)
                checks[name + "-canvasIsFilled"] = image.width * image.height / (area.width * area.height) > 0.98
                checks[name + "-windowFitsScreen"] = detached.screen?.visibleFrame.insetBy(dx: -1, dy: -1).contains(detached.frame) == true
                checks[name + "-sameWindowAndCanvas"] = previewWindow === detached && canvas.window === detached && canvas.client === client
                geometry.append(["preset": name, "window": NSStringFromRect(detached.frame),
                    "canvas": NSStringFromRect(area), "image": NSStringFromRect(image)])
                if [1, 3, 6].contains(index) {
                    guard let path = desktopArgument("--preview-fixture-app") else { throw desktopError("专用测试窗口缺失") }
                    let stateURL = directory.appendingPathComponent("fixture-\(index).json")
                    let config = NSWorkspace.OpenConfiguration(); config.createsNewApplicationInstance = true
                    config.arguments = [String(workspace.displayID), stateURL.path, "--preview-input"]
                    let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
                    fixtures.append(app)
                    guard await wait({ axWorkspaceWindow(pid: app.processIdentifier, on: virtualBounds) != nil }),
                          let window = axWindow(pid: app.processIdentifier), let button = find(window, title: "Preview click"),
                          let target = axFrame(button) else { throw desktopError("专用测试按钮未准备完成") }
                    await pause(200); detached.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
                    canvas.displayIfNeeded()
                    let rect = canvas.displayedImageRect
                    let point = NSPoint(x: rect.minX + (target.midX - virtualBounds.minX) / virtualBounds.width * rect.width,
                        y: rect.minY + (target.midY - virtualBounds.minY) / virtualBounds.height * rect.height)
                    let location = canvas.convert(point, to: nil)
                    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                        windowNumber: detached.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: 0.05,
                        windowNumber: detached.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
                    canvas.mouseDown(with: down); canvas.mouseUp(with: up)
                    checks[name + "-actualCanvasClick"] = await wait {
                        guard let data = try? Data(contentsOf: stateURL),
                              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                        return state["previewClicks"] as? Int == 1
                    }
                    checks[name + "-captured"] = await captureConsoleWindow(detached, to: directory.appendingPathComponent("preset-\(index).png"))
                    app.terminate(); _ = await wait { app.isTerminated }
                }
            }
            detached.setContentSize(NSSize(width: 900, height: 650)); detached.contentView?.layoutSubtreeIfNeeded()
            let manual = detached.frame
            let capture = streamer
            showPreviewWindow()
            checks["sameAspectKeepsManualSize"] = detached.frame == manual && streamer === capture
            detached.close(); showPreviewWindow()
            checks["reopenSameAspectKeepsManualSize"] = detached.frame == manual && previewWindow === detached && streamer === capture
            ratio.selectItem(at: 1); changeRatio()
            checks["landscapeToPortraitReady"] = await wait { ready(CGSize(width: 720, height: 1360)) }
            checks["landscapeToPortraitResizesWindow"] = detached.contentView!.bounds.height > detached.contentView!.bounds.width
            ratio.selectItem(at: 6); changeRatio()
            checks["portraitToLandscapeReady"] = await wait { ready(CGSize(width: 1360, height: 720)) }
            checks["portraitToLandscapeResizesWindow"] = detached.contentView!.bounds.width > detached.contentView!.bounds.height
            zoomIn(); checks["zoomStillWorks"] = canvas.zoomScale == 1.25
            resetZoom(); checks["zoomResetsToCompleteImage"] = canvas.zoomScale == 1 && canvas.bounds.insetBy(dx: -1, dy: -1).contains(canvas.displayedImageRect)
            previewEnabled = false; reconcilePreview()
            checks["powerOffStopsCaptureResources"] = await wait { streamer == nil && client == nil && server == nil && timer == nil && previewTask == nil }
        } catch { checks["aspectTestCompleted"] = false; errorMessage = error.localizedDescription }
        let result: [String: Any] = ["checks": checks, "passed": !checks.isEmpty && checks.values.allSatisfy { $0 },
            "geometry": geometry, "error": errorMessage]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        for app in fixtures where !app.isTerminated { app.terminate() }
        NSApp.terminate(nil)
    }
}
