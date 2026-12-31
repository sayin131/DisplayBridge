package io.github.sayin131.displaybridge

import android.app.Activity
import android.app.ActivityOptions
import android.app.AlertDialog
import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import android.content.Intent
import android.graphics.Rect
import android.view.View
import android.widget.PopupMenu
import android.widget.TextView
import android.widget.Toast
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.media.MediaCodecList
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import kotlin.math.min
import kotlin.math.roundToInt

/** One full-screen SurfaceView showing the Mac's virtual display. No other UI. */
class MainActivity : Activity(), SurfaceHolder.Callback {
    private val ui = Handler(Looper.getMainLooper())
    private lateinit var root: FrameLayout
    private lateinit var view: SurfaceView
    private lateinit var connection: Connection
    private lateinit var decoder: VideoDecoder
    private var started = false
    private var sentSize = 0 to 0
    private var streamSize = 0 to 0
    private var port = 0
    private lateinit var jpeg: ImageView

    private companion object {
        const val WINDOWS = 16
        val openPorts = mutableListOf<Int>()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setBackgroundDrawable(ColorDrawable(Color.BLACK))
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            preferredDisplayModeId = fastestMode()
        }
        window.setDecorFitsSystemWindows(false)

        root = FrameLayout(this)
        view = SurfaceView(this)
        root.addView(view, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        val jpeg = ImageView(this) // Windows frames; empty when on a Mac
        root.addView(jpeg, FrameLayout.LayoutParams(-1, -1))
        val menu = TextView(this).apply {
            text = "☰"
            textSize = 20f
            setTextColor(Color.WHITE)
            setBackgroundColor(0x66000000)
            setPadding(28, 4, 28, 4)
            setOnClickListener { showMenu(it) }
        }
        root.addView(menu, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        menu.alpha = 0f // invisible until the pointer is over it
        menu.minWidth = 200
        menu.gravity = Gravity.CENTER
        menu.setOnHoverListener { v, e ->
            v.alpha = if (e.actionMasked == MotionEvent.ACTION_HOVER_EXIT) 0f else 1f
            false
        }
        root.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, or, ob ->
            if (r - l != or - ol || b - t != ob - ot) scheduleResize()
        }
        setContentView(root)
        view.holder.addCallback(this)

        port = intent.getIntExtra("port", 0).takeIf { it != 0 } ?: freePort() ?: Protocol.DEFAULT_PORT
        openPorts.add(port)
        decoder = VideoDecoder { connection.send(Protocol.keyframeRequest()) }
        this.jpeg = jpeg
        connect()
        if (!prefs().contains("last")) showConnections()
        view.setOnTouchListener(TouchSender { connection.send(it) })
        Log.i(Protocol.TAG, "started, port $port")
    }

    /** (Re)connects using the remembered choice: blank means the USB cable. */
    private fun connect() {
        if (started) connection.stop()
        val saved = prefs().getString("last", "")!!.split("|")
        val host = saved.getOrNull(1) ?: "127.0.0.1"
        connection = Connection(port, host, saved.getOrNull(2) ?: "", decoder, ::screenInfo,
            { bmp -> ui.post { jpeg.setImageBitmap(bmp) } }) { w, h -> ui.post { onStreamSize(w, h) } }
        if (started) connection.start()
    }

    private fun prefs() = getSharedPreferences("devices", MODE_PRIVATE)
    private fun saved() = prefs().getStringSet("list", emptySet())!!.sorted()
    private fun use(entry: String) { prefs().edit().putString("last", entry).apply(); connect() }

    private fun showConnections() {
        val last = prefs().getString("last", "")
        val list = saved()
        val names = listOf("Wired (USB)" + if (last == "") "  ✓" else "") +
            list.map { val p = it.split("|"); "${p[0]} - ${p[1]}" + if (it == last) "  ✓" else "" } +
            listOf("Add computer (Wi-Fi)", "Forget all computers")
        AlertDialog.Builder(this).setTitle("Connect to").setItems(names.toTypedArray()) { _, i ->
            when {
                i == 0 -> use("")
                i <= list.size -> use(list[i - 1])
                i == list.size + 1 -> addComputer()
                else -> { prefs().edit().clear().apply(); use("") }
            }
        }.show()
    }

    private fun addComputer() {
        val fields = listOf("Name", "IP address", "Pairing code").map { EditText(this).apply { hint = it; isSingleLine = true } }
        fields[1].inputType = InputType.TYPE_CLASS_PHONE
        fields[2].inputType = InputType.TYPE_CLASS_NUMBER
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fields.forEach { addView(it) } }
        AlertDialog.Builder(this).setTitle("Add computer").setView(box)
            .setPositiveButton("Connect") { _, _ ->
                val (name, ip, key) = fields.map { it.text.toString().trim().replace("|", "") }
                if (ip.isNotEmpty()) {
                    val entry = "${name.ifEmpty { ip }}|$ip|$key"
                    val others = saved().filterNot { it.split("|")[1] == ip }
                    prefs().edit().putStringSet("list", (others + entry).toSet()).apply()
                    use(entry)
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun freePort() = (0 until WINDOWS).map { Protocol.DEFAULT_PORT + it }.firstOrNull { it !in openPorts }

    private fun showMenu(anchor: View) {
        PopupMenu(this, anchor).apply {
            menu.add("Reset window size").setOnMenuItemClickListener { resetSize(); true }
            menu.add("Connections").setOnMenuItemClickListener { showConnections(); true }
            menu.add("New window").setOnMenuItemClickListener {
                val free = freePort()
                if (free == null) Toast.makeText(this@MainActivity, "Maximum $WINDOWS windows", Toast.LENGTH_SHORT).show()
                else open(free, null)
                true
            }
        }.show()
    }

    private fun open(newPort: Int, options: ActivityOptions?) {
        val next = Intent(this, MainActivity::class.java).putExtra("port", newPort)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
        startActivity(next, options?.toBundle())
    }

    /** Android apps can't resize their own window, so reopen it at the starting size. */
    private fun resetSize() {
        if (started) connection.stop()
        started = false
        val d = resources.displayMetrics.density
        val (sw, sh) = streamSize // shape of the computer's screen, 16:9 until connected
        val height = if (sw > 0) 1280f * sh / sw else 720f
        val bounds = Rect(0, 0, (1280 * d).toInt(), (height * d).toInt())
        open(port, ActivityOptions.makeBasic().setLaunchBounds(bounds))
        finishAndRemoveTask()
    }

    override fun onResume() {
        super.onResume()
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        if (started) connection.stop()
        openPorts.remove(Integer.valueOf(port))
        decoder.setSurface(null)
    }

    // Surface lifecycle: decoder renders into it; connection survives surface loss.
    override fun surfaceCreated(holder: SurfaceHolder) {
        decoder.setSurface(holder.surface)
        if (!started) {
            started = true
            sentSize = currentSize()
            connection.start()
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = scheduleResize()

    override fun surfaceDestroyed(holder: SurfaceHolder) = decoder.setSurface(null)

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        scheduleResize()
    }

    /** Folding/rotating fires several events; send one RESIZE 300 ms after they settle. */
    private val resizeCheck = Runnable {
        val size = currentSize()
        if (size != sentSize) {
            sentSize = size
            val info = screenInfo()
            Log.i(Protocol.TAG, "RESIZE ${info.width}x${info.height}")
            connection.send(Protocol.resize(info.width, info.height, info.dpi))
        }
        layoutVideo()
    }

    private fun scheduleResize() {
        ui.removeCallbacks(resizeCheck)
        ui.postDelayed(resizeCheck, 900) // wait until dragging has stopped
    }

    private fun currentSize(): Pair<Int, Int> =
        if (root.width > 0 && root.height > 0) root.width to root.height
        else windowManager.currentWindowMetrics.bounds.let { it.width() to it.height() }

    private fun onStreamSize(w: Int, h: Int) {
        streamSize = w to h
        layoutVideo()
    }

    /** Fits the video into the window keeping its aspect ratio (letterbox during a resize). */
    private fun layoutVideo() {
        val (sw, sh) = streamSize
        val (ww, wh) = currentSize()
        if (sw == 0 || sh == 0) return
        val scale = min(ww.toFloat() / sw, wh.toFloat() / sh)
        val w = (sw * scale).roundToInt()
        val h = (sh * scale).roundToInt()
        val lp = view.layoutParams as FrameLayout.LayoutParams
        if (lp.width != w || lp.height != h) {
            view.layoutParams = FrameLayout.LayoutParams(w, h, Gravity.CENTER)
        }
    }

    private fun screenInfo(): ScreenInfo {
        val (ww, wh) = currentSize() // desktop follows the window, at 2x for sharp text
        val s = minOf(1.5f, 3840f / ww, 2160f / wh) // stream quality follows the window
        val w = (ww * s).toInt().coerceAtLeast(640) and 1.inv()
        val h = (wh * s).toInt().coerceAtLeast(360) and 1.inv()
        val dpi = 220
        val fps = (display?.refreshRate ?: 60f).roundToInt().coerceIn(1, 255)
        return ScreenInfo(w, h, dpi, fps, hardwareCodecs())
    }

    /** bit0 = H.264, bit1 = HEVC; hardware decoders only. */
    private fun hardwareCodecs(): Int {
        var mask = 0
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (info.isEncoder || !info.isHardwareAccelerated) continue
            for (type in info.supportedTypes) {
                if (type.equals("video/avc", true)) mask = mask or 1
                if (type.equals("video/hevc", true)) mask = mask or 2
            }
        }
        return mask
    }

    /** Highest refresh rate at the current resolution, to cut display latency. */
    private fun fastestMode(): Int {
        val d = display ?: return 0
        val current = d.mode
        return d.supportedModes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .maxByOrNull { it.refreshRate }?.modeId ?: 0
    }
}
