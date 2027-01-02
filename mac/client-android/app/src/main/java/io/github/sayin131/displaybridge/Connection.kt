package io.github.sayin131.displaybridge

import android.graphics.Bitmap
import android.media.AudioFormat
import android.media.AudioTrack
import android.graphics.BitmapFactory
import android.util.Base64
import org.json.JSONObject
import android.os.SystemClock
import android.util.Log
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min

/** What the phone tells the Mac in HELLO. Read fresh on every connect. */
class ScreenInfo(val width: Int, val height: Int, val dpi: Int, val maxFps: Int, val codecMask: Int)

/**
 * Socket to the Mac at 127.0.0.1:port (adb reverse carries it over USB). Reconnects every 1 s.
 * Reader thread parses messages; one writer thread sends everything outgoing.
 */
class Connection(
    private val port: Int,
    private val host: String, // 127.0.0.1 is the USB cable
    private val code: String,
    private val decoder: VideoDecoder,
    private val screenInfo: () -> ScreenInfo,
    private val onStatus: (String) -> Unit,
    private val onJpeg: (Bitmap?) -> Unit,
    private val onStreamSize: (Int, Int) -> Unit,
) {
    @Volatile private var windows = false
    @Volatile var sound = 0 // 0 computer, 1 Quest, 2 both
    private var speaker: AudioTrack? = null

    private fun soundMessage() = byteArrayOf(7, 0, 0, 0, 1, sound.toByte())
    @Volatile var stats = "Not connected"

    // Picture settings: the computer is told a bitrate and a frame rate (message type 9)
    @Volatile private var maxMbit = 20
    @Volatile private var mbit = 20
    @Volatile private var fps = 60
    @Volatile private var adaptive = true
    private var bestRtt = 1000.0
    private var slow = 0
    private var fast = 0
    private var changedAt = 0L

    private fun settingsMessage() = byteArrayOf(9, 0, 0, 0, 2, mbit.toByte(), fps.toByte())

    fun configure(maxMbit: Int, fps: Int, adaptive: Boolean) {
        this.maxMbit = maxMbit
        this.mbit = maxMbit
        this.fps = fps
        this.adaptive = adaptive
        send(settingsMessage())
    }

    /** Lowers the bitrate when replies queue up behind video, and raises it again slowly. */
    private fun adapt(rtt: Double) {
        bestRtt = min(bestRtt, rtt)
        if (!adaptive) return
        slow = if (rtt > bestRtt + 60) slow + 1 else 0
        fast = if (rtt < bestRtt + 25) fast + 1 else 0
        val now = SystemClock.elapsedRealtime()
        if (now - changedAt < 5000) return // each change costs Windows a short restart
        val next = when {
            slow >= 2 -> max(3, mbit * 7 / 10)
            fast >= 10 -> min(maxMbit, mbit + max(1, mbit / 5))
            else -> return
        }
        slow = 0
        fast = 0
        if (next == mbit) return
        mbit = next
        changedAt = now
        send(settingsMessage())
    }
    fun scroll(x: Float, y: Float, steps: Int) {
        val px = (x.coerceIn(0f, 1f) * 65535).toInt()
        val py = (y.coerceIn(0f, 1f) * 65535).toInt()
        send(byteArrayOf(8, 0, 0, 0, 5, (px shr 8).toByte(), px.toByte(), (py shr 8).toByte(), py.toByte(), steps.toByte()))
    }

    fun chooseSound(mode: Int) { sound = mode; send(soundMessage()) }

    private fun play(pcm: ByteArray) {
        val track = speaker ?: AudioTrack.Builder()
            .setAudioFormat(AudioFormat.Builder().setSampleRate(48000).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
            .setBufferSizeInBytes(48000 * 4 / 10) // 100 ms
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .build().also { it.play(); speaker = it }
        track.write(pcm, 0, pcm.size, AudioTrack.WRITE_NON_BLOCKING) // never stall the video
    }
    @Volatile private var running = true
    @Volatile private var socket: Socket? = null
    @Volatile private var out: OutputStream? = null
    private val writer = Executors.newSingleThreadScheduledExecutor()
    private val reader = Thread(::readLoop, "reader")

    fun start() {
        reader.start()
        writer.scheduleWithFixedDelay({
            if (out != null && !windows) write(Protocol.ping(SystemClock.elapsedRealtimeNanos() / 1000))
        }, 1, 1, TimeUnit.SECONDS)
    }

    fun stop() {
        running = false
        closeSocket()
        writer.shutdownNow()
    }

    fun send(message: ByteArray) {
        if (out == null || !running) return
        if (windows) { runCatching { writer.execute { translate(message) } }; return }
        runCatching { writer.execute { write(message) } } // rejected only while shutting down
    }

    private fun write(message: ByteArray) {
        val o = out ?: return
        try {
            o.write(message)
            o.flush()
        } catch (e: IOException) {
            Log.w(Protocol.TAG, "write failed: ${e.message}")
            closeSocket()
        }
    }

    private fun closeSocket() {
        out = null
        runCatching { socket?.close() }
    }

    private fun readLoop() {
        var waitingLogged = false
        var tryWindows = false
        while (running) {
            try {
                val cable = host == "usbnet"
                val s = if (cable) UsbLink.connect(port) else Socket()
                s.tcpNoDelay = true
                val wired = host == "127.0.0.1"
                windows = wired && tryWindows
                tryWindows = !tryWindows // alternate Mac and Windows until one answers
                if (!cable) s.connect(InetSocketAddress(host, if (windows) 7878 else port), 2000)
                s.soTimeout = if (windows) 10000 else 3000 // nothing from the Mac for 3 s → link is dead
                socket = s
                val input = DataInputStream(BufferedInputStream(s.getInputStream(), 1 shl 16))
                val stream = s.getOutputStream()
                if (!wired) { // pairing code goes first, before any ping can be sent
                    val key = code.toByteArray()
                    stream.write(java.nio.ByteBuffer.allocate(5 + key.size).put(6.toByte()).putInt(key.size).put(key).array())
                }
                out = stream
                if (windows) windowsSession(input) else {
                val info = screenInfo()
                mbit = maxMbit
                bestRtt = 1000.0
                send(settingsMessage()) // before HELLO, so the first stream uses it
                send(Protocol.hello(info.width, info.height, info.dpi, info.maxFps, info.codecMask))
                Log.i(Protocol.TAG, "connected; HELLO ${info.width}x${info.height} ${info.dpi}dpi ${info.maxFps}fps codecs=${info.codecMask}")
                if (sound != 0) send(soundMessage())
                waitingLogged = false
                handleMessages(input)
                }
            } catch (e: IOException) {
                if (!windows && running) {
                    val link = when (host) { "127.0.0.1" -> "USB"; "usbnet" -> "cable without ADB"; else -> "Wi-Fi $host" }
                    onStatus("Waiting for the computer ($link, port $port)\n${e.message ?: "connection closed"}")
                }
                if (!waitingLogged) Log.i(Protocol.TAG, "waiting for host (${e.message ?: e.javaClass.simpleName})")
                waitingLogged = true
            } finally {
                closeSocket()
                decoder.reset()
                speaker?.release()
                speaker = null
                onJpeg(null)
            }
            if (running) SystemClock.sleep(1000)
        }
    }

    /** Turns the app's Mac-format touch and resize messages into DDisplay JSON. */
    private fun translate(m: ByteArray) {
        val b = java.nio.ByteBuffer.wrap(m)
        when (m[0].toInt()) {
            Protocol.RESIZE -> sendJson("start-stream")
            Protocol.TOUCH -> sendJson("touch") {
                put("eventType", arrayOf("down", "move", "up", "cancel")[m[5].toInt()])
                put("normalizedX", (b.getShort(8).toInt() and 0xFFFF) / 65535.0)
                put("normalizedY", (b.getShort(10).toInt() and 0xFFFF) / 65535.0)
            }
        }
    }

    private fun sendJson(type: String, extra: JSONObject.() -> Unit = {}) {
        val info = screenInfo()
        val body = JSONObject().put("type", type).put("protocolVersion", 1)
            .put("deviceModel", "Meta Quest")
            .put("screenWidthPx", info.width).put("screenHeightPx", info.height)
            .put("densityDpi", info.dpi)
            .apply(extra).toString().toByteArray()
        write(java.nio.ByteBuffer.allocate(5 + body.size).putInt(body.size).put(1.toByte()).put(body).array())
    }

    /** DDisplay (Windows): [u32 length][u8 tag][payload]; frames are base64 JPEG inside JSON. */
    private fun windowsSession(input: DataInputStream) {
        sendJson("hello")
        while (running) {
            val length = input.readInt()
            if (length < 0 || length > Protocol.MAX_MESSAGE) throw IOException("bad length $length")
            val tag = input.readUnsignedByte()
            val payload = ByteArray(length)
            input.readFully(payload)
            if (tag != 1) continue
            val msg = runCatching { JSONObject(String(payload)) }.getOrNull() ?: continue
            when (msg.optString("type")) {
                "hello-ack" -> sendJson("start-stream")
                "screenshot" -> {
                    val bytes = Base64.decode(msg.optString("imageBase64"), Base64.DEFAULT)
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.let(onJpeg)
                }
                "bye", "stop-stream" -> throw IOException("host stopped")
            }
        }
    }

    private fun handleMessages(input: DataInputStream) {
        var frames = 0
        var bytes = 0L
        var rtt = 0.0
        var statsStart = SystemClock.elapsedRealtime()
        while (running) {
            val type = input.readUnsignedByte()
            val length = input.readInt()
            if (length < 0 || length > Protocol.MAX_MESSAGE) throw IOException("bad message length $length")
            val payload = ByteArray(length)
            input.readFully(payload)
            when (type) {
                Protocol.CONFIG -> {
                    val b = java.nio.ByteBuffer.wrap(payload)
                    val codec = b.get().toInt()
                    val w = b.short.toInt() and 0xFFFF
                    val h = b.short.toInt() and 0xFFFF
                    val cfg = StreamConfig(codec, w, h, payload.copyOfRange(5, payload.size))
                    Log.i(Protocol.TAG, "CONFIG ${cfg.mime} ${w}x$h")
                    onStreamSize(w, h)
                    decoder.configure(cfg)
                }
                Protocol.FRAME -> {
                    val key = payload[0].toInt() and 1 == 1
                    val pts = java.nio.ByteBuffer.wrap(payload, 1, 8).long
                    decoder.submit(payload.copyOfRange(9, payload.size), pts, key)
                    frames++
                    bytes += length
                    val now = SystemClock.elapsedRealtime()
                    if (now - statsStart >= 1000) {
                        val seconds = (now - statsStart) / 1000.0
                        stats = "%.0f fps  ·  %.1f Mbit/s  ·  %.0f ms round trip  ·  limit %d Mbit/s".format(frames / seconds, bytes * 8 / seconds / 1e6, rtt, mbit)
                        frames = 0
                        bytes = 0
                        statsStart = now
                    }
                }
                0x87 -> if (sound != 0) play(payload)
                Protocol.PONG -> {
                    val sent = java.nio.ByteBuffer.wrap(payload).long
                    val rttMs = (SystemClock.elapsedRealtimeNanos() / 1000 - sent) / 1000.0
                    rtt = rttMs
                    adapt(rttMs)
                    Log.d(Protocol.TAG, "rtt ${"%.2f".format(rttMs)} ms")
                }
                Protocol.BYE -> throw IOException("host said BYE")
                else -> throw IOException("unknown message type $type")
            }
        }
    }
}
