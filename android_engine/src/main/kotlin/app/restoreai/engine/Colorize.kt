package app.restoreai.engine

import kotlin.math.cbrt
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** Colour for black-and-white photos (DDColor). The lightness of the photo stays as it is. */
object Colorize {
    const val NOTE = "Colours were estimated by AI (DDColor). They are not the verified original colours."
    private const val NET = 512

    private val linear = FloatArray(256) { decode(it / 255f) }
    private val coded = FloatArray(4097) { encode(it / 4096f) }

    private fun decode(v: Float) = if (v <= 0.04045f) v / 12.92f else ((v + 0.055f) / 1.055f).pow(2.4f)
    private fun encode(v: Float) = if (v <= 0.0031308f) v * 12.92f else 1.055f * v.pow(1 / 2.4f) - 0.055f
    private fun light(y: Float) = if (y > 0.008856f) 116 * cbrt(y) - 16 else 903.3f * y
    private fun inverse(f: Float) = if (f > 6f / 29) f * f * f else (f - 16f / 116) / 7.787f

    fun run(model: Model, source: Rgb, out: Rgb, strength: Float, saturation: Float, warmth: Float, work: Work) {
        val w = source.width
        val h = source.height
        work.progress(0, 10)
        val small = source.shrink(0, 0, w, h, NET)
        val area = NET * NET
        for (i in 0 until area) {
            // The model sees lightness only, so faded or sepia prints work too.
            val y = 0.212671f * decode(small[i] / 255) + 0.71516f * decode(small[area + i] / 255) +
                0.072169f * decode(small[2 * area + i] / 255)
            val gray = encode(inverse((light(y) + 16) / 116)).coerceIn(0f, 1f)
            small[i] = gray
            small[area + i] = gray
            small[2 * area + i] = gray
        }
        val n = NET.toLong()
        // The model answers with gray for some pale photos. It does see colours in the same photo made darker.
        var ab = FloatArray(0)
        for ((tried, gamma) in floatArrayOf(1f, 1.5f, 2f).withIndex()) {
            val seen = if (gamma == 1f) small.copyOf() else FloatArray(small.size) { small[it].pow(gamma) }
            ab = model.run(mapOf("input" to Tensor(seen, 1, 3, n, n))).values.first().data
            if (ab.size != 2 * area) throw JobError("INFERENCE_FAILED", "The AI model gave an unexpected answer.")
            work.check()
            if (!weak(ab, area)) break
            if (tried == 2) throw JobError("NO_COLORS", "The AI found almost no colors in this photo, so no result was saved.")
            work.progress(2L * (tried + 1), 10)
        }
        work.progress(6, 10)
        for (i in 0 until area) {
            // Weak colours change more than strong ones, so skin does not turn orange.
            val more = 1 + saturation * (1 - hypot(ab[i], ab[area + i]) / 70).coerceIn(0.15f, 1f)
            ab[i] = ab[i] * more * strength
            ab[area + i] = ab[area + i] * more * strength + warmth * 12
        }
        val row = ByteArray(w * 3)
        for (y in 0 until h) {
            source.row(y, 0, w, row)
            val sy = ((y + 0.5f) * NET / h - 0.5f).coerceIn(0f, NET - 1f)
            val y0 = min(NET - 2, floor(sy).toInt())
            val fy = sy - y0
            for (x in 0 until w) {
                val sx = ((x + 0.5f) * NET / w - 0.5f).coerceIn(0f, NET - 1f)
                val x0 = min(NET - 2, sx.toInt())
                val fx = sx - x0
                fun at(plane: Int): Float {
                    val k = plane + y0 * NET + x0
                    return (ab[k] * (1 - fx) + ab[k + 1] * fx) * (1 - fy) + (ab[k + NET] * (1 - fx) + ab[k + NET + 1] * fx) * fy
                }
                val p = x * 3
                val yy = 0.212671f * linear[row[p].toInt() and 255] + 0.71516f * linear[row[p + 1].toInt() and 255] +
                    0.072169f * linear[row[p + 2].toInt() and 255]
                val l = light(yy)
                val f = (l + 16) / 116
                val lum = if (l <= 8) l / 903.3f else f * f * f
                val xx = inverse(f + at(0) / 500) * 0.950456f
                val zz = inverse(f - at(area) / 200) * 1.088754f
                row[p] = byte(3.240479f * xx - 1.53715f * lum - 0.498535f * zz)
                row[p + 1] = byte(-0.969256f * xx + 1.875991f * lum + 0.041556f * zz)
                row[p + 2] = byte(0.055648f * xx - 0.204043f * lum + 1.057311f * zz)
            }
            out.putRow(y, 0, w, row)
            if (y % 256 == 0) {
                work.check()
                work.progress(6 + 4L * y / h, 10)
            }
        }
        work.progress(10, 10)
    }

    /** Whether fewer than a tenth of the points have a colour that can be seen. */
    private fun weak(ab: FloatArray, area: Int): Boolean {
        val seen = (0 until area).count { hypot(ab[it], ab[area + it]) >= 4 }
        return seen < area / 10
    }

    private fun byte(v: Float): Byte {
        val x = max(0f, min(1f, v)) * 4096
        val i = min(4095, x.toInt())
        return ((coded[i] + (coded[i + 1] - coded[i]) * (x - i)) * 255 + 0.5f).toInt().toByte()
    }
}
