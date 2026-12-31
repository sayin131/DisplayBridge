package io.github.sayin131.displaybridge

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.util.ArrayDeque

/**
 * Hardware decoder rendering straight to the SurfaceView. Async MediaCodec; frames wait in a
 * small bounded queue. Overflow or errors → drop until the next keyframe and ask the Mac for one.
 */
class VideoDecoder(private val requestKeyframe: () -> Unit) {
    private class Frame(val data: ByteArray, val ptsUs: Long, val key: Boolean)

    private val thread = HandlerThread("decoder").apply { start() }
    private val handler = Handler(thread.looper)
    private val lock = Object()
    private var codec: MediaCodec? = null          // all fields guarded by lock
    private var surface: Surface? = null
    private var config: StreamConfig? = null
    private val frames = ArrayDeque<Frame>()
    private val freeInputs = ArrayDeque<Int>()
    private var waitingForKey = true
    private var consuming = false // true once the codec has output its first frame

    /** New CONFIG from the Mac: (re)create the decoder. */
    fun configure(cfg: StreamConfig) = synchronized(lock) {
        config = cfg
        restart()
    }

    fun setSurface(s: Surface?) = synchronized(lock) {
        surface = s
        restart()
        if (s != null) requestKeyframe()
    }

    /** Drop everything (connection lost). */
    fun reset() = synchronized(lock) {
        config = null
        restart()
    }

    fun submit(data: ByteArray, ptsUs: Long, key: Boolean) = synchronized(lock) {
        if (codec == null) return
        if (waitingForKey && !key) return // can't decode until a keyframe arrives
        waitingForKey = false
        // While a new codec starts up (~100-300 ms) frames pile up; only enforce the
        // 8-frame bound once it is consuming, otherwise every CONFIG costs an extra keyframe.
        if (frames.size >= if (consuming) 8 else 60) {
            Log.w(Protocol.TAG, "decoder queue full: dropping until next keyframe")
            frames.clear()
            waitingForKey = true
            requestKeyframe()
            return
        }
        frames.add(Frame(data, ptsUs, key))
        feed()
    }

    private fun restart() {
        codec?.let { runCatching { it.stop() }; runCatching { it.release() } }
        codec = null
        frames.clear()
        freeInputs.clear()
        waitingForKey = true
        consuming = false
        val cfg = config ?: return
        val s = surface ?: return
        try {
            val format = MediaFormat.createVideoFormat(cfg.mime, cfg.width, cfg.height)
            if (cfg.codec == Protocol.CODEC_H264) {
                val (sps, pps) = splitH264(cfg.parameterSets)
                format.setByteBuffer("csd-0", ByteBuffer.wrap(sps))
                format.setByteBuffer("csd-1", ByteBuffer.wrap(pps))
            } else {
                format.setByteBuffer("csd-0", ByteBuffer.wrap(cfg.parameterSets))
            }
            format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            format.setInteger(MediaFormat.KEY_PRIORITY, 0) // realtime
            format.setInteger(MediaFormat.KEY_OPERATING_RATE, Short.MAX_VALUE.toInt())
            val c = MediaCodec.createDecoderByType(cfg.mime)
            c.setCallback(Callbacks(c), handler)
            c.configure(format, s, null, 0)
            c.start()
            codec = c
            val lowLatency = c.codecInfo.getCapabilitiesForType(cfg.mime)
                .isFeatureSupported(android.media.MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
            Log.i(Protocol.TAG, "decoder ${c.name} ${cfg.mime} ${cfg.width}x${cfg.height}, low-latency feature=$lowLatency")
        } catch (e: Exception) {
            Log.e(Protocol.TAG, "decoder setup failed", e)
            codec = null
        }
    }

    /** Moves queued frames into free input buffers. Called with lock held. */
    private fun feed() {
        val c = codec ?: return
        while (freeInputs.isNotEmpty() && frames.isNotEmpty()) {
            val index = freeInputs.poll()!!
            val f = frames.poll()!!
            val buf = c.getInputBuffer(index) ?: continue
            buf.clear()
            buf.put(f.data)
            c.queueInputBuffer(index, 0, f.data.size, f.ptsUs, if (f.key) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
        }
    }

    /** One instance per MediaCodec, so late callbacks from a released codec are ignored. */
    private inner class Callbacks(private val owner: MediaCodec) : MediaCodec.Callback() {
        override fun onInputBufferAvailable(mc: MediaCodec, index: Int) = synchronized(lock) {
            if (owner !== codec) return
            freeInputs.add(index)
            feed()
        }

        override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            synchronized(lock) {
                if (owner !== codec) return
                consuming = true
                runCatching { mc.releaseOutputBuffer(index, true) } // render now, no pacing
            }
        }

        override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
            Log.e(Protocol.TAG, "decoder error, recreating", e)
            synchronized(lock) { if (owner === codec) restart() }
            requestKeyframe()
        }

        override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
            Log.i(Protocol.TAG, "decoder output format: $format")
        }
    }

    /** H.264 CONFIG is [00 00 00 01 SPS][00 00 00 01 PPS]; MediaCodec wants them as csd-0 / csd-1. */
    private fun splitH264(ps: ByteArray): Pair<ByteArray, ByteArray> {
        for (i in 4 until ps.size - 3) {
            if (ps[i] == 0.toByte() && ps[i + 1] == 0.toByte() && ps[i + 2] == 0.toByte() && ps[i + 3] == 1.toByte()) {
                return ps.copyOfRange(0, i) to ps.copyOfRange(i, ps.size)
            }
        }
        return ps to ByteArray(0)
    }
}
