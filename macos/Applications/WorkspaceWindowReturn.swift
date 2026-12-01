import AppKit
import ApplicationServices

struct WorkspaceWindowReturnFailure: Sendable {
    let applicationName: String
    let reason: String
}

struct WorkspaceWindowReturnReport {
    var returnedCount = 0
    var failures: [WorkspaceWindowReturnFailure] = []

    var message: String {
        if returnedCount == 0, failures.isEmpty { return "虚拟屏没有需要送回的应用窗口" }
        let result = "已送回 \(returnedCount) 个窗口"
        var names: [String] = []
        for failure in failures where !names.contains(failure.applicationName) {
            names.append(failure.applicationName)
        }
        return names.isEmpty ? result : result + "\n未完成：" + names.joined(separator: "、")
    }

    var details: String? {
        failures.isEmpty ? nil : failures.map { "\($0.applicationName)：\($0.reason)" }.joined(separator: "\n")
    }
}

struct WorkspaceWindowReturnInventory {
    let targets: [WorkspaceWindowTarget]
    let failures: [WorkspaceWindowReturnFailure]
}

// The worker owns these snapshots until its scan finishes. AX handles are
// immutable references to external windows; their state is revalidated before
// every move on the main actor. No shared Swift mutable state crosses threads.
private struct WorkspaceWindowReturnCandidate: @unchecked Sendable {
    let application: NSRunningApplication
    let window: AXUIElement
    let frame: CGRect
}

private struct WorkspaceWindowReturnScanResult: Sendable {
    let candidates: [WorkspaceWindowReturnCandidate]
    let failures: [WorkspaceWindowReturnFailure]
}

private struct WorkspaceWindowReturnScan: @unchecked Sendable {
    let applications: [NSRunningApplication]
    let displayID: CGDirectDisplayID
    let bounds: CGRect

    func run() throws -> WorkspaceWindowReturnScanResult {
        // AX supplies real covered and minimized windows below. WindowServer
        // only checks for visible windows AX could not expose; its full list
        // also contains hidden internal windows that must not block shutdown.
        let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var workspaceFrames: [pid_t: [CGRect]] = [:]
        for info in visible {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let data = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: data as CFDictionary),
                  isWorkspaceWindowFrame(frame, in: bounds),
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            workspaceFrames[pid, default: []].append(frame)
        }
        var candidates: [WorkspaceWindowReturnCandidate] = []
        var failures: [WorkspaceWindowReturnFailure] = []
        for application in applications.sorted(by: { $0.processIdentifier < $1.processIdentifier }) {
            try Task.checkCancellation()
            guard !application.isTerminated, application.activationPolicy == .regular,
                  application.processIdentifier != getpid(),
                  application.bundleIdentifier != "com.kozono.loupe.host",
                  application.bundleIdentifier != "com.kozono.loupe.demo" else { continue }
            let element = AXUIElementCreateApplication(application.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.15)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
            let windows = value as? [AXUIElement] ?? []
            let before = candidates.count
            for window in windows {
                try Task.checkCancellation()
                AXUIElementSetMessagingTimeout(window, 0.15)
                guard axValue(window, kAXRoleAttribute) as? String == kAXWindowRole,
                      let frame = axFrame(window), isWorkspaceWindowFrame(frame, in: bounds),
                      !candidates.contains(where: {
                          $0.application.processIdentifier == application.processIdentifier && CFEqual($0.window, window)
                      }) else { continue }
                // AXWindows also includes covered and minimized windows. Do not
                // use on-screen windows or the eight-app switching history here.
                candidates.append(WorkspaceWindowReturnCandidate(application: application, window: window, frame: frame))
            }
            let appCandidates = candidates[before...]
            let hasUnmatchedWindow = (workspaceFrames[application.processIdentifier] ?? []).contains { frame in
                !appCandidates.contains { candidate in
                    abs(candidate.frame.minX - frame.minX) < 3 && abs(candidate.frame.minY - frame.minY) < 3
                        && abs(candidate.frame.width - frame.width) < 3 && abs(candidate.frame.height - frame.height) < 3
                }
            }
            if hasUnmatchedWindow {
                failures.append(WorkspaceWindowReturnFailure(applicationName: application.localizedName ?? "App",
                    reason: error == .success ? "有工作区窗口暂时无法识别" : "无法读取窗口（AX \(error.rawValue)）"))
            }
        }
        return WorkspaceWindowReturnScanResult(candidates: candidates, failures: failures)
    }
}

enum WorkspaceWindowReturn {
    @MainActor
    static func inventory(on displayID: CGDirectDisplayID,
                          applications: [NSRunningApplication]? = nil) async throws -> WorkspaceWindowReturnInventory {
        guard AXIsProcessTrusted() else { throw desktopError("请为掌桌开启辅助功能权限。") }
        guard displayID != 0, displayID != CGMainDisplayID(), CGDisplayIsActive(displayID) == 1 else {
            throw desktopError("工作区尚未就绪")
        }
        let request = WorkspaceWindowReturnScan(applications: applications ?? NSWorkspace.shared.runningApplications,
            displayID: displayID, bounds: CGDisplayBounds(displayID))
        let worker = Task.detached(priority: .userInitiated) { try request.run() }
        let result = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        return WorkspaceWindowReturnInventory(targets: result.candidates.map {
            WorkspaceWindowTarget(application: $0.application, window: $0.window, displayID: displayID)
        }, failures: result.failures)
    }

    @MainActor
    static func sendAll(on displayID: CGDirectDisplayID, applications: [NSRunningApplication]? = nil,
                        layoutMemory: WorkspaceWindowLayoutMemory? = nil,
                        isCurrent: () -> Bool = { true }, progress: (Int, Int) -> Void = { _, _ in }) async throws -> WorkspaceWindowReturnReport {
        let mainID = CGMainDisplayID()
        let bounds = CGDisplayBounds(displayID)
        func validateContext() throws {
            try Task.checkCancellation()
            guard isCurrent(), displayID != 0, displayID != mainID,
                  CGMainDisplayID() == mainID, CGDisplayIsActive(displayID) == 1,
                  CGDisplayBounds(displayID) == bounds else { throw desktopError("工作区或主屏已变化，请重试") }
        }
        try validateContext()
        let inventory = try await inventory(on: displayID, applications: applications)
        try validateContext()
        var report = WorkspaceWindowReturnReport(failures: inventory.failures)
        progress(0, inventory.targets.count)
        for (index, target) in inventory.targets.enumerated() {
            try validateContext()
            do {
                try await target.sendToMainDisplay(preserveMinimized: true,
                    cascadeIndex: report.returnedCount, destinationMainID: mainID, layoutMemory: layoutMemory)
                report.returnedCount += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.failures.append(WorkspaceWindowReturnFailure(applicationName: target.application.localizedName ?? "App",
                    reason: error.localizedDescription))
            }
            try validateContext()
            progress(index + 1, inventory.targets.count)
        }
        return report
    }
}
