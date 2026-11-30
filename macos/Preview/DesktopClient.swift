import AppKit
import CoreImage
import VideoToolbox

struct DesktopFrame {
    let pixels: CVPixelBuffer
    let captured: Double?
    let encodeStarted: Double?
    let encoded: Double
    let received: Double
    let decoded: Double
    let bytes: Int
}

/// The reader and decoder run independently of the window. Only the latest
/// decoded picture is retained, so an overloaded UI cannot accumulate frames.
final class DesktopClient: @unchecked Sendable {
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "loupe.desktop.input")
    private var fd: Int32 = -1
    private var stopped = false
    private var latest: DesktopFrame?
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private var readerFinished = false
    private var decodedFrames = 0
    var previewDiagnostics: [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return ["readerFinished": readerFinished, "decodedFrames": decodedFrames, "stopped": stopped]
    }
    var onStatus: ((String) -> Void)?

    func start(port: UInt16) {
        Thread.detachNewThread { [self] in
            defer { lock.lock(); readerFinished = true; lock.unlock() }
            do { try readStream(port: port) }
            catch { report(error.localizedDescription) }
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        if fd >= 0 { shutdown(fd, SHUT_RDWR) }
        latest = nil
        lock.unlock()
    }

    func takeLatest() -> DesktopFrame? {
        lock.lock()
        defer { lock.unlock() }
        let frame = latest
        latest = nil
        return frame
    }

    func sendPointer(x: Int, y: Int, click: Bool) {
        guard (0...65535).contains(x), (0...65535).contains(y) else { return }
        send(Data([click ? 2 : 1, 4, UInt8(x >> 8), UInt8(x & 255),
                   UInt8(y >> 8), UInt8(y & 255)]))
    }

    func sendAction(_ action: UInt8) { send(Data([4, 1, action])) }

    func sendText(_ text: String) {
        var chunk = Data()
        for character in text {
            let bytes = Data(String(character).utf8)
            if chunk.count + bytes.count > 240, !chunk.isEmpty {
                send(Data([3, UInt8(chunk.count)]) + chunk)
                chunk.removeAll(keepingCapacity: true)
            }
            // Keep each grapheme intact, including surrogate pairs and emoji.
            guard bytes.count <= 240 else { continue }
            chunk.append(bytes)
        }
        if !chunk.isEmpty { send(Data([3, UInt8(chunk.count)]) + chunk) }
    }

    private func send(_ packet: Data) {
        writer.async { [self] in
            lock.lock()
            defer { lock.unlock() }
            guard !stopped, fd >= 0 else { return }
            packet.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return }
                    offset += count
                }
            }
        }
    }

    private func report(_ message: String) {
        print("desktop client: \(message)")
        DispatchQueue.main.async { [weak self] in self?.onStatus?(message) }
    }

    private func readStream(port: UInt16) throws {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw error("创建连接失败") }
        var yes: Int32 = 1
        setsockopt(socketFD, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { close(socketFD); throw error("连接本机推流失败") }
        lock.lock()
        if stopped { lock.unlock(); close(socketFD); return }
        fd = socketFD
        lock.unlock()
        defer {
            lock.lock()
            fd = -1
            close(socketFD)
            lock.unlock()
            if let session { VTDecompressionSessionInvalidate(session) }
            session = nil
        }
        send(Data([5, 1, 1]))
        report("已连接 · 等待首帧")
        while let header = readExact(socketFD, 5) {
            let length = Int(u32(header, 1))
            guard (1...16_777_216).contains(length) else { throw error("收到无效视频长度") }
            guard let payload = readExact(socketFD, length) else { break }
            lock.lock(); let stopping = stopped; lock.unlock()
            if stopping { break }
            if header[0] == MsgType.config { try configure(payload) }
            else if header[0] == MsgType.frame || header[0] == MsgType.timedFrame {
                try decode(payload, measured: header[0] == MsgType.timedFrame)
            }
        }
        lock.lock()
        let expected = stopped
        lock.unlock()
        if !expected { report("连接已断开，可点“重连”") }
    }

    private func readExact(_ socketFD: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        let succeeded = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < count {
                let size = Darwin.read(socketFD, base.advanced(by: offset), count - offset)
                if size < 0, errno == EINTR { continue }
                guard size > 0 else { return false }
                offset += size
            }
            return true
        }
        return succeeded ? data : nil
    }

    private func configure(_ data: Data) throws {
        guard data.count >= 16 else { throw error("视频配置不完整") }
        let width = Int(u32(data, 0)), height = Int(u32(data, 4))
        guard (2...16384).contains(width), (2...16384).contains(height) else { throw error("无效视频尺寸") }
        let spsLength = Int(u32(data, 8))
        guard spsLength > 0, 12 + spsLength + 4 <= data.count else { throw error("SPS 不完整") }
        let ppsOffset = 12 + spsLength
        let ppsLength = Int(u32(data, ppsOffset))
        guard ppsLength > 0, ppsOffset + 4 + ppsLength <= data.count else { throw error("PPS 不完整") }
        let sps = data.subdata(in: 12..<(12 + spsLength))
        let pps = data.subdata(in: (ppsOffset + 4)..<(ppsOffset + 4 + ppsLength))
        var description: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                let pointers = [spsRaw.bindMemory(to: UInt8.self).baseAddress!, ppsRaw.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { p in sizes.withUnsafeBufferPointer { s in
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                        parameterSetCount: 2, parameterSetPointers: p.baseAddress!, parameterSetSizes: s.baseAddress!,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &description)
                }}
            }
        }
        guard status == noErr, let description else { throw error("初始化 H.264 配置失败：\(status)") }
        if let session { VTDecompressionSessionInvalidate(session) }
        format = description
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        let result = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: description,
            decoderSpecification: nil, imageBufferAttributes: attributes, decompressionSessionOut: &session)
        guard result == noErr else { throw error("初始化解码器失败：\(result)") }
        report("\(width) × \(height) · 实时预览")
    }

    private func decode(_ data: Data, measured: Bool) throws {
        let offset = measured ? 24 : 8
        guard data.count > offset, let format, let session else { return }
        let received = Date().timeIntervalSince1970
        let captured = measured ? timestamp(data, 0) : nil
        let encodeStarted = measured ? timestamp(data, 8) : nil
        let encoded = timestamp(data, measured ? 16 : 0)
        let video = data.subdata(in: offset..<data.count)
        var block: CMBlockBuffer?
        let created = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
            memoryBlock: nil, blockLength: video.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: video.count, flags: 0, blockBufferOut: &block)
        guard created == noErr, let block else { throw error("视频缓冲区分配失败") }
        let copied = video.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: video.count)
        }
        guard copied == noErr else { throw error("视频缓冲区写入失败") }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = video.count
        let result = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard result == noErr, let sample else { throw error("视频样本创建失败") }
        var flags: VTDecodeInfoFlags = []
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: &flags) {
            [weak self] status, _, pixels, _, _ in
            guard status == noErr, let pixels, let self else { return }
            let frame = DesktopFrame(pixels: pixels, captured: captured, encodeStarted: encodeStarted,
                encoded: encoded, received: received, decoded: Date().timeIntervalSince1970, bytes: video.count)
            self.lock.lock()
            if !self.stopped { self.latest = frame; self.decodedFrames += 1 }
            self.lock.unlock()
        }
    }

    private func u32(_ data: Data, _ offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    private func timestamp(_ data: Data, _ offset: Int) -> Double {
        Double(data[offset..<(offset + 8)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }) / 1_000_000
    }
    private func error(_ message: String) -> NSError {
        NSError(domain: "loupe.desktop", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
