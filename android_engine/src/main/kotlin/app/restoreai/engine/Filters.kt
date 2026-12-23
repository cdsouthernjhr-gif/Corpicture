package app.restoreai.engine

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.sin

/** One small filter for one channel. The formulas are those of the Audio EQ Cookbook. */
class Biquad(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
    private val b = doubleArrayOf(b0 / a0, b1 / a0, b2 / a0)
    private val a1 = a1 / a0
    private val a2 = a2 / a0
    private var z1 = 0.0
    private var z2 = 0.0

    fun next(x: Double): Double {
        val y = b[0] * x + z1
        z1 = b[1] * x - a1 * y + z2
        z2 = b[2] * x - a2 * y
        return y
    }

    companion object {
        fun notch(f: Double, width: Double): Biquad {
            val w = 2 * PI * f / RATE
            val alpha = sin(w) * width / f / 2
            return Biquad(1.0, -2 * cos(w), 1.0, 1 + alpha, -2 * cos(w), 1 - alpha)
        }

        fun highpass(f: Double): Biquad {
            val w = 2 * PI * f / RATE
            val alpha = sin(w) / 2.0.pow(0.5)
            val c = cos(w)
            return Biquad((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
        }

        fun peak(f: Double, q: Double, db: Double): Biquad {
            val w = 2 * PI * f / RATE
            val a = 10.0.pow(db / 40)
            val alpha = sin(w) / (2 * q)
            return Biquad(1 + alpha * a, -2 * cos(w), 1 - alpha * a, 1 + alpha / a, -2 * cos(w), 1 - alpha / a)
        }
    }
}

/** Loudness as in ITU-R BS.1770, for 48 kHz. */
class Loudness(private val channels: Int) {
    private val shelf = Array(channels) {
        Biquad(1.53512485958697, -2.69169618940638, 1.19839281085285, 1.0, -1.69065929318241, 0.73248077421585)
    }
    private val low = Array(channels) { Biquad(1.0, -2.0, 1.0, 1.0, -1.99004745483398, 0.99007225036621) }
    private val quarter = RATE / 10
    private val last = DoubleArray(4)
    private var sum = 0.0
    private var n = 0
    private var parts = 0
    private val blocks = ArrayList<Double>()

    /** Samples of all channels one after another. */
    fun add(x: FloatArray, count: Int) {
        for (i in 0 until count) {
            for (c in 0 until channels) {
                val v = low[c].next(shelf[c].next(x[i * channels + c].toDouble()))
                sum += v * v
            }
            if (++n == quarter) {
                last[parts++ % 4] = sum / quarter
                if (parts >= 4) blocks += last.sum() / 4
                sum = 0.0
                n = 0
            }
        }
    }

    /** In LUFS, or null for silence. */
    fun value(): Double? {
        fun db(p: Double) = -0.691 + 10 * log10(p)
        val heard = blocks.filter { it > 0 && db(it) > -70 }
        if (heard.isEmpty()) return null
        val limit = db(heard.average()) - 10
        return db(heard.filter { db(it) > limit }.average())
    }
}

/** Turns loud peaks down smoothly before they would clip. The sound is not moved in time. */
class Limiter(private val channels: Int, private val top: Float) {
    private val ahead = 240 // 5 ms
    private val delay = FloatArray(ahead * channels)
    private val wanted = FloatArray(ahead) { 1f }
    private val smooth = FloatArray(ahead) { 1f }
    private var total = ahead.toDouble()
    private var held = 1f
    private var at = 0
    private var skip = ahead

    /** [x] is changed and the number of finished samples is returned. */
    fun run(x: FloatArray, count: Int): Int {
        var out = 0
        for (i in 0 until count) {
            var peak = 0f
            for (c in 0 until channels) peak = maxOf(peak, abs(x[i * channels + c]))
            wanted[at] = if (peak > top) top / peak else 1f
            var low = 1f
            for (v in wanted) if (v < low) low = v
            held = minOf(low, held + (1 - held) * 0.0004f) // back to normal in about 50 ms
            total += held - smooth[at]
            smooth[at] = held
            val gain = (total / ahead).toFloat()
            for (c in 0 until channels) {
                val k = at * channels + c
                val v = delay[k]
                delay[k] = x[i * channels + c]
                if (skip == 0) x[out * channels + c] = (v * gain).coerceIn(-top, top)
            }
            if (skip == 0) out++ else skip--
            at = (at + 1) % ahead
        }
        return out
    }

    fun rest(): FloatArray {
        val x = FloatArray(ahead * channels)
        val n = run(x, ahead)
        return x.copyOf(n * channels)
    }
}
