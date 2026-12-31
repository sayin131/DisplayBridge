import Foundation

/// Timestamped, line-buffered logging to stdout. Everything useful goes through here.
enum Log {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func setup() { setvbuf(stdout, nil, _IOLBF, 0) }

    static func info(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        print("\(formatter.string(from: Date())) \(message)")
    }

    static func error(_ message: String) { info("ERROR: \(message)") }
}
