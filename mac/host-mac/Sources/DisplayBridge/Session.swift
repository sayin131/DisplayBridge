import CoreGraphics
import CoreMedia
import Foundation

/// Ties it together for `displaybridge run`: phone connects → display + capture + encoder start;
/// RESIZE → reconfigure; disconnect → stop streaming, keep the display 10 s for a reconnect.
/// All state changes happen on `queue`.
final class Session: ServerDelegate {
    private let config: Config
    private let server: Server
    private let display: VirtualDisplay
    private let capturer = Capturer()
    private let injector: InputInjector?
    private let queue = DispatchQueue(label: "displaybridge.session")
    private var encoder: Encoder?
    private var codec = Codec.h264
    private var phoneSize = (width: 0, height: 0, dpi: 0)
    private var fps = 60
    private var wantedFps = 60
    private var maxFps = 60
    private var mbit = 20.0
    private var removal: DispatchWorkItem?
    private var desktop = (width: 0, height: 0)
    private var connected = false

    private let key: String
    private let audio = SystemAudio()
    let slot: Int
    private var asked = false
    var onNewWindow: (() -> Void)?
    var isConnected: Bool { server.hasClient }

    init(config: Config, slot: Int = 0) {
        self.slot = slot
        key = slot == 0 ? "screen" : "screen\(slot)"
        self.config = config
        server = Server(port: config.port)
        wantedFps = config.fps
        mbit = config.bitrateMbps
        display = VirtualDisplay(name: config.name, hiDPI: config.hiDPI, scale: config.scale)
        injector = config.input ? InputInjector() : nil
        if !config.input { Log.info("touch input disabled (--no-input)") }
        server.delegate = self
        display.slot = UInt32(slot)
    }

    func start() throws { try server.start() }

    /// Screen picked in the menu to mirror; 0 means a new extended display.
    private var mirrorID: CGDirectDisplayID {
        let id = CGDirectDisplayID(UserDefaults.standard.integer(forKey: key))
        return id != 0 && CGDisplayIsOnline(id) != 0 ? id : 0
    }
    private var activeID: CGDirectDisplayID { mirrorID != 0 ? mirrorID : display.displayID }
    var choice: Int { UserDefaults.standard.integer(forKey: key) }
    var virtualID: CGDirectDisplayID { display.displayID }

    /// The Quest app reconnects by itself and picks up the new choice.
    func remember(_ id: CGDirectDisplayID) { UserDefaults.standard.set(Int(id), forKey: key) }

    func select(_ id: CGDirectDisplayID) {
        UserDefaults.standard.set(Int(id), forKey: key)
        queue.async { [self] in if connected { server.dropClient() } }
    }

    /// Ctrl+C / SIGTERM: tell the phone, stop everything, remove the display.
    /// Never blocks for long: waits at most 2 s for the stream to stop, then removes the display anyway.
    func shutdown() {
        if server.hasClient { server.send(encodeMessage(.bye)) }
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in stopStream(); audio.set(0, server: server); done.signal() }
        _ = done.wait(timeout: .now() + 2)
        let flushed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [server] in server.flush(); flushed.signal() }
        _ = flushed.wait(timeout: .now() + 1)
        onMain { display.destroy() }
    }

    // MARK: ServerDelegate (called on the reader thread)

    func clientConnected() {
        queue.async { [self] in
            connected = true
            removal?.cancel()
            removal = nil
            if slot > 0 && !asked {
                asked = true
                DispatchQueue.main.sync { onNewWindow?() } // choose before the stream starts
            }
        }
    }

    func clientDisconnected() {
        queue.async { [self] in
            connected = false
            stopStream()
            audio.set(0, server: server)
            let work = DispatchWorkItem { [self] in
                guard !connected else { return }
                asked = false
                Log.info("no reconnect within \(Int(Config.reconnectGraceSeconds)) s: removing display")
                onMain { display.destroy() }
            }
            removal = work
            queue.asyncAfter(deadline: .now() + Config.reconnectGraceSeconds, execute: work)
        }
    }

    func received(_ message: Incoming) {
        switch message {
        case .touch(let t): if activeID != 0 { injector?.handle(t, displayID: activeID) }
        case .scroll(let x, let y, let steps):
            guard activeID != 0 else { return }
            let b = CGDisplayBounds(activeID)
            CGWarpMouseCursorPosition(CGPoint(x: b.minX + CGFloat(x) / 65535 * b.width, y: b.minY + CGFloat(y) / 65535 * b.height))
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(steps * 3), wheel2: 0, wheel3: 0)?
                .post(tap: .cghidEventTap)
        case .ping(let t): server.send(pongMessage(t))
        case .sound(let mode): queue.async { [self] in audio.set(mode, server: server) }
        case .settings(let m, let f): queue.async { [self] in settings(m, f) }
        case .keyframeRequest:
            queue.async { [self] in
                Log.info("keyframe requested by phone")
                encoder?.requestKeyframe()
                capturer.redeliverLast()
            }
        case .hello(let h): queue.async { [self] in hello(h) }
        case .resize(let w, let h, let dpi): queue.async { [self] in resize(w, h, dpi) }
        }
    }

    // MARK: Session logic (on queue)

    /// Extended display: as tall as the Mac's main screen (same text size), shaped like the Quest window.
    private func wanted(_ w: Int, _ h: Int) -> (width: Int, height: Int) {
        guard CGMainDisplayID() != display.displayID, h > 0,
              let m = CGDisplayCopyDisplayMode(CGMainDisplayID()) else { return (w, h) }
        let height = m.height * 2
        let shape = min(2.4, max(1.0, Double(w) / Double(h))) // no extreme shapes
        return (Int(Double(height) * shape) & ~1, height)
    }

    /// Creates or reshapes the virtual display to suit the Quest window.
    private func fitDisplay(_ dpi: Int) -> Bool {
        if mirrorID != 0 { onMain { display.destroy() }; return true }
        let want = wanted(phoneSize.width, phoneSize.height)
        if display.displayID == 0 {
            desktop = want
            return onMain { display.create(widthPx: want.width, heightPx: want.height, dpi: dpi) }
        }
        // rebuilding a display is slow and freezes the menu: ignore small shape changes
        if want.height == desktop.height && abs(want.width - desktop.width) < desktop.width / 100 { return true }
        desktop = want
        return onMain { display.resize(widthPx: want.width, heightPx: want.height, dpi: dpi) }
    }

    /// Quality and frame rate chosen on the Quest. Bitrate changes apply without restarting.
    private func settings(_ newMbit: Int, _ newFps: Int) {
        mbit = Double(min(100, max(3, newMbit)))
        encoder?.setBitrate(mbit)
        let chosen = min(90, max(30, newFps))
        guard chosen != wantedFps else { return }
        wantedFps = chosen
        guard connected, encoder != nil else { return } // HELLO will pick it up
        stopStream()
        fps = min(wantedFps, maxFps)
        display.refreshRate = Double(fps)
        if mirrorID == 0, display.displayID != 0 {
            guard onMain({ display.resize(widthPx: desktop.width, heightPx: desktop.height, dpi: phoneSize.dpi) }) else {
                return fatal("cannot change the frame rate")
            }
        }
        startStream()
    }

    private func hello(_ h: Hello) {
        Log.info("HELLO: protocol \(h.version), \(h.width)x\(h.height) px, \(h.dpi) dpi, max \(h.maxFps) fps, codecs \(h.codecMask & 2 != 0 ? "hevc+" : "")\(h.codecMask & 1 != 0 ? "h264" : "")")
        guard h.version == 1 else {
            Log.error("unsupported protocol version \(h.version); sending BYE")
            server.send(encodeMessage(.bye))
            server.dropClient()
            return
        }
        codec = (h.codecMask & 2 != 0 && config.codec != .h264) ? .hevc : .h264
        if config.codec == .hevc && h.codecMask & 2 == 0 { Log.info("phone has no HEVC decoder: using h264") }
        maxFps = h.maxFps > 0 ? h.maxFps : 60
        fps = min(wantedFps, maxFps)
        display.refreshRate = Double(fps)
        phoneSize = (h.width, h.height, h.dpi)
        guard fitDisplay(h.dpi) else { return fatal("cannot create virtual display") }
        startStream()
    }

    private func resize(_ w: Int, _ h: Int, _ dpi: Int) {
        guard connected, (w, h) != (phoneSize.width, phoneSize.height) else { return }
        Log.info("RESIZE: \(w)x\(h) px, \(dpi) dpi")
        stopStream()
        phoneSize = (w, h, dpi)
        guard fitDisplay(dpi) else { return fatal("resize failed") }
        startStream()
    }

    private func startStream() {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess() // shows the macOS prompt / adds DisplayBridge to the list
            Log.error("""
                Screen Recording is not granted to DisplayBridge.app.
                  System Settings → Privacy & Security → Screen & System Audio Recording → turn on DisplayBridge,
                  then restart it (macOS only applies it to a fresh launch).
                """)
            server.send(encodeMessage(.bye))
            server.flush()
            server.dropClient() // stay running; the Quest retries by itself
            return
        }
        // encode no more pixels than the Quest window can show
        let limit = (Double(phoneSize.width), Double(phoneSize.height))
        var size = (Double(desktop.width), Double(desktop.height))
        if mirrorID != 0, let m = CGDisplayCopyDisplayMode(mirrorID) {
            size = (Double(m.pixelWidth), Double(m.pixelHeight))
        }
        let fit = min(1, limit.0 / size.0, limit.1 / size.1)
        size = (size.0 * fit, size.1 * fit)
        let w = Int(size.0) & ~1, h = Int(size.1) & ~1 // encoders want even sizes
        guard let enc = Encoder(codec: codec, width: w, height: h, fps: fps, bitrateMbps: mbit) else {
            return fatal("cannot create \(codec.rawValue) encoder")
        }
        let hevc = codec == .hevc, codec = codec
        var lastConfig: Data? // per stream: a new stream always re-sends CONFIG
        enc.onOutput = { [weak self, weak enc] sb in
            guard let self, let fmt = sb.formatDescription else { return }
            let key = AnnexB.isKeyframe(sb)
            if key, let ps = AnnexB.parameterSets(fmt, hevc: hevc), ps != lastConfig {
                lastConfig = ps
                server.send(configMessage(codec: codec, width: w, height: h, parameterSets: ps))
                Log.info("CONFIG sent: \(codec.rawValue) \(w)x\(h), \(ps.count) bytes of parameter sets")
            }
            guard lastConfig != nil,
                  let au = AnnexB.accessUnit(sb, nalLengthSize: AnnexB.nalLengthSize(fmt, hevc: hevc)) else { return }
            let pts = UInt64(max(0, sb.presentationTimeStamp.seconds) * 1_000_000)
            if !server.sendFrame(frameMessage(keyframe: key, ptsMicros: pts, accessUnit: au), keyframe: key) {
                enc?.requestKeyframe() // dropped a frame: next one must be a keyframe to recover
            }
        }
        encoder = enc
        capturer.onFrame = { [weak enc] pb, pts in enc?.encode(pb, pts: pts) }
        let displayID = activeID
        let ok = blocking { [capturer, fps] in try await capturer.start(displayID: displayID, width: w, height: h, fps: fps) }
        if !ok {
            Log.error("capture failed. Is Screen Recording granted to DisplayBridge.app? (System Settings → Privacy & Security)")
            server.dropClient()
        }
    }

    private func stopStream() {
        _ = blocking { [capturer] in await capturer.stop() }
        capturer.onFrame = nil
        encoder?.invalidate()
        encoder = nil
    }

    private func fatal(_ message: String) {
        Log.error(message)
        server.send(encodeMessage(.bye))
        server.dropClient()
    }

    /// VirtualDisplay work runs on the main thread (it spins the main run loop while waiting).
    @discardableResult
    private func onMain<T>(_ work: () -> T) -> T { Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work) }
}

/// Runs async work to completion from a plain thread. Returns false if it threw.
func blocking(_ work: @escaping () async throws -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    var ok = true
    Task {
        do { try await work() } catch { Log.error("\(error.localizedDescription)"); ok = false }
        done.signal()
    }
    done.wait()
    return ok
}
