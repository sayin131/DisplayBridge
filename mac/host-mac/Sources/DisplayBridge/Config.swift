import Foundation

enum Codec: String { case auto, hevc, h264 }

/// All options and tuning constants. Defaults follow SPEC section 6.1.
struct Config {
    var port: UInt16 = 27183
    var bind = "127.0.0.1"
    var codec = Codec.auto
    var fps = 60
    var bitrateMbps = 20.0
    var hiDPI = true
    var scale = 2.0
    var input = true
    var name = "DisplayBridge Display"
    // `display` subcommand only
    var width = 0
    var height = 0
    var dpi = 0

    // Tuning constants (not CLI options)
    static let reconnectGraceSeconds = 10.0
    static let linkTimeoutSeconds = 3
    static let maxQueuedFrames = 3
    static let maxMessageBytes = 16 * 1024 * 1024
    static let longPressMs = 500
    static let tapSlopPoints = 10.0
    static let doubleTapMs = 300
    static let scrollGain = 1.0

    /// Parses `--key value` style options. Exits with a message on bad input.
    static func parse(_ args: [String]) -> Config {
        var c = Config()
        var i = 0
        func value() -> String {
            i += 1
            guard i < args.count else { fail("missing value for \(args[i - 1])") }
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "--port": c.port = need(UInt16(value()), "bad --port")
            case "--bind": c.bind = value()
            case "--codec": c.codec = need(Codec(rawValue: value()), "--codec must be auto, hevc or h264")
            case "--fps": c.fps = need(Int(value()), "bad --fps")
            case "--bitrate": c.bitrateMbps = need(Double(value()), "bad --bitrate")
            case "--hidpi": c.hiDPI = true
            case "--no-hidpi": c.hiDPI = false
            case "--scale": c.scale = need(Double(value()), "bad --scale")
            case "--no-input": c.input = false
            case "--name": c.name = value()
            case "--width": c.width = need(Int(value()), "bad --width")
            case "--height": c.height = need(Int(value()), "bad --height")
            case "--dpi": c.dpi = need(Int(value()), "bad --dpi")
            case "--wifi", "--i-understand":
                fail("Wi-Fi mode (Milestone 7) is not built; USB only")
            default: fail("unknown option \(args[i])")
            }
            i += 1
        }
        if c.bind != "127.0.0.1" { fail("--bind other than 127.0.0.1 requires --wifi (not built)") }
        if !(1...120).contains(c.fps) { fail("--fps must be 1...120") }
        if c.scale < 1 || c.scale > 3 { fail("--scale must be 1.0...3.0") }
        return c
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("displaybridge: \(message)\n".data(using: .utf8)!)
    exit(2)
}

func need<T>(_ value: T?, _ message: String) -> T {
    guard let value else { fail(message) }
    return value
}
