import AppKit

@MainActor
final class WorkspaceConnectionRecoveryProbe: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in await run() }
    }
    private func run() async {
        let output = URL(fileURLWithPath: desktopArgument("--probe-output")!)
        let app = output.appendingPathComponent("Fixture.app")
        let daemon = output.appendingPathComponent("service.plist")
        let desktop = output.appendingPathComponent("desktop.plist")
        var checks: [String: Bool] = [:]
        var failure = ""
        var calls: [(String, [String])] = []
        var serviceRestarted = false, agentRestarted = false
        func job(_ path: URL, label: String, executable: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList:
                ["Label": label, "ProgramArguments": [app.appendingPathComponent("Contents/MacOS/" + executable).path]],
                format: .xml, options: 0)
            try data.write(to: path)
        }
        func resetJobs() throws {
            try job(daemon, label: ToDeskConnection.serviceLabel, executable: "ToDesk_Service")
            try job(desktop, label: ToDeskConnection.desktopLabel, executable: "ToDesk_Session_Proxy")
        }
        func runner(_ path: String, _ args: [String]) async throws -> String {
            calls.append((path, args))
            if path == "/usr/bin/osascript" { serviceRestarted = true; return "" }
            if args.first == "kickstart" { agentRestarted = true; return "" }
            let isService = args.last?.hasPrefix("system/") == true
            return "state = running\n pid = \(isService ? (serviceRestarted ? 202 : 101) : (agentRestarted ? 404 : 303))\n"
        }
        do {
            let bin = app.appendingPathComponent("Contents/MacOS")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            for name in ["ToDesk_Service", "ToDesk_Session_Proxy"] {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin.appendingPathComponent(name))
            }
            try resetJobs()
            try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop, userID: 511, run: runner)
            checks["restartsSystemServiceAndDesktopAgent"] = serviceRestarted && agentRestarted
            checks["privilegedCommandUsesFixedService"] = calls.filter { $0.0 == "/usr/bin/osascript" }.map { $0.1 } ==
                [["-e", "do shell script \"/bin/launchctl kickstart -k system/com.youqu.todesk.service\" with administrator privileges"]]
            checks["desktopRestartTargetsOnlyCurrentGUI"] = calls.contains { $0.0 == "/bin/launchctl" && $0.1 == ["kickstart", "-k", "gui/511/com.youqu.todesk.desktop"] }
            checks["checksBothProcessesAfterRestart"] = calls.suffix(2).allSatisfy { $0.1.first == "print" }
            calls = []; serviceRestarted = false; agentRestarted = false
            try job(daemon, label: "unexpected.service", executable: "ToDesk_Service")
            do { try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop, run: runner); checks["rejectsDifferentServiceLabel"] = false }
            catch { checks["rejectsDifferentServiceLabel"] = calls.isEmpty }
            try resetJobs()
            try job(desktop, label: ToDeskConnection.desktopLabel, executable: "ToDesk_Service")
            do { try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop, run: runner); checks["rejectsDifferentAgentExecutable"] = false }
            catch { checks["rejectsDifferentAgentExecutable"] = calls.isEmpty }
            try resetJobs()
            do {
                try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop) { path, args in
                    if path == "/usr/bin/osascript" { throw CancellationError() }
                    return try await runner(path, args)
                }
                checks["cancelledAuthorizationStopsRecovery"] = false
            } catch is CancellationError { checks["cancelledAuthorizationStopsRecovery"] = !agentRestarted }
            calls = []
            do {
                try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop) { path, args in
                    calls.append((path, args))
                    throw workspaceError("service unavailable")
                }
                checks["missingLoadedServiceDoesNotRequestAuthorization"] = false
            } catch { checks["missingLoadedServiceDoesNotRequestAuthorization"] = calls.count == 1 && calls.first?.0 == "/bin/launchctl" && calls.first?.1.first == "print" && !agentRestarted }
            do {
                try await ToDeskConnection.restart(app: app, daemon: daemon, desktop: desktop) { _, args in
                    args.first == "print" ? "pid = 101\n" : ""
                }
                checks["unchangedPIDsCannotReportSuccessfulRestart"] = false
            } catch { checks["unchangedPIDsCannotReportSuccessfulRestart"] = true }
            let child = Task { try await ToDeskConnection.executeForTesting("/bin/sleep", ["30"]) }
            try? await Task.sleep(nanoseconds: 100_000_000)
            let cancelledAt = Date(); child.cancel()
            do { _ = try await child.value; checks["cancellationTerminatesOwnedSubprocess"] = false }
            catch is CancellationError { checks["cancellationTerminatesOwnedSubprocess"] = Date().timeIntervalSince(cancelledAt) < 2 }
        } catch { checks["probeCompleted"] = false; failure = error.localizedDescription }
        let result: [String: Any] = ["checks": checks, "passed": !checks.isEmpty && checks.values.allSatisfy { $0 },
            "error": failure,
            "limitations": ["Restart commands use an isolated fixture and injected process output. No real ToDesk service is restarted and no administrator authorization is requested."]]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output.appendingPathComponent("probe-result.json"))
        }
        NSApp.terminate(nil)
    }
}
