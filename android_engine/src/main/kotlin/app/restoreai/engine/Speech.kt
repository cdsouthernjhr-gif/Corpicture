package app.restoreai.engine

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * DeepFilterNet3: removes everything that is not a voice. Not for music.
 * The features and the filter follow libDF (https://github.com/Rikorose/DeepFilterNet, MIT or Apache-2.0),
 * in the same way as ai_engine/audio/speech.py.
 */
class Speech(private val model: Model, strength: Float) {
    private val rest = if (strength >= 1) 0f else 10f.pow(-(6 + 34 * strength) / 20)
    private val level = FloatArray(BANDS) { -60f - 30f * it / (BANDS - 1) }
    private val size = FloatArray(LOW) { 0.001f + (0.0001f - 0.001f) * it / (LOW - 1) }
    private var spec = Spectra(0)
    private var erb = FloatArray(0)
    private var lowRe = FloatArray(0)
    private var lowIm = FloatArray(0)
    private var done = 0

    /** Gives the same frames back, a little later. */
    fun run(s: Spectra, last: Boolean): Spectra {
        features(s)
        val out = ArrayList<Spectra>()
        while (spec.frames - done >= CHUNK + LATER || (last && spec.frames > done)) out += chunk()
        return join(out)
    }

    private fun features(s: Spectra) {
        val e = FloatArray(s.frames * BANDS)
        val lr = FloatArray(s.frames * LOW)
        val li = FloatArray(s.frames * LOW)
        for (f in 0 until s.frames) {
            val at = f * BINS
            var k = at
            for (b in 0 until BANDS) {
                var sum = 0f
                repeat(WIDTHS[b]) {
                    sum += s.re[k] * s.re[k] + s.im[k] * s.im[k]
                    k++
                }
                val db = 10 * log10(sum / WIDTHS[b] + 1e-10f)
                level[b] = db * (1 - KEEP) + level[b] * KEEP
                e[f * BANDS + b] = (db - level[b]) / 40
            }
            for (i in 0 until LOW) {
                val r = s.re[at + i]
                val m = s.im[at + i]
                size[i] = sqrt(r * r + m * m) * (1 - KEEP) + size[i] * KEEP
                val q = sqrt(size[i])
                lr[f * LOW + i] = r / q
                li[f * LOW + i] = m / q
            }
        }
        spec = join(listOf(spec, s))
        erb += e
        lowRe += lr
        lowIm += li
    }

    private fun chunk(): Spectra {
        val end = min(done + CHUNK, spec.frames)
        val stop = min(end + LATER, spec.frames)
        // The model sees two frames into the future.
        val seen = max(0, stop - AHEAD)
        val a = FloatArray(stop * BANDS)
        val b = FloatArray(2 * stop * LOW)
        erb.copyInto(a, 0, min(AHEAD, stop) * BANDS, (min(AHEAD, stop) + seen) * BANDS)
        lowRe.copyInto(b, 0, min(AHEAD, stop) * LOW, (min(AHEAD, stop) + seen) * LOW)
        lowIm.copyInto(b, stop * LOW, min(AHEAD, stop) * LOW, (min(AHEAD, stop) + seen) * LOW)
        val t = stop.toLong()
        val r = model.run(mapOf("feat_erb" to Tensor(a, 1, 1, t, BANDS.toLong()), "feat_spec" to Tensor(b, 1, 2, t, LOW.toLong())))
        val gains = r.getValue("gains").data
        val coefs = r.getValue("coefs").data
        val out = Spectra(end - done)
        for (f in done until end) {
            val from = f * BINS
            val to = (f - done) * BINS
            for (i in 0 until LOW) {
                var re = 0f
                var im = 0f
                for (o in 0 until ORDER) {
                    val g = f + o - (ORDER - 1 - AHEAD)
                    if (g < 0 || g >= stop) continue
                    val c = ((f * LOW + i) * ORDER + o) * 2
                    val x = spec.re[g * BINS + i]
                    val y = spec.im[g * BINS + i]
                    re += x * coefs[c] - y * coefs[c + 1]
                    im += x * coefs[c + 1] + y * coefs[c]
                }
                out.re[to + i] = re
                out.im[to + i] = im
            }
            for (i in LOW until BINS) {
                val g = gains[f * BANDS + BAND[i]]
                out.re[to + i] = spec.re[from + i] * g
                out.im[to + i] = spec.im[from + i] * g
            }
            for (i in 0 until BINS) {
                out.re[to + i] = out.re[to + i] * (1 - rest) + spec.re[from + i] * rest
                out.im[to + i] = out.im[to + i] * (1 - rest) + spec.im[from + i] * rest
            }
        }
        val cut = max(0, end - WARM)
        val kept = Spectra(spec.frames - cut)
        spec.re.copyInto(kept.re, 0, cut * BINS)
        spec.im.copyInto(kept.im, 0, cut * BINS)
        spec = kept
        erb = erb.copyOfRange(cut * BANDS, erb.size)
        lowRe = lowRe.copyOfRange(cut * LOW, lowRe.size)
        lowIm = lowIm.copyOfRange(cut * LOW, lowIm.size)
        done = end - cut
        return out
    }

    companion object {
        private const val BANDS = 32
        private const val LOW = 96
        private const val ORDER = 5
        private const val AHEAD = 2
        private const val KEEP = 0.99f
        private const val WARM = 200
        private const val CHUNK = 500
        private const val LATER = 8

        /** Frequency steps per band: equal on the ERB scale, at least two each. */
        val WIDTHS: IntArray = run {
            val q = 24.7 * 9.265
            val top = 9.265 * ln(1 + 24000 / q)
            val out = IntArray(BANDS)
            var before = 0
            var over = 0
            for (i in 1..BANDS) {
                val edge = (q * (exp(i * top / BANDS / 9.265) - 1) / (RATE.toDouble() / SIZE)).roundToInt()
                val n = edge - before - over
                over = max(0, 2 - n)
                out[i - 1] = max(2, n)
                before = edge
            }
            out[BANDS - 1] += BINS - out.sum()
            out
        }
        private val BAND = IntArray(BINS).also { var k = 0; for (b in 0 until BANDS) repeat(WIDTHS[b]) { _ -> it[k++] = b } }

        fun join(parts: List<Spectra>): Spectra {
            parts.singleOrNull { it.frames > 0 }?.let { return it }
            val out = Spectra(parts.sumOf { it.frames })
            var at = 0
            for (p in parts) {
                p.re.copyInto(out.re, at)
                p.im.copyInto(out.im, at)
                at += p.re.size
            }
            return out
        }
    }
}
