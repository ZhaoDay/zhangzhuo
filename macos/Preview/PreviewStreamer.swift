import Foundation
import CoreGraphics
import AppKit
import ScreenCaptureKit
import VideoToolbox

private final class SnapshotFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let captured: Double
    init(pixels: CVPixelBuffer, captured: Double) { self.pixels = pixels; self.captured = captured }
}


// MARK: - Streamer

final class Streamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let captureQueue = DispatchQueue(label: "loupe.capture")
    private var stream: SCStream?
    private var compression: VTCompressionSession?
    var localInputTargetPID: pid_t?
    var localInputTargetWindowID: Int?
    var localInputHandler: ((UInt8, Data) -> Void)?
    private var captureEpoch = UUID()
    private var clients: [ClientConnection] = []
    private let clientsLock = NSLock()
    private var forceKeyFrame = false
    private var capturedDisplay: SCDisplay?
    private(set) var virtualOrigin: CGPoint?
    var onCaptureStopped: ((String) -> Void)?
    private var pointsPerPixel = 1.0
    private var bitrate = 8_000_000
    private var fps = 30
    private var captureScale: Double?
    private var virtualWidth = 0
    private var virtualHeight = 0
    private var workspaceDisplayID: CGDirectDisplayID?
    private var ownsVirtualDisplay = false
    private var windowOwner: String?
    private var inputOrigin = CGPoint.zero
    private var captureFilter: SCContentFilter?
    private var capturedWindowID: CGWindowID?
    private var capturedWindowSize = CGSize.zero
    private var capturedWindowOrigin = CGPoint.zero

    /// True when the shared window was resized or moved.
    func windowSizeDrifted() -> Bool {
        guard let id = capturedWindowID else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? [String: CGFloat],
              let width = bounds["Width"], let height = bounds["Height"],
              let originX = bounds["X"], let originY = bounds["Y"] else { return false }
        let sizeChanged = abs(width - capturedWindowSize.width) > 2 || abs(height - capturedWindowSize.height) > 2
        let moved = abs(originX - capturedWindowOrigin.x) > 2 || abs(originY - capturedWindowOrigin.y) > 2
        return sizeChanged || moved
    }

    func configure(bitrate: Int, fps: Int, captureScale: Double?,
                   virtualWidth: Int = 0, virtualHeight: Int = 0,
                   windowOwner: String? = nil, workspaceDisplayID: CGDirectDisplayID? = nil) {
        self.bitrate = bitrate
        self.fps = fps
        self.captureScale = captureScale
        self.virtualWidth = virtualWidth
        self.virtualHeight = virtualHeight
        self.windowOwner = windowOwner
        self.workspaceDisplayID = workspaceDisplayID
    }

    var clientCount: Int {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        clients.removeAll { $0.isDead }
        return clients.count
    }

    func stopCapture() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        shutdown()
    }

    func shutdown() {
        if let stream {
            stream.stopCapture { _ in }
        }
        stream = nil
        captureQueue.sync {
            captureEpoch = UUID()
            if let compression {
                VTCompressionSessionCompleteFrames(compression, untilPresentationTimeStamp: .invalid)
                VTCompressionSessionInvalidate(compression)
            }
            compression = nil
        }
        clientsLock.lock()
        let snapshot = clients
        clients.removeAll()
        clientsLock.unlock()
        for conn in snapshot { conn.closeConnection() }
        if ownsVirtualDisplay {
            LoupeDestroyVirtualDisplay()
            ownsVirtualDisplay = false
        }
    }

    private var frameWidth = 0
    private var frameHeight = 0
    private var frameCount = 0
    private var capturedSamples = 0
    var previewDiagnostics: [String: Any] {
        let captureActive = stream != nil
        return captureQueue.sync {
            ["captureActive": captureActive, "encoderActive": compression != nil,
             "capturedSamples": capturedSamples, "encodedFrames": frameCount]
        }
    }
    private var byteCount = 0
    private var lastReport = Date()

    /// Re-enumerate after the test scene launches. The application-based filter
    /// includes newly launched applications as well as the display background.
    func refreshDisplayCapture(requiredWindowID: CGWindowID? = nil) async throws {
        guard let id = capturedDisplay?.displayID, let stream else { return }
        var ready: SCShareableContent?
        for _ in 0..<12 {
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if requiredWindowID == nil || content.windows.contains(where: {
                $0.windowID == requiredWindowID && $0.isOnScreen && $0.frame.width > 0
            }) {
                ready = content
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let content = ready else { throw NSError(domain: "loupe", code: 4,
            userInfo: [NSLocalizedDescriptionKey: "示例窗口尚未显示，请重试"] ) }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { return }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        try await stream.updateContentFilter(filter)
        captureFilter = filter
        forceKeyFrame = true
    }

    func attach(server: TCPServer) {
        server.onClient = { [weak self] fd in
            guard let self else { return }
            let conn = ClientConnection(fd: fd)
            conn.pointsPerPixel = self.pointsPerPixel
            conn.inputOrigin = self.inputOrigin
            conn.targetPID = self.localInputTargetPID
            conn.targetWindowID = self.localInputTargetWindowID
            conn.inputHandler = self.localInputHandler
            conn.startReadingInput()
            self.clientsLock.lock()
            self.clients.append(conn)
            self.clientsLock.unlock()
            self.forceKeyFrame = true
            print("client connected (fd \(fd))")
            if #available(macOS 14.0, *) {
                self.pushSnapshot()
            }
        }
    }

    @available(macOS 14.0, *)
    func start() async throws {
        try Task.checkCancellation()
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: windowOwner == nil)
        try Task.checkCancellation()
        var target = content.displays.first

        if workspaceDisplayID != nil || (virtualWidth > 0 && virtualHeight > 0) {
            let created: CGDirectDisplayID
            if let workspaceDisplayID { created = workspaceDisplayID }
            else {
                created = LoupeCreateVirtualDisplay(UInt32(virtualWidth), UInt32(virtualHeight))
                ownsVirtualDisplay = created != 0
            }
            print("virtual capture target: id=\(created) borrowed=\(workspaceDisplayID != nil)")
            if created == 0 {
                throw NSError(domain: "loupe", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "虚拟屏创建失败"])
            }
            var found = false
            for _ in 0..<12 {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: windowOwner == nil)
                try Task.checkCancellation()
                if let match = content.displays.first(where: { $0.displayID == created }) {
                    target = match
                    found = true
                    let bounds = CGDisplayBounds(created)
                    print("virtual display \(created) \(Int(bounds.width))x\(Int(bounds.height))pt")
                    break
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if !found {
                print("virtual display missing from SCK: \(content.displays.map { $0.displayID })")
                throw NSError(domain: "loupe", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "虚拟屏已创建但系统未启用该尺寸"])
            }
        }

        guard let display = target else {
            throw NSError(domain: "loupe", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "no display available"])
        }

        let bounds = CGDisplayBounds(display.displayID)
        virtualOrigin = workspaceDisplayID != nil || virtualWidth > 0 ? bounds.origin : nil
        capturedDisplay = display
        let pointWidth = CGFloat(bounds.width)
        let modePixelWidth = CGDisplayCopyDisplayMode(display.displayID).map { CGFloat($0.pixelWidth) }
            ?? CGFloat(CGDisplayPixelsWide(display.displayID))
        let scale = captureScale
            ?? ((pointWidth > 0 && modePixelWidth > pointWidth) ? Double(modePixelWidth / pointWidth) : 1.0)
        pointsPerPixel = 1.0 / scale

        var filter: SCContentFilter
        var captureWidth = Int(pointWidth * scale)
        var captureHeight = Int(bounds.height * scale)

        if let owner = windowOwner,
           let window = content.windows
               .filter({ ($0.owningApplication?.applicationName ?? "").localizedCaseInsensitiveContains(owner)
                   && $0.frame.width >= 200 && $0.frame.height >= 200 })
               .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            filter = SCContentFilter(desktopIndependentWindow: window)
            inputOrigin = window.frame.origin
            captureWidth = Int(window.frame.width * scale)
            captureHeight = Int(window.frame.height * scale)
            capturedWindowID = window.windowID
            capturedWindowSize = window.frame.size
            capturedWindowOrigin = window.frame.origin
            print("window capture: \(owner) \(captureWidth)x\(captureHeight) at \(Int(window.frame.origin.x)),\(Int(window.frame.origin.y))")
        } else {
            if let owner = windowOwner {
                print("window for '\(owner)' not found, capturing the display instead")
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            inputOrigin = bounds.origin
        }
        captureFilter = filter
        captureWidth -= captureWidth % 2
        captureHeight -= captureHeight % 2

        try Task.checkCancellation()
        try setupEncoder(width: captureWidth, height: captureHeight)

        let config = SCStreamConfiguration()
        config.width = captureWidth
        config.height = captureHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 5
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.captureResolution = .best

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        self.stream = stream
        try await stream.startCapture()
        print("capturing \(frameWidth)x\(frameHeight) @\(fps)fps \(bitrate / 1000) kbps (scale \(scale), origin \(Int(inputOrigin.x)),\(Int(inputOrigin.y)))")
    }

    private func setupEncoder(width: Int, height: Int) throws {
        frameWidth = width
        frameHeight = height
        var session: VTCompressionSession?
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: encodeOutputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw NSError(domain: "loupe", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed"])
        }
        func set(_ key: CFString, _ value: CFTypeRef?) {
            let result = VTSessionSetProperty(session, key: key, value: value)
            if result != noErr {
                print("encoder: \(key) rejected (\(result))")
            }
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
        set(kVTCompressionPropertyKey_DataRateLimits, [NSNumber(value: bitrate / 8), NSNumber(value: 1)] as CFArray)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps))
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: 60))
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel)
        VTCompressionSessionPrepareToEncodeFrames(session)
        compression = session
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("capture stopped: \(error.localizedDescription)")
        onCaptureStopped?(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        capturedSamples += 1
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              rawStatus == SCFrameStatus.complete.rawValue else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let compression, hasClients() else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var flags: VTEncodeInfoFlags = []
        var frameProperties: CFDictionary?
        if forceKeyFrame || anyClientWantsKeyFrame() {
            forceKeyFrame = false
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }
        let now = Date().timeIntervalSince1970
        let hostNow = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let age = hostNow - CMTimeGetSeconds(pts)
        let timing = FrameTiming(captured: now - (age.isFinite && age >= 0 && age < 10 ? age : 0))
        let token = Unmanaged.passRetained(timing).toOpaque()
        let result = VTCompressionSessionEncodeFrame(compression, imageBuffer: imageBuffer,
                                        presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: frameProperties, sourceFrameRefcon: token,
                                        infoFlagsOut: &flags)
        if result != noErr { Unmanaged<FrameTiming>.fromOpaque(token).release() }
    }

    fileprivate func handleEncoded(_ sampleBuffer: CMSampleBuffer, timing: FrameTiming?) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var total = 0
        var ptr: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                    totalLengthOut: &total, dataPointerOut: &ptr)
        guard let ptr, total > 0 else { return }

        var payload = Data()
        let encoded = Date().timeIntervalSince1970
        var ts = UInt64(encoded * 1_000_000).bigEndian
        withUnsafeBytes(of: &ts) { payload.append(contentsOf: $0) }
        payload.append(Data(bytes: ptr, count: total))
        var timedPayload = Data()
        for timestamp in [timing?.captured ?? encoded, timing?.encodeStarted ?? encoded, encoded] {
            var value = UInt64(timestamp * 1_000_000).bigEndian
            withUnsafeBytes(of: &value) { timedPayload.append(contentsOf: $0) }
        }
        timedPayload.append(Data(bytes: ptr, count: total))

        let keyFrame = Self.isKeyFrame(sampleBuffer)
        let config = keyFrame
            ? CMSampleBufferGetFormatDescription(sampleBuffer).flatMap(configPayload)
            : nil

        clientsLock.lock()
        clients.removeAll { $0.isDead }
        let snapshot = clients
        clientsLock.unlock()

        for conn in snapshot {
            if conn.needsConfig, let config {
                conn.send(type: MsgType.config, payload: config)
                conn.markConfigSent()
            }
            if keyFrame { conn.markKeyFrameSent() }
            let measured = conn.wantsTimingFrames
            conn.send(type: measured ? MsgType.timedFrame : MsgType.frame,
                      payload: measured ? timedPayload : payload)
        }

        frameCount += 1
        byteCount += total
        let now = Date()
        if now.timeIntervalSince(lastReport) >= 3 {
            let seconds = now.timeIntervalSince(lastReport)
            print(String(format: "%.1f fps  %.0f KB/s  last frame %d bytes",
                         Double(frameCount) / seconds,
                         Double(byteCount) / 1024.0 / seconds,
                         total))
            frameCount = 0
            byteCount = 0
            lastReport = now
        }
    }

    /// ScreenCaptureKit only emits frames when content changes, so a client that joins
    /// while the screen is static would stare at black until something moves.
    @available(macOS 14.0, *)
    private func pushSnapshot() {
        guard compression != nil else { return }
        let width = frameWidth
        let height = frameHeight
        let epoch = captureEpoch
        Task.detached { [weak self] in
            guard let filter = self?.captureFilter else { return }
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = true
            config.captureResolution = .best
            let captured = Date().timeIntervalSince1970
            guard let sample = try? await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: filter, configuration: config),
                  let image = CMSampleBufferGetImageBuffer(sample) else { return }
            guard let self else { return }
            let snapshot = SnapshotFrame(pixels: image, captured: captured)
            self.captureQueue.async { [weak self] in
                guard let self, self.captureEpoch == epoch, let compression = self.compression else { return }
                let properties: CFDictionary? = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
                var flags = VTEncodeInfoFlags()
                let token = Unmanaged.passRetained(FrameTiming(captured: snapshot.captured)).toOpaque()
                let result = VTCompressionSessionEncodeFrame(
                    compression, imageBuffer: snapshot.pixels,
                    presentationTimeStamp: CMTime(value: 1, timescale: 15), duration: .invalid,
                    frameProperties: properties, sourceFrameRefcon: token, infoFlagsOut: &flags)
                if result != noErr { Unmanaged<FrameTiming>.fromOpaque(token).release() }
            }
        }
    }

    private func hasClients() -> Bool {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients.contains { !$0.isDead }
    }

    private func anyClientWantsKeyFrame() -> Bool {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients.contains { $0.wantsKeyFrame }
    }

    private static func isKeyFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[CFString: Any]] else { return true }
        let notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        return !notSync
    }

    private func configPayload(_ format: CMFormatDescription) -> Data? {
        var spsPtr: UnsafePointer<UInt8>?
        var spsLen = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsLen = 0
        var count = 0

        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr,
                parameterSetSizeOut: &spsLen, parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil) == noErr,
              CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr,
                parameterSetSizeOut: &ppsLen, parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil) == noErr,
              let spsPtr, let ppsPtr else { return nil }

        var data = Data()
        var w = UInt32(frameWidth).bigEndian
        withUnsafeBytes(of: &w) { data.append(contentsOf: $0) }
        var h = UInt32(frameHeight).bigEndian
        withUnsafeBytes(of: &h) { data.append(contentsOf: $0) }
        var len = UInt32(spsLen).bigEndian
        withUnsafeBytes(of: &len) { data.append(contentsOf: $0) }
        data.append(Data(bytes: spsPtr, count: spsLen))
        len = UInt32(ppsLen).bigEndian
        withUnsafeBytes(of: &len) { data.append(contentsOf: $0) }
        data.append(Data(bytes: ppsPtr, count: ppsLen))
        return data
    }
}


// MARK: - Encoder output

private func encodeOutputCallback(
    _ refcon: UnsafeMutableRawPointer?,
    _ source: UnsafeMutableRawPointer?,
    _ status: OSStatus,
    _ flags: VTEncodeInfoFlags,
    _ sampleBuffer: CMSampleBuffer?
) {
    let timing = source.map { Unmanaged<FrameTiming>.fromOpaque($0).takeRetainedValue() }
    guard status == noErr, let sampleBuffer, let refcon else { return }
    let streamer = Unmanaged<Streamer>.fromOpaque(refcon).takeUnretainedValue()
    streamer.handleEncoded(sampleBuffer, timing: timing)
}
