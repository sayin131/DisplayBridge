package io.github.sayin131.displaybridge

import android.os.SystemClock
import android.view.MotionEvent
import android.view.View

/**
 * Sends raw touches; the Mac decides tap / drag / scroll / right-click.
 * x/y are normalised 0..65535 across the view. With 2+ fingers the midpoint is sent,
 * so scrolling follows the centre of the fingers.
 */
class TouchSender(private val send: (ByteArray) -> Unit) : View.OnTouchListener {
    private var lastMoveMs = 0L

    override fun onTouch(v: View, e: MotionEvent): Boolean {
        val action = when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> 0
            MotionEvent.ACTION_MOVE, MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> 1
            MotionEvent.ACTION_UP -> 2
            MotionEvent.ACTION_CANCEL -> 3
            else -> return true
        }
        if (e.actionMasked == MotionEvent.ACTION_MOVE) {
            val now = SystemClock.uptimeMillis()
            if (now - lastMoveMs < 8) return true // at most one move per 8 ms
            lastMoveMs = now
        }
        // Pointers still down after this event (a lifting finger no longer counts).
        val lifting = if (e.actionMasked == MotionEvent.ACTION_POINTER_UP) e.actionIndex else -1
        var sumX = 0f
        var sumY = 0f
        var count = 0
        for (i in 0 until e.pointerCount) {
            if (i == lifting) continue
            sumX += e.getX(i); sumY += e.getY(i); count++
        }
        if (count == 0) return true
        val x = norm(sumX / count, v.width)
        val y = norm(sumY / count, v.height)
        send(Protocol.touch(action, e.getPointerId(0), count, x, y))
        return true
    }

    private fun norm(p: Float, size: Int): Int =
        if (size <= 0) 0 else (p / size * 65535f).toInt().coerceIn(0, 65535)
}
