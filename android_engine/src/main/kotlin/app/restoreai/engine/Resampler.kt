package app.restoreai.engine

import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/** Changes the sample rate to 48 kHz. Samples of all channels lie one after another. */
class Resampler(rate: Int, private val channels: Int) {
    private val up: Int
    private val down: Int
    private val taps: Int // on each side
    private val table: Array<FloatArray>
    private var kept = FloatArray(0)
    private var place = 0L // of the next output sample, in steps of 1 / up of an input sample

    init {
        fun gcd(a: Int, b: Int): Int = if (b == 0) a else gcd(b, a % b)
        val g = gcd(rate, RATE)
        up = RATE / g
        down = rate / g
        val cut = min(1.0, up.toDouble() / down) * 0.96
        taps = ceil(24 / cut).toInt()
        table = Array(up) { p ->
            val row = DoubleArray(2 * taps) { i ->
                val t = i - taps + 1 - p.toDouble() / up
                val x = PI * t * cut
                val w = t / taps
                val window = if (w <= -1 || w >= 1) 0.0 else 0.42 + 0.5 * cos(PI * w) + 0.08 * cos(2 * PI * w)
                (if (x == 0.0) 1.0 else sin(x) / x) * window
            }
            val sum = row.sum()
            FloatArray(row.size) { (row[it] / sum).toFloat() }
        }
        kept = FloatArray((taps - 1) * channels)
    }

    fun run(x: FloatArray, count: Int, last: Boolean = false): FloatArray {
        if (up == down) return x.copyOf(count * channels)
        val all = FloatArray(kept.size + count * channels + if (last) (taps + 1) * channels else 0)
        kept.copyInto(all)
        x.copyInto(all, kept.size, 0, count * channels)
        val frames = all.size / channels
        val possible = ((frames - 2L * taps + 1) * up - place + down - 1) / down
        val n = maxOf(0L, possible).toInt()
        val y = FloatArray(n * channels)
        var written = 0
        for (i in 0 until n) {
            val from = (place / up).toInt()
            if (from + 2 * taps > frames) break
            val w = table[(place % up).toInt()]
            for (c in 0 until channels) {
                var s = 0f
                var k = from * channels + c
                for (t in w) {
                    s += t * all[k]
                    k += channels
                }
                y[written * channels + c] = s
            }
            written++
            place += down
        }
        val used = min((place / up).toInt(), frames)
        place -= used.toLong() * up
        kept = all.copyOfRange(used * channels, all.size)
        return y.copyOf(written * channels)
    }
}
