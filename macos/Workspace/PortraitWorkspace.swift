import AppKit
import CoreGraphics

/// The workspace owns the display; a preview only borrows its ID.
@MainActor
final class PortraitWorkspace {
    private(set) var displayID: CGDirectDisplayID = 0
    private(set) var revision = UUID()
    var bounds: CGRect { displayID == 0 ? .zero : CGDisplayBounds(displayID) }
    var isOnline: Bool { displayID != 0 && CGDisplayIsActive(displayID) != 0 }

    func prepare(width: Int, height: Int) async throws {
        try Task.checkCancellation()
        let size = CGSize(width: width, height: height)
        if isOnline, bounds.size == size { return }
        stop()
        revision = UUID()
        // Preserve the descriptor sizing already verified on this Mac.
        let scale = width > height ? 2 : 1
        displayID = LoupeCreateVirtualDisplay(UInt32(width * scale), UInt32(height * scale))
        guard displayID != 0 else { throw workspaceError("虚拟屏创建失败") }
        for _ in 0..<20 {
            try Task.checkCancellation()
            if isOnline, bounds.size == size {
                print("workspace ready: id=\(displayID) \(width)x\(height)")
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw workspaceError("系统未启用所选尺寸（实际 \(Int(bounds.width))×\(Int(bounds.height))）")
    }

    func stop() {
        guard displayID != 0 else { return }
        if let cursor = CGEvent(source: nil)?.location, bounds.contains(cursor) {
            returnMouseToMainDisplay()
        }
        LoupeDestroyVirtualDisplay()
        print("workspace released: id=\(displayID)")
        displayID = 0
    }

    func returnMouseToMainDisplay() {
        let main = CGDisplayBounds(CGMainDisplayID())
        CGWarpMouseCursorPosition(CGPoint(x: main.midX, y: main.midY))
    }
}

func workspaceError(_ message: String) -> NSError {
    NSError(domain: "loupe.workspace", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message])
}

enum OPPOConnection {
    private static let label = "com.oplus.dsp.rc"
    private static let executable = "/Applications/O+Connect.app/Contents/Resources/daemon/oplus_remote_service"

    /// Only the explicit connection button invokes this; preview recovery never does.
    static func prepare() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [home.appendingPathComponent("Library/LaunchAgents/\(label).plist"),
                     URL(fileURLWithPath: "/Library/LaunchAgents/\(label).plist")]
        guard FileManager.default.isExecutableFile(atPath: executable),
              let plist = paths.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: plist),
              let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              job["Label"] as? String == label,
              (job["ProgramArguments"] as? [String])?.first == executable else {
            throw workspaceError("未找到已安装的 OPPO 远控后台，请先打开 O+Connect。")
        }
        try Task.checkCancellation()
        let service = "gui/\(getuid())/\(label)"
        try await runLaunchctl(["kickstart", "-k", service])
        // Confirm that launchd has a running process, without reading account logs.
        for _ in 0..<15 {
            try Task.checkCancellation()
            let output = try await runLaunchctl(["print", service])
            if output.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("pid = ") }) {
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw workspaceError("OPPO 后台尚未运行，请稍后重新准备连接。")
    }

    @discardableResult
    private static func runLaunchctl(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                process.arguments = arguments
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw workspaceError("OPPO 后台初始化失败（\(process.terminationStatus)），请先打开 O+Connect。")
                    }
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
