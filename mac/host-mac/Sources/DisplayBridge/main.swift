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

/// Rebuilds the screen list each time the menu opens.
final class ScreenMenu: NSObject, NSMenuDelegate {
    let session: Session
    init(_ session: Session) { self.session = session }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = UserDefaults.standard.integer(forKey: "screen")
        func add(_ title: String, _ id: Int) {
            let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = id
            item.state = id == current ? .on : .off
            menu.addItem(item)
        }
        add("New extended display", 0)
        for screen in NSScreen.screens {
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  n.uint32Value != session.virtualID else { continue }
            add("Mirror \(screen.localizedName)", n.intValue)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DisplayBridge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func pick(_ item: NSMenuItem) { session.select(CGDirectDisplayID(item.tag)) }
}

/// Keeps the USB tunnel to the Quest open, including after the cable is replugged.
func adbReverse() {
    let paths = ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]
    guard let adb = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adb)
    p.arguments = ["reverse", "tcp:27183", "tcp:27183"]
    try? p.run()
}

switch command {
case "app":
    let session = Session(config: Config.parse([]))
    do { try session.start() } catch { fail("\(error)") }
    _ = CGRequestScreenCaptureAccess()
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    adbReverse()
    Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in adbReverse() }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.title = "DisplayBridge"
    let menu = NSMenu()
    let screens = ScreenMenu(session)
    menu.delegate = screens
    item.menu = menu
    _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        session.shutdown()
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
