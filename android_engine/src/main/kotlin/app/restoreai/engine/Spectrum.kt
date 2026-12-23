package app.restoreai.engine

import kotlin.math.PI
import kotlin.math.sin

const val RATE = 48000
const val SIZE = 960
const val HOP = 480
const val BINS = SIZE / 2 + 1

private val WINDOW = FloatArray(SIZE) {
    val s = sin(PI * (it + 0.5) / SIZE)
    sin(PI / 2 * s * s).toFloat()
}

/** Spectra of one channel: frame after frame, BINS values each. */
class Spectra(val frames: Int) {
    val re = FloatArray(frames * BINS)
    val im = FloatArray(frames * BINS)
}

/** Samples in, spectra out. The number of samples must be a multiple of HOP. */
class Analysis {
    private val fft = Fft(SIZE)
    private val frame = FloatArray(SIZE)
    private val before = FloatArray(HOP)

    fun run(x: FloatArray, count: Int = x.size): Spectra {
        val out = Spectra(count / HOP)
        for (f in 0 until out.frames) {
            for (i in 0 until HOP) {
                val v = x[f * HOP + i]
                frame[i] = before[i] * WINDOW[i] / SIZE
                frame[HOP + i] = v * WINDOW[HOP + i] / SIZE
                before[i] = v
            }
            fft.forward(frame, out.re, out.im, f * BINS)
        }
        return out
    }
}

/** The reverse. Its first HOP samples belong to the time before the sound started. */
class Synthesis {
    private val fft = Fft(SIZE)
    private val frame = FloatArray(SIZE)
    private val tail = FloatArray(HOP)

    fun run(s: Spectra): FloatArray {
        val out = FloatArray(s.frames * HOP)
        for (f in 0 until s.frames) {
            fft.inverse(s.re, s.im, frame, f * BINS)
            for (i in 0 until HOP) {
                out[f * HOP + i] = frame[i] * WINDOW[i] + tail[i]
                tail[i] = frame[HOP + i] * WINDOW[HOP + i]
            }
        }
        return out
    }
}
