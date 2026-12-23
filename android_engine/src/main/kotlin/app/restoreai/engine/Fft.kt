package app.restoreai.engine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** Fourier transform of a real signal. Any length works; lengths with small factors are fast. */
class Fft(private val n: Int) {
    private val cosine = FloatArray(n) { cos(2 * PI * it / n).toFloat() }
    private val sine = FloatArray(n) { sin(2 * PI * it / n).toFloat() }
    private val factors = buildList {
        var m = n
        var f = 2
        while (m > 1) {
            while (m % f == 0) {
                add(f)
                m /= f
            }
            f++
        }
    }.sortedDescending().toIntArray()
    private val re = FloatArray(n)
    private val im = FloatArray(n)
    private val inRe = FloatArray(n)
    private val inIm = FloatArray(n)
    private val hr = FloatArray(factors.maxOrNull() ?: 1)
    private val hi = FloatArray(factors.maxOrNull() ?: 1)

    /** Bins 0 to n/2 of x. */
    fun forward(x: FloatArray, outRe: FloatArray, outIm: FloatArray, at: Int = 0) {
        x.copyInto(inRe, 0, 0, n)
        inIm.fill(0f)
        step(0, 1, 0, n, 0)
        re.copyInto(outRe, at, 0, n / 2 + 1)
        im.copyInto(outIm, at, 0, n / 2 + 1)
    }

    /** The reverse, not divided by n. */
    fun inverse(sRe: FloatArray, sIm: FloatArray, out: FloatArray, at: Int = 0) {
        for (k in 0..n / 2) {
            inRe[k] = sRe[at + k]
            inIm[k] = -sIm[at + k]
        }
        inIm[0] = 0f
        if (n % 2 == 0) inIm[n / 2] = 0f
        for (k in n / 2 + 1 until n) {
            inRe[k] = inRe[n - k]
            inIm[k] = -inIm[n - k]
        }
        step(0, 1, 0, n, 0)
        re.copyInto(out, 0, 0, n)
    }

    private fun step(from: Int, stride: Int, to: Int, m: Int, depth: Int) {
        if (m == 1) {
            re[to] = inRe[from]
            im[to] = inIm[from]
            return
        }
        val f = factors[depth]
        val part = m / f
        for (j in 0 until f) step(from + j * stride, stride * f, to + j * part, part, depth + 1)
        val turn = n / m
        for (k in 0 until part) {
            if (f == 2) {
                val a = to + k
                val b = a + part
                val c = cosine[k * turn]
                val s = sine[k * turn]
                val xr = re[b] * c + im[b] * s
                val xi = im[b] * c - re[b] * s
                re[b] = re[a] - xr
                im[b] = im[a] - xi
                re[a] += xr
                im[a] += xi
                continue
            }
            for (j in 0 until f) {
                val a = to + k + j * part
                val t = j * k * turn
                hr[j] = re[a] * cosine[t] + im[a] * sine[t]
                hi[j] = im[a] * cosine[t] - re[a] * sine[t]
            }
            for (q in 0 until f) {
                var r = hr[0]
                var i = hi[0]
                for (j in 1 until f) {
                    val t = j * q % f * (n / f)
                    r += hr[j] * cosine[t] + hi[j] * sine[t]
                    i += hi[j] * cosine[t] - hr[j] * sine[t]
                }
                re[to + k + q * part] = r
                im[to + k + q * part] = i
            }
        }
    }
}
