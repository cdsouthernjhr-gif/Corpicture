package app.restoreai.engine

import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/** The settings of a sound job. The names and meanings are those of the Windows API. */
class SoundSettings(
    val noise: String = "speech", // off, speech (AI for voices), gentle (music too)
    val strength: Float = 0.6f,
    val hiss: Float = 0f,
    val hum: Int = 0, // 0, 50, 60, or -1 to remove what is found
    val clarity: Float = 0f,
    val normalize: Boolean = true,
    val volume: Float = 0f,
) {
    val needsModel get() = noise == "speech" && strength > 0
}

/** Where finished samples go: a WAV file, or the AAC encoder of Android. */
fun interface SoundSink {
    fun write(samples: FloatArray, count: Int)
}

/**
 * Cleans a recording: hum, noise and hiss, then clarity and loudness.
 * [source] is a working copy: 16-bit samples at 48 kHz, channel after channel. Clicks are not repaired on Android.
 */
object Sound {
    private const val TARGET = -16.0
    private const val CEILING = 0.891f
    private const val BLOCK = HOP * 100 // one second
    const val MAX_SECONDS = 3 * 3600

    fun tempBytes(seconds: Double, channels: Int) = ((seconds + 2) * RATE * channels * 6).toLong()

    private fun samples(input: InputStream, bytes: ByteArray, channels: Int): Int {
        var n = 0
        while (n < bytes.size) {
            val k = input.read(bytes, n, bytes.size - n)
            if (k < 0) break
            n += k
        }
        return n / (2 * channels)
    }

    private inline fun blocks(file: File, channels: Int, use: (Array<FloatArray>, Int) -> Unit) {
        val bytes = ByteArray(BLOCK * channels * 2)
        val x = Array(channels) { FloatArray(BLOCK) }
        file.inputStream().use { input ->
            while (true) {
                val n = samples(input, bytes, channels)
                if (n == 0) break
                val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                for (i in 0 until n) for (c in 0 until channels) x[c][i] = b.get(i * channels + c) / 32768f
                use(x, n)
            }
        }
    }

    /** 50 or 60 with the multiples that stand out, when mains hum is there all the time. */
    fun findHum(source: File, channels: Int, check: () -> Unit): Pair<Int, List<Int>> {
        val n = 2 * RATE
        val fft = Fft(n)
        val re = FloatArray(n / 2 + 1)
        val im = FloatArray(n / 2 + 1)
        val pieces = ArrayList<FloatArray>()
        val total = source.length() / (2L * channels)
        val step = max(1L, total / n / 100)
        val mono = FloatArray(n)
        val bytes = ByteArray(n * channels * 2)
        java.io.RandomAccessFile(source, "r").use { f ->
            for (piece in 0 until total / n step step) {
                f.seek(piece * n * channels * 2)
                f.readFully(bytes)
                val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                for (i in 0 until n) {
                    var s = 0f
                    for (c in 0 until channels) s += b.get(i * channels + c)
                    mono[i] = s / 32768f / channels * (0.5f - 0.5f * cos(2 * PI * i / (n - 1)).toFloat())
                }
                fft.forward(mono, re, im)
                pieces += FloatArray(1000) { re[it] * re[it] + im[it] * im[it] }
                check()
            }
        }
        if (pieces.size < 2) return 0 to emptyList()
        val steady = FloatArray(1000) { k ->
            val v = pieces.map { it[k] }.sorted()
            v[((v.size - 1) * 0.2).roundToInt()] + 1e-9f
        }
        var best: Pair<Int, List<Int>> = 0 to emptyList()
        var score = 0.0
        for (base in listOf(50, 60)) {
            val found = ArrayList<Int>()
            var sum = 0.0
            for (k in 1..8) {
                val at = 2 * base * k
                val around = ((at - 24 until at - 6) + (at + 7 until at + 25)).map { steady[it] }.sorted()
                val db = 10 * log10(maxOf(steady[at - 1], steady[at], steady[at + 1]) / around[around.size / 2])
                if (db > 12) {
                    found += k
                    sum += db
                }
            }
            if (found.size >= 2 && sum > score) {
                best = base to found
                score = sum
            }
        }
        return best
    }

    private fun humFilters(lines: Pair<Int, List<Int>>, channels: Int) =
        Array(channels) { lines.second.map { Biquad.notch(lines.first * it.toDouble(), 1.0) } }

    /** Noise that is there all the time, measured in the quiet moments, then turned down. Safe for music. */
    private class Steady(private val noise: FloatArray, private val floor: FloatArray) {
        private val last = FloatArray(BINS)
        fun run(s: Spectra) {
            for (f in 0 until s.frames) for (k in 0 until BINS) {
                val i = f * BINS + k
                val over = (s.re[i] * s.re[i] + s.im[i] * s.im[i]) / noise[k]
                val ratio = 0.97f * last[k] + 0.03f * max(over - 1, 0f)
                val gain = ratio / (1 + ratio)
                last[k] = gain * gain * over
                val g = max(gain, floor[k])
                s.re[i] *= g
                s.im[i] *= g
            }
        }
    }

    private fun profile(source: File, channels: Int, hum: Pair<Int, List<Int>>, check: () -> Unit): Array<FloatArray> {
        val filters = humFilters(hum, channels)
        val analysis = Array(channels) { Analysis() }
        val seconds = source.length() / (2.0 * channels * RATE)
        val step = max(1, (seconds / 120).toInt())
        val found = Array(channels) { ArrayList<FloatArray>() }
        val loud = ArrayList<Boolean>()
        var second = 0
        blocks(source, channels) { x, n ->
            check()
            if (second++ % step == 0 && n >= 8 * HOP) {
                val frames = n / HOP / 8 * 8
                var sound = Array(frames / 8) { 0f }
                for (c in 0 until channels) {
                    for (i in 0 until n) x[c][i] = filters[c].fold(x[c][i].toDouble()) { v, b -> b.next(v) }.toFloat()
                    val s = analysis[c].run(x[c], frames * HOP)
                    for (g in 0 until frames / 8) {
                        val p = FloatArray(BINS)
                        for (f in g * 8 until g * 8 + 8) for (k in 0 until BINS) {
                            val i = f * BINS + k
                            p[k] += (s.re[i] * s.re[i] + s.im[i] * s.im[i]) / 8
                        }
                        // The first frames of a block that does not follow the last one hear a jump.
                        if (step == 1 || g > 0) found[c] += p
                        sound[g] += p.sum()
                    }
                }
                for (g in sound.indices) if (step == 1 || g > 0) loud += sound[g] > 1e-11f
            }
        }
        val used = loud.indices.filter { loud[it] } // digital silence says nothing about the noise
        val v = FloatArray(used.size)
        return Array(channels) { c ->
            FloatArray(BINS) { k ->
                if (used.isEmpty()) return@FloatArray 1e-12f
                for ((i, u) in used.withIndex()) v[i] = found[c][u][k]
                v.sort()
                v[((v.size - 1) * 0.1).roundToInt()] * 1.6f + 1e-13f
            }
        }
    }

    /** Returns the number of samples per channel that were written. [raw] is a temporary file. */
    fun run(model: Model?, source: File, channels: Int, p: SoundSettings, raw: File, sink: SoundSink, work: Work): Long {
        val total = source.length() / (2L * channels)
        if (total == 0L) throw JobError("FILE_DAMAGED", "No sound could be read from this file.")
        val hum = when (p.hum) {
            0 -> 0 to emptyList()
            else -> findHum(source, channels, work::check).let {
                if (p.hum < 0 || p.hum == it.first) it else p.hum to (1..6).toList()
            }
        }
        val every = if (p.noise == "gentle") 24 * p.strength else 0f
        val depth = FloatArray(BINS) { max(every, 24 * p.hiss * ((it * 50f - 2500) / 1500).coerceIn(0f, 1f)) }
        val steady = if (depth.any { it > 0 }) {
            val floor = FloatArray(BINS) { 10f.pow(-depth[it] / 20) }
            profile(source, channels, hum, work::check).map { Steady(it, floor) }
        } else {
            null
        }
        val speech = if (p.needsModel) List(channels) { Speech(model!!, p.strength) } else null
        val notches = humFilters(hum, channels)
        val clear = Array(channels) {
            if (p.clarity <= 0) emptyList() else listOf(
                Biquad.highpass(70.0), Biquad.peak(250.0, 1.0, -3.0 * p.clarity), Biquad.peak(3400.0, 0.9, 6.0 * p.clarity),
            )
        }
        val analysis = Array(channels) { Analysis() }
        val synthesis = Array(channels) { Synthesis() }
        val loudness = Loudness(channels)
        var skip = HOP.toLong()
        var written = 0L

        fun put(out: OutputStream, spectra: List<Spectra>) {
            if (spectra[0].frames == 0) return
            val x = spectra.mapIndexed { c, s -> synthesis[c].run(s) }
            val from = minOf(skip, x[0].size.toLong()).toInt()
            skip -= from
            val n = minOf(x[0].size - from.toLong(), total - written).toInt()
            if (n <= 0) return
            val y = FloatArray(n * channels)
            for (c in 0 until channels) for (i in 0 until n) {
                y[i * channels + c] = clear[c].fold(x[c][from + i].toDouble()) { v, b -> b.next(v) }.toFloat()
            }
            loudness.add(y, n)
            val b = ByteBuffer.allocate(y.size * 4).order(ByteOrder.LITTLE_ENDIAN)
            b.asFloatBuffer().put(y)
            out.write(b.array())
            written += n
        }

        fun clean(x: Array<FloatArray>, n: Int, last: Boolean) = List(channels) { c ->
            val s = analysis[c].run(x[c], n)
            steady?.get(c)?.run(s)
            speech?.get(c)?.run(s, last) ?: s
        }

        raw.outputStream().buffered(1 shl 16).use { out ->
            var read = 0L
            blocks(source, channels) { x, n ->
                work.check()
                for (c in 0 until channels) {
                    for (i in 0 until n) x[c][i] = notches[c].fold(x[c][i].toDouble()) { v, b -> b.next(v) }.toFloat()
                    x[c].fill(0f, n)
                }
                put(out, clean(x, (n + HOP - 1) / HOP * HOP, false))
                read += n
                work.progress(read * 9 / 10, total)
            }
            put(out, clean(Array(channels) { FloatArray(2 * HOP) }, 2 * HOP, true))
        }
        if (written != total) throw JobError("OUTPUT_INVALID", "The cleaned sound is shorter than the original. It was not saved.")

        var gain = p.volume.toDouble()
        if (p.normalize) loudness.value()?.let { gain += (TARGET - it).coerceIn(-40.0, 40.0) }
        val factor = 10.0.pow(gain / 20).toFloat()
        val limiter = Limiter(channels, CEILING)
        DataInputStream(raw.inputStream().buffered(1 shl 16)).use { input ->
            val bytes = ByteArray(BLOCK * channels * 4)
            val x = FloatArray(BLOCK * channels)
            var left = total
            while (left > 0) {
                work.check()
                val n = minOf(left, BLOCK.toLong()).toInt()
                try {
                    input.readFully(bytes, 0, n * channels * 4)
                } catch (_: EOFException) {
                    throw JobError("OUTPUT_INVALID", "The cleaned sound is incomplete. It was not saved.")
                }
                ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(x, 0, n * channels)
                for (i in 0 until n * channels) x[i] *= factor
                sink.write(x, limiter.run(x, n))
                left -= n
                work.progress(total * 9 / 10 + (total - left) / 10, total)
            }
            val rest = limiter.rest()
            sink.write(rest, rest.size / channels)
        }
        return total
    }
}

/** A WAV file with 16-bit samples at 48 kHz. */
class WavFile(private val file: File, private val channels: Int) : SoundSink, AutoCloseable {
    private val out = java.io.RandomAccessFile(file, "rw").apply { setLength(44); seek(44) }
    private var bytes = 0L

    override fun write(samples: FloatArray, count: Int) {
        val b = ByteBuffer.allocate(count * channels * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until count * channels) b.putShort((samples[i] * 32767).roundToInt().coerceIn(-32768, 32767).toShort())
        out.write(b.array())
        bytes += b.capacity()
        if (bytes > 4_000_000_000L) throw JobError("OUTPUT_INVALID", "A WAV file cannot be this long. Choose M4A.")
    }

    override fun close() {
        val b = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt((36 + bytes).toInt()).put("WAVEfmt ".toByteArray()).putInt(16)
        b.putShort(1).putShort(channels.toShort()).putInt(RATE).putInt(RATE * channels * 2)
        b.putShort((channels * 2).toShort()).putShort(16).put("data".toByteArray()).putInt(bytes.toInt())
        out.seek(0)
        out.write(b.array())
        out.fd.sync()
        out.close()
    }
}
