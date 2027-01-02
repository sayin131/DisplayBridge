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
        for (title, granted, pane) in [("Screen Recording", CGPreflightScreenCaptureAccess(), "Privacy_ScreenCapture"),
                                       ("Accessibility", AXIsProcessTrusted(), "Privacy_Accessibility")] where !granted {
            let item = NSMenuItem(title: "Allow \(title)…", action: #selector(openSettings(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pane
            menu.addItem(item)
        }
        let restart = NSMenuItem(title: "Restart DisplayBridge", action: #selector(relaunch), keyEquivalent: "")
        restart.target = self
        menu.addItem(restart)
        let auto = NSMenuItem(title: "Open on Quest when plugged in (ADB)", action: #selector(toggleAutolaunch), keyEquivalent: "")
        auto.target = self
        auto.state = UserDefaults.standard.bool(forKey: "autolaunch") ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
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
            menu.addItem(withTitle: "Ready to pair from the Quest", action: nil, keyEquivalent: "")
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

    @objc func openSettings(_ item: NSMenuItem) {
        guard let pane = item.representedObject as? String,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc func toggleAutolaunch() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: "autolaunch"), forKey: "autolaunch")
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

func adbPath() -> String? {
    let paths = ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]
    return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Opens the Quest app when the headset is plugged in (the idea comes from ALVR's wired mode).
func watchForQuest() {
    guard let adb = adbPath() else { return }
    func run(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adb)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    Thread.detachNewThread {
        var wasThere = false
        while true {
            let there = run(["get-state"])
            if there, !wasThere, UserDefaults.standard.bool(forKey: "autolaunch") {
                _ = run(["shell", "am", "start", "-n", "io.github.sayin131.displaybridge/.MainActivity"])
            }
            wasThere = there
            Thread.sleep(forTimeInterval: 3)
        }
    }
}

/// Keeps the USB tunnel to the Quest open, including after the cable is replugged.
func adbReverse(_ port: Int) {
    guard let adb = adbPath() else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adb)
    p.arguments = ["reverse", "tcp:\(port)", "tcp:\(port)"]
    try? p.run()
}

/// Asks for both permissions at launch without blocking, so the menu and the server always start.
func requestPermissions() {
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
}

switch command {
case "app":
    requestPermissions()
    startDiscovery()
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
    UsbLink.start()
    watchForQuest()
    Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in tunnels() }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let icon = NSApp.applicationIconImage.copy() as! NSImage
    icon.size = NSSize(width: 18, height: 18)
    item.button?.image = icon
    item.button?.toolTip = "DisplayBridge"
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
