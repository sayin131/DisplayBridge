import AppKit
import Darwin

/// Answers the Quest's network search and pairing requests (UDP 27180) while Wi-Fi is allowed.
func startDiscovery() {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = UInt16(27180).bigEndian
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard fd >= 0, bound == 0 else { Log.error("discovery unavailable: errno \(errno)"); return }
    Thread.detachNewThread {
        var code = "", tries = 0
        var expires = Date.distantPast, blockedUntil = Date.distantPast
        var buf = [UInt8](repeating: 0, count: 256)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0, UserDefaults.standard.bool(forKey: "wifi") else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            func reply(_ s: String) {
                let out = Array(s.utf8)
                _ = withUnsafePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, out, out.count, 0, $0, len) }
                }
            }
            if text == "DB1 FIND" {
                reply("DB1 HERE " + (Host.current().localizedName ?? "Mac"))
            } else if text == "DB1 PAIR", Date() > expires, Date() > blockedUntil {
                code = String(Int.random(in: 100_000...999_999))
                tries = 0
                expires = Date() + 120
                let shown = code
                RunLoop.main.perform {
                    let alert = NSAlert()
                    alert.messageText = "Pairing code: \(shown)"
                    alert.informativeText = "Type it on the Quest. It works once, for 2 minutes."
                    alert.addButton(withTitle: "Close")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            } else if text.hasPrefix("DB1 CODE ") {
                if Date() < expires && text == "DB1 CODE " + code {
                    reply("DB1 OK " + Server.pairCode)
                    expires = .distantPast
                } else {
                    tries += 1
                    if tries >= 3 { expires = .distantPast; blockedUntil = Date() + 60 }
                    reply("DB1 NO")
                }
            }
        }
    }
}
