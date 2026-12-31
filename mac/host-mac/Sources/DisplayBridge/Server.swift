import Darwin
import Foundation

protocol ServerDelegate: AnyObject {
    func clientConnected()
    func received(_ message: Incoming)
    func clientDisconnected()
}

/// TCP server on 127.0.0.1 (reached from the phone through `adb reverse`). One client at a time.
/// The reader thread owns the client socket; writes go through one serial queue with a frame cap.
final class Server {
    weak var delegate: ServerDelegate?
    private let port: UInt16
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var clientFD: Int32 = -1         // guarded by lock
    private var queuedFrames = 0              // guarded by lock
    private let writeQueue = DispatchQueue(label: "displaybridge.socket.write")

    // Stats, logged every 5 s (guarded by lock)
    private var sentFrames = 0, sentBytes = 0, drops = 0
    private var statsTimer: DispatchSourceTimer?

    init(port: UInt16) { self.port = port }

    func start() throws {
        listenFD = socket(AF_INET, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw ProtocolError(description: "socket() failed: errno \(errno)") }
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = in_addr_t(0) // all interfaces; network clients must pass authorize()
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listenFD, 2) == 0 else {
            throw ProtocolError(description: "cannot listen on 127.0.0.1:\(port) (errno \(errno)); is another host running?")
        }
        Log.info("listening on 127.0.0.1:\(port)")
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
        startStats()
    }

    var hasClient: Bool { lock.lock(); defer { lock.unlock() }; return clientFD >= 0 }

    /// Queues a control message (CONFIG, PONG, BYE). Never dropped.
    func send(_ data: Data) { enqueue(data, isFrame: false) }

    /// Queues a FRAME. Returns false (dropped) when >3 frames are waiting and this is not a keyframe.
    @discardableResult
    func sendFrame(_ data: Data, keyframe: Bool) -> Bool {
        lock.lock()
        if queuedFrames >= Config.maxQueuedFrames && !keyframe {
            drops += 1
            lock.unlock()
            return false
        }
        queuedFrames += 1
        lock.unlock()
        enqueue(data, isFrame: true)
        return true
    }

    /// Waits until queued writes are flushed (used before exit so BYE gets out).
    func flush() { writeQueue.sync {} }

    /// Ends the current client connection (the reader thread notices and cleans up).
    func dropClient() {
        lock.lock(); let fd = clientFD; lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR) }
    }

    private func enqueue(_ data: Data, isFrame: Bool) {
        writeQueue.async { [self] in
            lock.lock(); let fd = clientFD; lock.unlock()
            if fd >= 0 && !writeAll(fd, data) { shutdown(fd, SHUT_RDWR) }
            lock.lock()
            if isFrame { queuedFrames -= 1; sentFrames += 1 }
            sentBytes += data.count
            lock.unlock()
        }
    }

    private func acceptLoop() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { if errno == EINTR { continue }; Log.error("accept failed: errno \(errno)"); return }
            lock.lock()
            if clientFD >= 0 {
                lock.unlock()
                Log.info("refused a second connection (only one phone at a time)")
                close(fd)
                continue
            }
            var on: Int32 = 1
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: Config.linkTimeoutSeconds, tv_usec: 0) // silent 3 s → dead link
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            clientFD = fd
            queuedFrames = 0
            lock.unlock()
            Log.info("phone connected")
            Thread.detachNewThread { [weak self] in self?.readLoop(fd) }
        }
    }

    static var pairCode: String {
        if let c = UserDefaults.standard.string(forKey: "pairCode") { return c }
        let c = String(Int.random(in: 10_000_000...99_999_999))
        UserDefaults.standard.set(c, forKey: "pairCode")
        return c
    }

    /// USB (loopback) is trusted. Wi-Fi must be switched on and send the pairing code first.
    private func authorize(_ fd: Int32) -> Bool {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &len) }
        }
        if got == 0 && UInt32(bigEndian: addr.sin_addr.s_addr) >> 24 == 127 { return true }
        guard UserDefaults.standard.bool(forKey: "wifi"),
              let h = readExact(fd, 5), h[0] == 6, h[1] == 0, h[2] == 0, h[3] == 0, h[4] == 8,
              let key = readExact(fd, 8), key == Data(Server.pairCode.utf8) else {
            sleep(1) // slows down guessing
            return false
        }
        return true
    }

    private func readLoop(_ fd: Int32) {
        var reason = "closed"
        let allowed = authorize(fd)
        if allowed { delegate?.clientConnected() }
        while allowed {
            guard let header = readExact(fd, 5) else { reason = "connection closed or silent for 3 s"; break }
            let type = header[0]
            let length = Int(header[1]) << 24 | Int(header[2]) << 16 | Int(header[3]) << 8 | Int(header[4])
            guard length <= Config.maxMessageBytes else { reason = "message too large (\(length) bytes)"; break }
            guard let payload = length == 0 ? Data() : readExact(fd, length) else { reason = "connection closed"; break }
            do {
                delegate?.received(try parseIncoming(type: type, payload: payload))
            } catch {
                reason = "\(error)"
                break
            }
        }
        lock.lock(); clientFD = -1; lock.unlock()
        writeQueue.sync {} // let in-flight writes finish before the fd number can be reused
        shutdown(fd, SHUT_RDWR)
        close(fd)
        Log.info("phone disconnected: \(reason)")
        delegate?.clientDisconnected()
    }

    private func readExact(_ fd: Int32, _ count: Int) -> Data? {
        var buf = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, count - got, 0) }
            if n > 0 { got += n } else if n < 0 && errno == EINTR { continue } else { return nil }
        }
        return Data(buf)
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n > 0 { sent += n } else if n < 0 && errno == EINTR { continue } else { return false }
            }
            return true
        }
    }

    private func startStats() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            lock.lock()
            let (frames, bytes, dropped) = (sentFrames, sentBytes, drops)
            sentFrames = 0; sentBytes = 0; drops = 0
            let connected = clientFD >= 0
            lock.unlock()
            guard connected else { return }
            let avgKB = frames > 0 ? Double(bytes) / Double(frames) / 1024 : 0
            // Round-trip time is measured and logged on the phone (PING/PONG carry its clock).
            Log.info(String(format: "stats: %.1f fps sent, avg frame %.1f KB, %.1f Mbit/s, %d drops",
                            Double(frames) / 5, avgKB, Double(bytes) * 8 / 5 / 1_000_000, dropped))
        }
        t.resume()
        statsTimer = t
    }
}
