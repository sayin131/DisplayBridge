package io.github.sayin131.displaybridge

import java.nio.ByteBuffer

/** Wire protocol v1 (SPEC section 5): [u8 type][u32 length][payload], big-endian. */
object Protocol {
    const val VERSION = 1
    const val DEFAULT_PORT = 27183
    const val MAX_MESSAGE = 16 * 1024 * 1024
    const val TAG = "DisplayBridge"

    // phone → Mac
    const val HELLO = 0x01
    const val RESIZE = 0x02
    const val TOUCH = 0x03
    const val KEYFRAME_REQUEST = 0x04
    const val PING = 0x05

    // Mac → phone
    const val CONFIG = 0x81
    const val FRAME = 0x82
    const val PONG = 0x85
    const val BYE = 0x86

    const val CODEC_H264 = 1
    const val CODEC_HEVC = 2

    private fun message(type: Int, payloadSize: Int, fill: (ByteBuffer) -> Unit): ByteArray {
        val b = ByteBuffer.allocate(5 + payloadSize) // ByteBuffer is big-endian by default
        b.put(type.toByte()).putInt(payloadSize)
        fill(b)
        return b.array()
    }

    fun hello(width: Int, height: Int, dpi: Int, maxFps: Int, codecMask: Int) = message(HELLO, 10) {
        it.putShort(VERSION.toShort()).putShort(width.toShort()).putShort(height.toShort()).putShort(dpi.toShort())
        it.put(maxFps.toByte()).put(codecMask.toByte())
    }

    fun resize(width: Int, height: Int, dpi: Int) = message(RESIZE, 6) {
        it.putShort(width.toShort()).putShort(height.toShort()).putShort(dpi.toShort())
    }

    fun touch(action: Int, pointerId: Int, pointerCount: Int, x: Int, y: Int) = message(TOUCH, 7) {
        it.put(action.toByte()).put(pointerId.toByte()).put(pointerCount.toByte())
        it.putShort(x.toShort()).putShort(y.toShort())
    }

    fun keyframeRequest() = message(KEYFRAME_REQUEST, 0) {}

    fun ping(monotonicMicros: Long) = message(PING, 8) { it.putLong(monotonicMicros) }
}

/** CONFIG payload: codec, stream size, Annex B parameter sets. */
class StreamConfig(val codec: Int, val width: Int, val height: Int, val parameterSets: ByteArray) {
    val mime get() = if (codec == Protocol.CODEC_HEVC) "video/hevc" else "video/avc"
}
