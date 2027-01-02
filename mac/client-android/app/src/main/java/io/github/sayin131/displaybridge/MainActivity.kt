package io.github.sayin131.displaybridge

import android.app.Activity
import android.app.ActivityOptions
import android.app.AlertDialog
import android.text.InputType
import android.widget.EditText
import android.content.Intent
import android.graphics.Rect
import android.view.View
import android.graphics.drawable.GradientDrawable
import android.view.ViewGroup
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
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.ImageView
import kotlin.math.max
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
    private var pending = false // new window: wait until a computer is picked
    private var sentSize = 0 to 0
    private var streamSize = 0 to 0
    private var port = 0
    private var current = "" // this window's computer; blank means USB
    private lateinit var jpeg: ImageView
    private lateinit var status: TextView
    private var sound = 0
    private var fit = 0 // 0 stretch, 1 crop to fill, 2 keep shape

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
        status = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 16f
            gravity = Gravity.CENTER
            text = "Point at the top centre, then ☰ → Connections"
        }
        root.addView(status, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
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
        UsbLink.start(this)
        view.holder.addCallback(this)

        port = intent.getIntExtra("port", 0).takeIf { it != 0 } ?: freePort() ?: Protocol.DEFAULT_PORT
        openPorts.add(port)
        current = intent.getStringExtra("conn") ?: prefs().getString("last", "")!!
        fit = prefs().getInt("fit", 0)
        decoder = VideoDecoder { connection.send(Protocol.keyframeRequest()) }
        this.jpeg = jpeg
        pending = intent.getBooleanExtra("choose", false) || !prefs().contains("last")
        connect()
        refreshAddress()
        if (pending) showConnections()
        view.setOnTouchListener(TouchSender { connection.send(it) })
        Log.i(Protocol.TAG, "started, port $port")
    }

    /** (Re)connects using the remembered choice: blank means the USB cable. */
    private fun connect() {
        if (started) connection.stop()
        val saved = current.split("|")
        val host = saved.getOrNull(1) ?: "127.0.0.1"
        connection = Connection(port, host, saved.getOrNull(2) ?: "", decoder, ::screenInfo,
            { message -> ui.post { status.text = message; status.visibility = View.VISIBLE } },
            { bmp -> ui.post { jpeg.setImageBitmap(bmp) } }) { w, h -> ui.post { onStreamSize(w, h) } }
        connection.sound = sound
        applyPicture()
        if (started && !pending) connection.start()
    }

    private val qualities = listOf("Low" to 8, "Balanced" to 20, "High" to 40)

    private fun applyPicture() = connection.configure(
        qualities[prefs().getInt("quality", 1)].second, prefs().getInt("fps", 60), prefs().getBoolean("adaptive", true))

    private fun change(edit: android.content.SharedPreferences.Editor.() -> Unit) {
        prefs().edit().apply(edit).apply()
        applyPicture()
        openPanel(false)
    }

    private fun prefs() = getSharedPreferences("devices", MODE_PRIVATE)
    private fun saved() = prefs().getStringSet("list", emptySet())!!.sorted()
    private fun use(entry: String) { pending = false; hideBarOnly(); current = entry; prefs().edit().putString("last", entry).apply(); connect() }

    private fun showConnections() {
        openPanel(computers = true).card("Searching…", "Looking for computers on your network") {}
        Thread {
            val found = Discovery.find()
            ui.post { if (!isFinishing && !isDestroyed && bar != null) listConnections(found) }
        }.start()
    }

    private fun listConnections(found: Map<String, String>) {
        val list = openPanel(computers = true)
        val saved = saved()
        fun mark(entry: String) = if (entry == current) "  ✓" else ""
        list.card("Wired (USB)" + mark(""), "Type-C cable") { use("") }
        saved.forEach { entry ->
            val (name, ip, key) = entry.split("|")
            list.card(name + mark(entry), if (name in found) "Online · Wi-Fi" else "Not found") {
                save(name, found[name] ?: ip, key)
            }
            val cable = "$name|usbnet|$key"
            list.card("$name by cable" + mark(cable), "USB-C without ADB · Mac only, experimental") { use(cable) }
        }
        found.filterKeys { name -> saved.none { it.split("|")[0] == name } }.forEach { (name, ip) ->
            list.card(name, "New · tap to pair") { hideBarOnly(); pair(name, ip) }
        }
        list.card("Search again", "Both devices on the same network") { showConnections() }
        list.card("Forget all computers", "Removes saved pairings") { prefs().edit().clear().apply(); use("") }
    }

    private fun hideBarOnly() {
        bar?.let { (it.parent as ViewGroup).removeView(it) }
        bar = null
    }

    private fun save(name: String, ip: String, key: String) {
        val entry = "$name|$ip|$key"
        val others = saved().filterNot { it.split("|")[0] == name }
        prefs().edit().putStringSet("list", (others + entry).toSet()).apply()
        use(entry)
    }

    private fun pair(name: String, ip: String) {
        Thread { Discovery.request(ip) }.start()
        val field = EditText(this).apply { hint = "Code shown on $name"; inputType = InputType.TYPE_CLASS_NUMBER }
        AlertDialog.Builder(this).setTitle("Enter the one-time code").setView(field)
            .setPositiveButton("Connect") { _, _ ->
                val code = field.text.toString().trim()
                Thread {
                    val key = Discovery.confirm(ip, code)
                    ui.post {
                        if (key != null) save(name, ip, key)
                        else Toast.makeText(this, "Wrong or expired code", Toast.LENGTH_LONG).show()
                    }
                }.start()
            }.setNegativeButton("Cancel", null).show()
    }

    /** A saved computer may have a new IP address since last time. */
    private fun refreshAddress() {
        val last = current
        if (last == "" || last.split("|")[1] == "usbnet") return
        Thread {
            val (name, ip, key) = last.split("|")
            val now = Discovery.find()[name]
            if (now != null && now != ip) ui.post { if (!isDestroyed && current == last) save(name, now, key) }
        }.start()
    }

    private fun freePort() = (0 until WINDOWS).map { Protocol.DEFAULT_PORT + it }.firstOrNull { it !in openPorts }

    private var bar: View? = null
    private var statsView: TextView? = null
    private val statsTick: Runnable = Runnable {
        statsView?.text = connection.stats
        ui.postDelayed(statsTick, 1000)
    }

    private fun pill(label: String, action: (TextView) -> Unit) = TextView(this).apply {
        text = label
        textSize = 15f
        setTextColor(Color.WHITE)
        gravity = Gravity.CENTER
        setPadding(32, 20, 32, 20)
        val shape = GradientDrawable().apply { cornerRadius = 40f; setColor(0xE61B2454.toInt()) }
        background = shape
        setOnHoverListener { _, e ->
            shape.setColor((if (e.actionMasked == MotionEvent.ACTION_HOVER_EXIT) 0xE61B2454 else 0xFF4668DC).toInt())
            false
        }
        setOnClickListener { action(this) }
    }

    private fun hideBar() {
        bar?.let { (it.parent as ViewGroup).removeView(it) }
        bar = null
        if (pending) use(current) // closed without choosing: keep the last connection
    }

    private fun showMenu(anchor: View) {
        if (bar != null) hideBar() else openPanel(computers = false)
    }

    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

    private fun LinearLayout.card(title: String, detail: String, action: () -> Unit) {
        val view = pill("$title\n$detail") { action() }.apply { gravity = Gravity.START }
        addView(view, LinearLayout.LayoutParams(-1, -2).apply { topMargin = 14 })
    }

    /** The dashboard: header, two tabs and a list of large cards. Returns the list. */
    private fun openPanel(computers: Boolean): LinearLayout {
        bar?.let { (it.parent as ViewGroup).removeView(it) }
        val page = column().apply { setPadding(48, 96, 48, 48) }
        page.addView(TextView(this).apply {
            text = "DisplayBridge"
            textSize = 26f
            setTextColor(Color.WHITE)
        })
        page.addView(TextView(this).apply {
            text = connection.stats
            setTextColor(0xFF40E0D0.toInt())
        })
        val tabs = LinearLayout(this)
        listOf(
            pill((if (computers) "● " else "") + "Computers") { showConnections() },
            pill((if (computers) "" else "● ") + "Controls") { openPanel(computers = false) },
            pill("Close") { hideBar() },
        ).forEach { tabs.addView(it, LinearLayout.LayoutParams(-2, -2).apply { setMargins(0, 20, 16, 6) }) }
        page.addView(tabs)
        val list = column()
        page.addView(list)
        if (!computers) {
            val sounds = listOf("Computer only", "Quest only", "Quest and computer")
            list.card("Sound", sounds[sound]) { sound = (sound + 1) % 3; connection.chooseSound(sound); openPanel(false) }
            list.card("New window", "Show another screen or computer") {
                hideBar()
                val free = freePort()
                if (free == null) Toast.makeText(this, "Maximum $WINDOWS windows", Toast.LENGTH_SHORT).show()
                else open(free, null)
            }
            val fits = listOf("Stretch to fill", "Crop to fill", "Keep shape (may show bars)")
            list.card("Screen fit", fits[fit]) {
                fit = (fit + 1) % 3
                prefs().edit().putInt("fit", fit).apply()
                layoutVideo()
                openPanel(false)
            }
            val quality = prefs().getInt("quality", 1)
            list.card("Quality", "${qualities[quality].first} · up to ${qualities[quality].second} Mbit/s") {
                change { putInt("quality", (quality + 1) % 3) }
            }
            val rate = prefs().getInt("fps", 60)
            list.card("Frame rate", "$rate fps") {
                change { putInt("fps", when (rate) { 60 -> 72; 72 -> 90; else -> 60 }) }
            }
            val adaptive = prefs().getBoolean("adaptive", true)
            list.card("Adaptive bitrate", if (adaptive) "On · lowers quality instead of lagging" else "Off") {
                change { putBoolean("adaptive", !adaptive) }
            }
            list.card("Reset size", "Reopen at the starting size") { hideBar(); resetSize() }
            list.card("Statistics", if (statsView == null) "Off" else "On") { toggleStats(); openPanel(false) }
        }
        val scroller = ScrollView(this).apply {
            setBackgroundColor(0xF20D1224.toInt())
            isClickable = true // keeps clicks from reaching the computer
            addView(page)
        }
        val root = window.decorView as ViewGroup
        root.addView(scroller, FrameLayout.LayoutParams(-1, -1))
        bar = scroller
        return list
    }

    private fun toggleStats() {
        val old = statsView
        if (old != null) {
            ui.removeCallbacks(statsTick)
            (old.parent as ViewGroup).removeView(old)
            statsView = null
            return
        }
        val view = pill(connection.stats) { toggleStats() }
        (window.decorView as ViewGroup).addView(view, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.START))
        statsView = view
        ui.post(statsTick)
    }

    /** Thumbstick scrolls the computer under the pointer. */
    override fun dispatchGenericMotionEvent(e: MotionEvent): Boolean {
        val v = e.getAxisValue(MotionEvent.AXIS_VSCROLL)
        if (bar != null || e.actionMasked != MotionEvent.ACTION_SCROLL || v == 0f) return super.dispatchGenericMotionEvent(e)
        val x = ((e.x - view.left) / view.width).coerceIn(0f, 1f) // position on the picture
        val y = ((e.y - view.top) / view.height).coerceIn(0f, 1f)
        connection.scroll(x, y, if (v > 0) 1 else -1)
        return true
    }

    private fun open(newPort: Int, options: ActivityOptions?, choose: Boolean = false) {
        val next = Intent(this, MainActivity::class.java).putExtra("port", newPort)
            .putExtra("conn", current).putExtra("choose", choose)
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
            if (!pending) connection.start()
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
        status.visibility = View.GONE
        layoutVideo()
    }

    /** Fits the video into the window keeping its aspect ratio (letterbox during a resize). */
    private fun layoutVideo() {
        val (sw, sh) = streamSize
        val (ww, wh) = currentSize()
        if (sw == 0 || sh == 0) return
        val sx = ww.toFloat() / sw
        val sy = wh.toFloat() / sh
        val scale = if (fit == 1) max(sx, sy) else min(sx, sy)
        val w = if (fit == 0) ww else (sw * scale).roundToInt()
        val h = if (fit == 0) wh else (sh * scale).roundToInt()
        jpeg.scaleType = listOf(ImageView.ScaleType.FIT_XY, ImageView.ScaleType.CENTER_CROP, ImageView.ScaleType.FIT_CENTER)[fit]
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
