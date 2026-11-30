import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

enum MsgType {
    static let config: UInt8 = 1
    static let frame: UInt8 = 2
    // Opt-in desktop diagnostics; legacy Android clients still receive type 2.
    static let timedFrame: UInt8 = 5
}

final class FrameTiming {
    let captured: Double
    let encodeStarted: Double
    init(captured: Double, encodeStarted: Double = Date().timeIntervalSince1970) {
        self.captured = captured
        self.encodeStarted = encodeStarted
    }
}

// MARK: - TCP

final class TCPServer {
    private let port: UInt16
    private let bindAddress: String
    private var listenFd: Int32 = -1
    private var stopped = false
    var onClient: ((Int32) -> Void)?

    init(port: UInt16, bindAddress: String = "127.0.0.1") {
        self.port = port
        self.bindAddress = bindAddress
    }

    func start() throws {
        listenFd = socket(AF_INET, SOCK_STREAM, 0)
        guard listenFd >= 0 else { throw posixError("socket") }

        var yes: Int32 = 1
        setsockopt(listenFd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(bindAddress)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw posixError("bind") }
        guard listen(listenFd, 4) == 0 else { throw posixError("listen") }

        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    private func acceptLoop() {
        while !stopped {
            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let fd = accept(listenFd, &addr, &len)
            if fd < 0 { continue }
            onClient?(fd)
        }
    }

    func stop() {
        stopped = true
        guard listenFd >= 0 else { return }
        shutdown(listenFd, SHUT_RDWR)
        close(listenFd)
        listenFd = -1
    }

    private func posixError(_ what: String) -> NSError {
        NSError(domain: "loupe", code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "\(what) failed: \(String(cString: strerror(errno)))"])
    }
}

final class ClientConnection {
    let fd: Int32
    private let queue = DispatchQueue(label: "loupe.client.send")
    private let stateLock = NSLock()
    private var dead = false
    private var sentConfig = false
    private var controls: [(UInt8, Data)] = []
    private var pendingFrame: Data?
    private var writing = false
    private var needsKeyFrame = false
    private var timingFrames = false
    var targetPID: pid_t?
    var targetWindowID: Int?
    var inputHandler: ((UInt8, Data) -> Void)?
    /// Video pixels are captured at Retina density; CGEvent wants screen points.
    var pointsPerPixel: Double = 1.0
    /// Global origin of the captured display (non-zero for the virtual portrait screen).
    var inputOrigin = CGPoint.zero

    init(fd: Int32) {
        self.fd = fd
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    }
    deinit { close(fd) }

    var isDead: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dead
    }

    private func markDead() {
        stateLock.lock()
        dead = true
        stateLock.unlock()
    }

    func closeConnection() {
        stateLock.lock()
        let alreadyDead = dead
        dead = true
        stateLock.unlock()
        if !alreadyDead { shutdown(fd, SHUT_RDWR) }
    }

    var needsConfig: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !sentConfig
    }

    func markConfigSent() {
        stateLock.lock()
        sentConfig = true
        stateLock.unlock()
    }

    func send(type: UInt8, payload: Data) {
        if type == MsgType.frame || type == MsgType.timedFrame {
            enqueueFrame(payload, type: type)
        } else {
            stateLock.lock()
            controls.append((type, payload))
            let idle = !writing
            writing = true
            stateLock.unlock()
            if idle { pump() }
        }
    }

    private var pendingFrameType = MsgType.frame

    var wantsTimingFrames: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return timingFrames
    }

    private func enqueueFrame(_ payload: Data, type: UInt8) {
        stateLock.lock()
        if pendingFrame != nil { needsKeyFrame = true }   // dropping the older frame
        pendingFrame = payload
        pendingFrameType = type
        let idle = !writing
        writing = true
        stateLock.unlock()
        if idle { pump() }
    }

    var wantsKeyFrame: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return needsKeyFrame
    }

    func markKeyFrameSent() {
        stateLock.lock()
        needsKeyFrame = false
        stateLock.unlock()
    }

    /// Writes control packets first, then the freshest frame; frames never pile up.
    private func pump() {
        queue.async { [weak self] in
            guard let self else { return }
            while true {
                self.stateLock.lock()
                if !self.controls.isEmpty {
                    let item = self.controls.removeFirst()
                    self.stateLock.unlock()
                    if !self.writePacket(item.0, item.1) { return }
                    continue
                }
                if let payload = self.pendingFrame {
                    let type = self.pendingFrameType
                    self.pendingFrame = nil
                    self.stateLock.unlock()
                    if !self.writePacket(type, payload) { return }
                    continue
                }
                self.writing = false
                self.stateLock.unlock()
                return
            }
        }
    }

    private func writePacket(_ type: UInt8, _ payload: Data) -> Bool {
        guard !isDead else { return false }
        var packet = Data([type])
        var len = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &len) { packet.append(contentsOf: $0) }
        packet.append(payload)

        var ok = true
        packet.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard var base = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let n = write(fd, base, remaining)
                if n <= 0 {
                    ok = false
                    return
                }
                base = base.advanced(by: n)
                remaining -= n
            }
        }
        if !ok {
            closeConnection()
        }
        return ok
    }

    func startReadingInput() {
        Thread.detachNewThread { [weak self, fd, pointsPerPixel, inputOrigin, targetPID, targetWindowID, inputHandler] in
            defer { self?.closeConnection() }
            var head = [UInt8](repeating: 0, count: 2)
            while true {
                guard Self.readExact(fd, &head, 2) else { return }
                let kind = head[0]
                var body = [UInt8](repeating: 0, count: Int(head[1]))
                if !body.isEmpty {
                    guard Self.readExact(fd, &body, body.count) else { return }
                }
                if (1...4).contains(kind), let inputHandler {
                    inputHandler(kind, Data(body))
                    continue
                }
                switch kind {
                case 1, 2:
                    guard body.count == 4 else { continue }
                    let x = Int(body[0]) << 8 | Int(body[1])
                    let y = Int(body[2]) << 8 | Int(body[3])
                    postMouse(x: inputOrigin.x + Double(x) * pointsPerPixel,
                              y: inputOrigin.y + Double(y) * pointsPerPixel,
                              click: kind == 2, targetPID: targetPID, targetWindowID: targetWindowID)
                case 3:
                    if let text = String(bytes: body, encoding: .utf8) { postText(text, targetPID: targetPID) }
                case 4:
                    if let action = body.first { postAction(action, targetPID: targetPID) }
                case 5:
                    if let self {
                        self.stateLock.lock()
                        self.timingFrames = body.first == 1
                        self.stateLock.unlock()
                    }
                default:
                    break
                }
            }
        }
    }

    private static func readExact(_ fd: Int32, _ buffer: inout [UInt8], _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = read(fd, &buffer[got], count - got)
            if n <= 0 { return false }
            got += n
        }
        return true
    }
}
