import Foundation

/// ToDesk separates the system service from the user's desktop capture agent.
enum ToDeskConnection {
    static let serviceLabel = "com.youqu.todesk.service"
    static let desktopLabel = "com.youqu.todesk.desktop"
    static let application = URL(fileURLWithPath: "/Applications/ToDesk.app")
    static let servicePlist = URL(fileURLWithPath: "/Library/LaunchDaemons/com.youqu.todesk.service.plist")
    static let desktopPlist = URL(fileURLWithPath: "/Library/LaunchAgents/com.youqu.todesk.session.plist")

    static func validate(_ plist: URL, label: String, executable: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              let data = try? Data(contentsOf: plist),
              let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              job["Label"] as? String == label,
              (job["ProgramArguments"] as? [String])?.first == executable.path else {
            throw workspaceError("未找到兼容的 ToDesk 后台配置，请先安装并打开 ToDesk。")
        }
    }

    static func restart(app: URL = application, daemon: URL = servicePlist, desktop: URL = desktopPlist,
                        userID: uid_t = getuid(),
                        run: (String, [String]) async throws -> String = execute) async throws {
        try validate(daemon, label: serviceLabel, executable: app.appendingPathComponent("Contents/MacOS/ToDesk_Service"))
        try validate(desktop, label: desktopLabel, executable: app.appendingPathComponent("Contents/MacOS/ToDesk_Session_Proxy"))
        try Task.checkCancellation()
        let service = "system/\(serviceLabel)"
        let agent = "gui/\(userID)/\(desktopLabel)"
        let previousService = pid(in: try await run("/bin/launchctl", ["print", service]))
        let previousAgent = pid(in: try await run("/bin/launchctl", ["print", agent]))
        // Only this fixed service name reaches the privileged command. macOS
        // requests administrator authorization when the user clicks restart.
        let script = "do shell script \"/bin/launchctl kickstart -k system/com.youqu.todesk.service\" with administrator privileges"
        _ = try await run("/usr/bin/osascript", ["-e", script])
        try Task.checkCancellation()
        _ = try await run("/bin/launchctl", ["kickstart", "-k", agent])
        for _ in 0..<15 {
            try Task.checkCancellation()
            let currentService = pid(in: try await run("/bin/launchctl", ["print", service]))
            let currentAgent = pid(in: try await run("/bin/launchctl", ["print", agent]))
            if let currentService, let currentAgent,
               currentService != previousService, currentAgent != previousAgent { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw workspaceError("ToDesk 后台尚未重新启动，请在 Mac 上检查 ToDesk。")
    }

    private static func pid(in output: String) -> Int? {
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("pid = ") { return Int(text.dropFirst(6)) }
        }
        return nil
    }

    #if WORKSPACE_TESTING
    static func executeForTesting(_ path: String, _ arguments: [String]) async throws -> String {
        try await execute(path, arguments)
    }
    #endif

    private static func execute(_ path: String, _ arguments: [String]) async throws -> String {
        let operation = RecoveryProcess()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process(); let pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
                    process.standardOutput = pipe; process.standardError = pipe
                    do {
                        try operation.start(process)
                        let data = pipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        try operation.checkCancellation()
                        let output = String(data: data, encoding: .utf8) ?? ""
                        guard process.terminationStatus == 0 else {
                            if output.contains("(-128)") { throw CancellationError() }
                            throw workspaceError(path == "/usr/bin/osascript" ?
                                "管理员授权或服务重启未完成，请在 Mac 上重试。" : "ToDesk 后台操作失败，请先打开 ToDesk 后重试。")
                        }
                        continuation.resume(returning: output)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { operation.cancel() }
    }
}

private final class RecoveryProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    func start(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        self.process = process; try process.run()
    }
    func checkCancellation() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
}
