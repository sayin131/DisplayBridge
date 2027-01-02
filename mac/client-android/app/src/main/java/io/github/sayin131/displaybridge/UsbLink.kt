package io.github.sayin131.displaybridge

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket

/** The headset's own network over the USB cable: no ADB or Developer Mode needed to connect. */
object UsbLink {
    @Volatile private var network: Network? = null
    private var manager: ConnectivityManager? = null

    fun start(context: Context) {
        if (manager != null) return
        val cm = context.applicationContext.getSystemService(ConnectivityManager::class.java)
        manager = cm
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_USB)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_TRUSTED)
            .build()
        runCatching {
            cm.requestNetwork(request, object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(n: Network) { network = n }
                override fun onLost(n: Network) { network = null }
            })
        }
    }

    /** Finds the Mac on the cable and returns a connected socket. */
    fun connect(port: Int): Socket = try {
        open(port)
    } catch (e: java.net.SocketTimeoutException) {
        throw IOException("no reply from the computer over the cable. Is DisplayBridge open on it?")
    } catch (e: RuntimeException) { // an interface that vanished mid-way must not crash the app
        throw IOException("USB network unavailable: ${e.message}")
    }

    private fun open(port: Int): Socket {
        val net = network ?: throw IOException("the headset has not made a USB network yet")
        val name = manager?.getLinkProperties(net)?.interfaceName ?: throw IOException("no USB interface")
        val everyone = Inet6Address.getByAddress(null, InetAddress.getByName("ff02::1").address, NetworkInterface.getByName(name))
        val peer = DatagramSocket(InetSocketAddress("::", 0)).use { udp ->
            net.bindSocket(udp)
            udp.soTimeout = 1500
            udp.send(DatagramPacket("DB?".toByteArray(), 3, everyone, 27200))
            val reply = DatagramPacket(ByteArray(16), 16)
            udp.receive(reply) // times out if no Mac answers
            reply.address
        }
        return net.socketFactory.createSocket().apply { connect(InetSocketAddress(peer, port + 17), 3000) }
    }
}
