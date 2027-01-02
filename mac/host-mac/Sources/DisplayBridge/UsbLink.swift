import Foundation
import SystemConfiguration

/// Serves the Quest's own USB network (IPv6 link-local), then relays to the loopback server.
enum UsbLink {
    static func start() {
        let udp = listen(SOCK_DGRAM, 27200)
        Thread.detachNewThread {
            var peer = sockaddr_in6()
            var buf = [UInt8](repeating: 0, count: 16)
            while udp >= 0 {
                var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
                let n = withUnsafeMutablePointer(to: &peer) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(udp, &buf, 16, 0, $0, &len) }
                }
                guard n == 3, fromCable(peer) else { continue }
                _ = withUnsafePointer(to: &peer) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(udp, "DB!", 3, 0, $0, len) }
                }
            }
        }
        for slot in 0..<16 {
            let server = listen(SOCK_STREAM, 27200 + slot)
            guard server >= 0 else { continue }
            Thread.detachNewThread {
                while true {
                    var peer = sockaddr_in6()
                    var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
                    let client = withUnsafeMutablePointer(to: &peer) { p in
                        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(server, $0, &len) }
                    }
                    if client >= 0 { relay(client, peer, 27183 + slot) }
                }
            }
        }
    }

    /// Link-local only, and never over Wi-Fi or AirDrop's interfaces.
    private static func fromCable(_ a: sockaddr_in6) -> Bool {
        var buf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard a.sin6_addr.__u6_addr.__u6_addr8.0 == 0xfe, if_indextoname(a.sin6_scope_id, &buf) != nil else { return false }
        let name = String(cString: buf)
        if name.hasPrefix("awdl") || name.hasPrefix("llw") { return false }
        let all = SCNetworkInterfaceCopyAll() as! [SCNetworkInterface]
        return !all.contains {
            SCNetworkInterfaceGetBSDName($0) as String? == name
                && SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211
        }
    }

    private static func listen(_ type: Int32, _ port: Int) -> Int32 {
        let fd = socket(AF_INET6, type, 0)
        var on: Int32 = 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(port).bigEndian
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if bound != 0 || (type == SOCK_STREAM && Darwin.listen(fd, 4) != 0) { close(fd); return -1 }
        return fd
    }

    /// The Quest must send the saved pairing key; only then is it connected to the local server.
    private static func relay(_ client: Int32, _ peer: sockaddr_in6, _ port: Int) {
        var on: Int32 = 1
        var wait = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var hello = [UInt8](repeating: 0, count: 13)
        let expected: [UInt8] = [6, 0, 0, 0, 8] + Array(Server.pairCode.utf8)
        guard fromCable(peer), recv(client, &hello, 13, MSG_WAITALL) == 13, hello == expected else {
            sleep(1)
            close(client)
            return
        }
        let local = socket(AF_INET, SOCK_STREAM, 0)
        setsockopt(local, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(local, IPPROTO_TCP, TCP_NODELAY, &on, 4) // send touches and frames at once
        setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &on, 4)
        var forever = timeval(tv_sec: 0, tv_usec: 0) // the 3 s limit was only for the key
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &forever, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(local, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { close(client); close(local); return }
        let group = DispatchGroup()
        for (from, to) in [(client, local), (local, client)] {
            group.enter()
            Thread.detachNewThread {
                var buf = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = recv(from, &buf, buf.count, 0)
                    if n <= 0 { break }
                    var done = 0
                    while done < n {
                        let sent = buf.withUnsafeBytes { send(to, $0.baseAddress! + done, n - done, 0) }
                        if sent <= 0 { break }
                        done += sent
                    }
                    if done < n { break }
                }
                shutdown(client, SHUT_RDWR)
                shutdown(local, SHUT_RDWR)
                group.leave()
            }
        }
        group.notify(queue: .global()) { close(client); close(local) }
    }
}
