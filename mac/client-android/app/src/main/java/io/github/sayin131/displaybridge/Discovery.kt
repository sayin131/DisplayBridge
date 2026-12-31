package io.github.sayin131.displaybridge

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

/** Finds computers on the local network and pairs with them, over UDP port 27180. */
object Discovery {
    private fun exchange(message: String, to: String, waitMs: Int, onReply: (String, String) -> Boolean) {
        runCatching {
            DatagramSocket().use { s ->
                s.broadcast = true
                val bytes = message.toByteArray()
                s.send(DatagramPacket(bytes, bytes.size, InetAddress.getByName(to), 27180))
                val end = System.currentTimeMillis() + waitMs
                while (System.currentTimeMillis() < end) {
                    s.soTimeout = (end - System.currentTimeMillis()).toInt().coerceAtLeast(1)
                    val p = DatagramPacket(ByteArray(256), 256)
                    s.receive(p)
                    if (onReply(String(p.data, 0, p.length), p.address.hostAddress ?: "")) break
                }
            }
        }
    }

    /** Name to IP address. Blocks for 1.5 s, so call it off the UI thread. */
    fun find(): Map<String, String> {
        val found = LinkedHashMap<String, String>()
        exchange("DB1 FIND", "255.255.255.255", 1500) { r, ip ->
            if (r.startsWith("DB1 HERE ")) found[r.removePrefix("DB1 HERE ").replace("|", "")] = ip
            false
        }
        return found
    }

    /** Asks the computer to show a one-time code. */
    fun request(ip: String) = exchange("DB1 PAIR", ip, 200) { _, _ -> true }

    /** Trades the one-time code for the key to save, or null if it was wrong. */
    fun confirm(ip: String, code: String): String? {
        var key: String? = null
        exchange("DB1 CODE $code", ip, 2000) { r, _ ->
            if (r.startsWith("DB1 OK ")) key = r.removePrefix("DB1 OK ")
            true
        }
        return key
    }
}
