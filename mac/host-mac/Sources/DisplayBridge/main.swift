import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

// displaybridge: run | display | selftest | doctor   (see README / SPEC section 6.1)
Log.setup()
let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "app" // no arguments: opened from Finder
let rest = Array(args.dropFirst())

/// SIGINT/SIGTERM → `cleanup()` then exit 0. Never leaves a ghost display behind.
var signalSources: [DispatchSourceSignal] = []
func onSignals(_ cleanup: @escaping () -> Void) {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        src.setEventHandler {
            Log.info("stopping…")
            cleanup()
            exit(0)
        }
        src.resume()
        signalSources.append(src)
    }
}

/// One submenu per Quest window, rebuilt each time the menu opens.
final class ScreenMenu: NSObject, NSMenuDelegate {
    let sessions: [Session]
    init(_ sessions: [Session]) { self.sessions = sessions }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let ours = sessions.map { $0.virtualID }
        for session in sessions where session.slot == 0 || session.isConnected {
            let slot = session.slot
            let sub = NSMenu()
            func add(_ title: String, _ id: Int) {
                let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
                item.target = self
                item.tag = id
                item.representedObject = session
                item.state = id == session.choice ? .on : .off
                sub.addItem(item)
            }
            add("New extended display", 0)
            for screen in NSScreen.screens {
                guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                      !ours.contains(n.uint32Value) else { continue }
                add("Mirror \(screen.localizedName)", n.intValue)
            }
            let parent = NSMenuItem(title: "Quest window \(slot + 1)", action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        let wifi = NSMenuItem(title: "Allow Wi-Fi connections", action: #selector(toggleWifi), keyEquivalent: "")
        wifi.target = self
        wifi.state = UserDefaults.standard.bool(forKey: "wifi") ? .on : .off
        menu.addItem(wifi)
        if wifi.state == .on {
            let ips = Host.current().addresses.filter { $0.contains(".") && !$0.hasPrefix("127.") }
            menu.addItem(withTitle: "IP: " + ips.joined(separator: ", "), action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Pairing code: " + Server.pairCode, action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DisplayBridge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// Asked on the Mac each time the Quest opens another window.
    func ask(_ session: Session) {
        var ids = [0]
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        picker.addItem(withTitle: "Create a new extended display")
        let ours = sessions.map { $0.virtualID }
        for screen in NSScreen.screens {
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  !ours.contains(n.uint32Value) else { continue }
            picker.menu?.addItem(withTitle: "Mirror \(screen.localizedName)", action: nil, keyEquivalent: "")
            ids.append(n.intValue)
        }
        let alert = NSAlert()
        alert.messageText = "New Quest window \(session.slot + 1)"
        alert.informativeText = "What should it show?"
        alert.accessoryView = picker
        alert.addButton(withTitle: "Show")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        session.remember(CGDirectDisplayID(ids[max(0, picker.indexOfSelectedItem)]))
    }

    @objc func toggleWifi() {
        let on = !UserDefaults.standard.bool(forKey: "wifi")
        UserDefaults.standard.set(on, forKey: "wifi")
        if !on { sessions.forEach { $0.select(CGDirectDisplayID($0.choice)) } } // drops current clients
    }

    @objc func pick(_ item: NSMenuItem) {
        (item.representedObject as? Session)?.select(CGDirectDisplayID(item.tag))
    }
}

/// Keeps the USB tunnel to the Quest open, including after the cable is replugged.
func adbReverse(_ port: Int) {
    let paths = ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]
    guard let adb = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adb)
    p.arguments = ["reverse", "tcp:\(port)", "tcp:\(port)"]
    try? p.run()
}

/// Blocks at launch until both permissions are granted, so nothing interrupts later.
func setupPermissions() {
    let services = [(CGPreflightScreenCaptureAccess(), "ScreenCapture"), (AXIsProcessTrusted(), "Accessibility")]
    if services.allSatisfy({ $0.0 }) { return }
    // remove stale entries left by an older build, so macOS asks afresh
    for (granted, service) in services where !granted {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, Bundle.main.bundleIdentifier ?? "io.github.sayin131.displaybridge.host"]
        try? p.run()
        p.waitUntilExit()
    }
    _ = CGRequestScreenCaptureAccess()
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    NSApplication.shared.setActivationPolicy(.accessory)
    while true {
        let alert = NSAlert()
        alert.messageText = "DisplayBridge setup"
        alert.informativeText = "Turn on DisplayBridge under both Screen Recording and Accessibility, then click Restart.\n\n"
            + "Accessibility: \(AXIsProcessTrusted() ? "granted" : "needed")\n"
            + "Screen Recording: macOS applies it after a restart."
        for title in ["Restart", "Open Screen Recording", "Open Accessibility", "Quit"] { alert.addButton(withTitle: title) }
        NSApp.activate(ignoringOtherApps: true)
        let pane: String
        switch alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue {
        case 0:
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", "sleep 1; open \"$0\"", Bundle.main.bundlePath]
            try? relaunch.run()
            exit(0)
        case 1: pane = "Privacy_ScreenCapture"
        case 2: pane = "Privacy_Accessibility"
        default: exit(0)
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
        // leave System Settings usable until the person comes back
        let wait = NSAlert()
        wait.messageText = "Turn on DisplayBridge in System Settings, then click Done."
        wait.addButton(withTitle: "Done")
        wait.window.level = .floating
        wait.runModal()
    }
}

switch command {
case "app":
    setupPermissions()
    let sessions = (0..<16).map { slot -> Session in
        var config = Config.parse([])
        config.port += UInt16(slot)
        if slot > 0 { config.name += " \(slot + 1)" }
        return Session(config: config, slot: slot)
    }
    for session in sessions {
        do { try session.start() } catch { fail("\(error)") }
    }
    let tunnels = { (27183...27198).forEach { adbReverse($0) } }
    tunnels()
    Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in tunnels() }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.title = "DisplayBridge"
    let menu = NSMenu()
    let screens = ScreenMenu(sessions)
    for session in sessions { session.onNewWindow = { [unowned session] in screens.ask(session) } }
    menu.delegate = screens
    item.menu = menu
    _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        sessions.forEach { $0.shutdown() }
    }
    app.run()

case "run":
    let config = Config.parse(rest)
    Log.info("DisplayBridge host: codec \(config.codec.rawValue), \(config.fps) fps, \(config.bitrateMbps) Mbit/s, hiDPI \(config.hiDPI) scale \(config.scale)")
    let session = Session(config: config)
    do { try session.start() } catch { fail("\(error)") }
    onSignals { session.shutdown() }
    Log.info("waiting for the phone (start the app, or use scripts/run.sh)")
    CFRunLoopRun()

case "display":
    let config = Config.parse(rest)
    guard config.width > 0, config.height > 0 else { fail("usage: displaybridge display --width W --height H [--dpi D] [--hidpi|--no-hidpi] [--scale S]") }
    let display = VirtualDisplay(name: config.name, hiDPI: config.hiDPI, scale: config.scale)
    guard display.create(widthPx: config.width, heightPx: config.height, dpi: config.dpi) else { exit(1) }
    Log.info("display ready; drag a window onto it. Ctrl+C removes it.")
    onSignals { DispatchQueue.main.sync { display.destroy() } }
    CFRunLoopRun()

case "selftest":
    exit(SelfTest.run(synthetic: rest.contains("--synthetic")))

case "doctor":
    let v = ProcessInfo.processInfo.operatingSystemVersion
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var chip = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("machdep.cpu.brand_string", &chip, &size, nil, 0)
    func mark(_ ok: Bool) -> String { ok ? "OK " : "NO " }
    print("macOS            \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)  \(mark(v.majorVersion >= 14))(need 14+)")
    print("chip             \(String(cString: chip))")
    print("Screen Recording \(mark(CGPreflightScreenCaptureAccess()))(System Settings → Privacy & Security → Screen & System Audio Recording → DisplayBridge)")
    print("Accessibility    \(mark(AXIsProcessTrusted()))(System Settings → Privacy & Security → Accessibility → DisplayBridge)")
    print("HEVC encoder     \(mark(Encoder.hardwareAvailable(.hevc)))(hardware)")
    print("H.264 encoder    \(mark(Encoder.hardwareAvailable(.h264)))(hardware)")
    print("CGVirtualDisplay \(mark(NSClassFromString("CGVirtualDisplay") != nil))(private API present)")
    print("executable       \(Bundle.main.executablePath ?? "?")")

case "set-mode": // internal: VirtualDisplay runs this in a child process
    guard rest.count == 4, let id = UInt32(rest[0]), let w = Int(rest[1]), let h = Int(rest[2]) else { exit(2) }
    exit(VirtualDisplay.setMode(displayID: id, pointW: w, pointH: h, hiDPI: rest[3] == "1"))

default:
    print("""
    usage: displaybridge <command>
      run [--port 27183] [--codec auto|hevc|h264] [--fps 60] [--bitrate 20] [--hidpi|--no-hidpi]
          [--scale 2.0] [--no-input] [--name "DisplayBridge Display"]
      display --width W --height H [--dpi D] [--hidpi|--no-hidpi] [--scale S]
      selftest [--synthetic]
      doctor
    """)
    exit(command == "help" || command == "--help" ? 0 : 2)
}
