package app.restoreai.engine

import java.io.File
import java.util.Random
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class Quiet(private val stopAt: Long = -1, private val why: Stopped.Why = Stopped.Why.PAUSED) : Work {
    val seen = ArrayList<Long>()
    override fun progress(done: Long, total: Long) {
        assertTrue(done in 0..total && (seen.isEmpty() || done >= seen.last()), "progress only goes up: $done of $total")
        seen += done
    }
    override fun check() {
        if (stopAt >= 0 && (seen.lastOrNull() ?: 0) >= stopAt) throw Stopped(why)
    }
}

/** Makes every pixel four times as large, like the model but without AI. */
val enlarge = Model { m ->
    val t = m.getValue("input")
    val n = t.shape[2].toInt()
    val s = n * 4
    mapOf("output" to Tensor(FloatArray(3 * s * s) { t.data[(it / (s * s) * n + it / s % s / 4) * n + it % s / 4] }, 1, 3, s.toLong(), s.toLong()))
}

class EngineTest {
    private val folder: File = kotlin.io.path.createTempDirectory("engine").toFile()
    private val bundled = File("../models/bundled")

    @AfterTest
    fun clean() {
        folder.deleteRecursively()
    }

    private fun picture(w: Int, h: Int, color: (Int, Int, Int) -> Int): Rgb {
        val p = Rgb(File(folder, "in-$w-$h.rgb"), w, h, writable = true)
        val row = ByteArray(w * 3)
        for (y in 0 until h) {
            for (x in 0 until w) for (c in 0 until 3) row[x * 3 + c] = color(x, y, c).toByte()
            p.putRow(y, 0, w, row)
        }
        return p
    }

    private fun smooth(x: Int, y: Int, c: Int) = 40 + (x * 3 + y * 2 + c * 30) % 160

    private fun Rgb.at(x: Int, y: Int, c: Int): Int = ByteArray(3).also { row(y, x, 1, it) }[c].toInt() and 255

    @Test
    fun `every pixel of an enlarged photo is in its place`() {
        for ((w, h) in listOf(1 to 1, 37 to 300, 350 to 41, 161 to 160)) for (scale in listOf(1, 2, 4)) {
            picture(w, h, ::smooth).use { p ->
                val out = Upscale.run(enlarge, p, File(folder, "r$w$scale"), File(folder, "s$w$scale"), "k", scale, Quiet())
                out.use {
                    assertEquals(w * scale to h * scale, it.width to it.height)
                    for (y in 0 until it.height step 7) for (x in 0 until it.width step 5) {
                        assertEquals(smooth(x / scale, y / scale, 1), it.at(x, y, 1), "$w $h $scale at $x $y")
                    }
                }
            }
        }
    }

    @Test
    fun `enlarging goes on after a pause and gives the same photo`() {
        picture(700, 500, ::smooth).use { p ->
            var runs = 0
            val counting = Model { runs++; enlarge.run(it) }
            fun run(name: String, key: String, work: Work) =
                Upscale.run(counting, p, File(folder, "$name.raw"), File(folder, "$name.state"), key, 2, work).close()
            run("whole", "a", Quiet())
            val total = Upscale.tiles(700, 500)
            assertEquals(total, runs)
            runs = 0
            assertFailsWith<Stopped> { run("parts", "a", Quiet(stopAt = 12)) }
            assertEquals(12, runs)
            run("parts", "a", Quiet())
            assertEquals(total + 2, runs, "only the unfinished row of tiles is done again")
            assertContentEquals(File(folder, "whole.raw").readBytes(), File(folder, "parts.raw").readBytes())
            runs = 0
            run("parts", "another photo", Quiet())
            assertEquals(total, runs, "work for another photo is not reused")
        }
    }

    @Test
    fun `a PNG can be read by others and damage is noticed`() {
        picture(301, 77, ::smooth).use { p ->
            val f = File(folder, "a.png")
            Png.write(p, f, "note", {})
            Png.verify(f, 301, 77)
            val image = javax.imageio.ImageIO.read(f)
            for (y in 0 until 77) for (x in 0 until 301) assertEquals(smooth(x, y, 0), image.getRGB(x, y) shr 16 and 255)
            val bytes = f.readBytes()
            for (bad in listOf(bytes.copyOf(bytes.size / 2), bytes.clone().also { it[bytes.size / 2]++ })) {
                f.writeBytes(bad)
                assertEquals("OUTPUT_INVALID", assertFailsWith<JobError> { Png.verify(f, 301, 77) }.code)
            }
        }
    }

    @Test
    fun `only marked places are repaired, small and large`() {
        // The model of this test paints 200 where it sees the mask, which must cover the damage.
        val white = Model { m ->
            val mask = m.getValue("mask").data
            mapOf("output" to Tensor(FloatArray(3 * 512 * 512) { if (mask[it % (512 * 512)] > 0) 200f else 190f }, 1, 3, 512, 512))
        }
        for ((w, h) in listOf(900 to 700, 300 to 200)) picture(w, h, ::smooth).use { p ->
            val strokes = listOf(
                Stroke(floatArrayOf(20f, 20f, 250f, 60f), 6f, false),
                Stroke(floatArrayOf(w * 0.6f, h * 0.6f), h * 0.5f, false), // a wide hole
                Stroke(floatArrayOf(100f, 20f, 100f, 80f), 20f, true),
            )
            val mask = Repair.mask(w, h, strokes)
            val before = mask.clone()
            assertTrue(before[(20 * w) + 20].toInt() == 1 && before[(34 * w) + 100].toInt() == 0)
            Repair.run(white, p, mask, Quiet())
            for (y in 0 until h) for (x in 0 until w) {
                val want = if (before[y * w + x].toInt() == 1) 200 else smooth(x, y, 2)
                // At the edge of a wide hole, which is done smaller, the result mixes with its neighbour (190).
                assertTrue(abs(want - p.at(x, y, 2)) <= if (want == 200) 5 else 0, "$x $y: ${p.at(x, y, 2)} instead of $want")
            }
        }
        picture(50, 50, ::smooth).use { p ->
            assertEquals("NOTHING_TO_DO", assertFailsWith<JobError> { Repair.run(white, p, ByteArray(2500), Quiet()) }.code)
            assertEquals("INVALID_INPUT", assertFailsWith<JobError> { Repair.run(white, p, ByteArray(2500) { 1 }, Quiet()) }.code)
        }
    }

    @Test
    fun `color keeps the lightness of the photo`() {
        val none = Model { mapOf("output" to Tensor(FloatArray(2 * 512 * 512), 1, 2, 512, 512)) }
        val warm = Model { mapOf("output" to Tensor(FloatArray(2 * 512 * 512) { 20f }, 1, 2, 512, 512)) }
        picture(600, 300) { x, _, _ -> x * 255 / 600 }.use { p ->
            fun color(m: Model) = Rgb(File(folder, "color"), 600, 300, writable = true).also { Colorize.run(m, p, it, 1f, 0f, 0f, Quiet()) }
            assertEquals("NO_COLORS", assertFailsWith<JobError> { color(none) }.code, "a gray result is not a result")
            var asked = 0
            val shy = Model { x -> if (asked++ == 0) none.run(x) else warm.run(x) }
            color(shy).use { assertTrue(it.at(300, 9, 0) > p.at(300, 9, 0) + 15) }
            assertEquals(2, asked, "it looks again at a darker photo")
            color(warm).use { assertTrue(it.at(300, 9, 0) > p.at(300, 9, 0) + 15 && it.at(300, 9, 2) < p.at(300, 9, 2) - 15) }
        }
    }

    // Sound

    private fun sound(channels: Int, x: DoubleArray): File = File(folder, "sound.pcm").also { f ->
        val b = java.nio.ByteBuffer.allocate(x.size * channels * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        for (v in x) for (c in 0 until channels) b.putShort((v / (c + 1) * 32767).toInt().coerceIn(-32768, 32767).toShort())
        f.writeBytes(b.array())
    }

    private fun clean(source: File, channels: Int, s: SoundSettings, model: Model? = null): Array<FloatArray> {
        val out = ArrayList<FloatArray>()
        val n = Sound.run(model, source, channels, s, File(folder, "raw"), { x, k -> out += x.copyOf(k * channels) }, Quiet())
        val all = FloatArray(out.sumOf { it.size })
        var at = 0
        for (o in out) at += o.copyInto(all, at).let { o.size }
        assertEquals(n * channels, all.size.toLong(), "the length stays the same")
        return Array(channels) { c -> FloatArray(n.toInt()) { all[it * channels + c] } }
    }

    private val off = SoundSettings(noise = "off", normalize = false)

    private fun melody(seconds: Double = 6.0) = DoubleArray((seconds * RATE).toInt()) {
        val t = it.toDouble() / RATE
        val note = listOf(330, 440, 523, 392)[(t * 2).toInt() % 4]
        0.2 * (sin(4 * PI * t) * 4).coerceIn(0.0, 1.0) * (sin(2 * PI * note * t) + 0.4 * sin(4 * PI * note * t))
    }

    private fun quality(clean: DoubleArray, x: (Int) -> Double): Double {
        var cx = 0.0
        var cc = 0.0
        for (i in clean.indices) {
            cx += clean[i] * x(i)
            cc += clean[i] * clean[i]
        }
        var rest = 0.0
        for (i in clean.indices) rest += (x(i) - cx / cc * clean[i]).let { it * it }
        return 10 * log10(cx / cc * cx / rest)
    }

    @Test
    fun `without settings the sound stays the same`() {
        val m = melody(3.21)
        val y = clean(sound(2, m), 2, off)
        for (i in m.indices) assertTrue(abs(y[0][i] - m[i]) < 2e-4 && abs(y[1][i] - m[i] / 2) < 2e-4, "at $i")
    }

    @Test
    fun `noise, hiss and hum get weaker`() {
        val m = melody()
        val r = Random(1)
        var before = 0.0
        val faults = mapOf<String, Triple<DoubleArray, SoundSettings, Int>>(
            "noise" to Triple(DoubleArray(m.size) { r.nextGaussian() * 0.02 }, SoundSettings("gentle", normalize = false), 5),
            "hiss" to Triple(DoubleArray(m.size) { val v = r.nextGaussian(); (v - before).also { before = v } * 0.02 },
                SoundSettings("off", hiss = 1f, normalize = false), 6),
            "hum" to Triple(DoubleArray(m.size) { i -> 0.05 * (1..5).sumOf { sin(2 * PI * 50 * it * i / RATE + it) / it } },
                SoundSettings("off", hum = -1, normalize = false), 8),
        )
        for ((name, f) in faults) {
            val bad = DoubleArray(m.size) { m[it] + f.first[it] }
            val source = sound(1, bad)
            assertEquals(if (name == "hum") 50 else 0, Sound.findHum(source, 1) {}.first, name)
            val y = clean(source, 1, f.second)[0]
            val was = quality(m) { bad[it] }
            val now = quality(m) { y[it].toDouble() }
            println("$name: %.1f dB, before %.1f dB".format(now, was))
            assertTrue(now > was + f.third, name)
        }
    }

    @Test
    fun `quiet recordings become louder without clipping`() {
        val m = melody()
        val source = sound(2, DoubleArray(m.size) { m[it] * 0.05 })
        fun loudness(x: Array<FloatArray>) = Loudness(2).also { l ->
            l.add(FloatArray(x[0].size * 2) { x[it % 2][it / 2] }, x[0].size)
        }.value()!!
        assertTrue(abs(loudness(clean(source, 2, SoundSettings("off"))) + 16) < 1)
        val loud = clean(source, 2, SoundSettings("off", volume = 20f))
        assertTrue(loud.maxOf { c -> c.maxOf { abs(it) } } <= 0.8911f)
        assertTrue(clean(sound(1, DoubleArray(RATE)), 1, SoundSettings("gentle"))[0].all { abs(it) < 1e-4 }, "silence stays silent")
    }

    @Test
    fun `every sample rate becomes 48 kHz at the right speed`() {
        for (rate in listOf(8000, 11025, 22050, 32000, 44100, 48000, 96000)) {
            val r = Resampler(rate, 2)
            val x = FloatArray(rate * 2 * 2) { (0.5 * sin(2 * PI * 1000 * (it / 2) / rate) / (it % 2 + 1)).toFloat() }
            val parts = ArrayList<Float>()
            var at = 0
            while (at < rate * 2) {
                val n = minOf(1777, rate * 2 - at)
                r.run(x.copyOfRange(at * 2, (at + n) * 2), n, at + n == rate * 2).forEach(parts::add)
                at += n
            }
            assertTrue(abs(parts.size / 2 - 2 * RATE) <= 60, "$rate: ${parts.size / 2}")
            var worst = 0.0
            for (i in 500 until 2 * RATE - 500) worst = maxOf(worst, abs(parts[2 * i + 1] - 0.25 * sin(2 * PI * 1000 * i / RATE)))
            assertTrue(worst < 2e-3, "$rate: $worst")
        }
    }

    @Test
    fun `a WAV file has the right length`() {
        val f = File(folder, "a.wav")
        WavFile(f, 2).use { it.write(FloatArray(9600) { i -> if (i % 2 == 0) 0.5f else -1f }, 4800) }
        val a = javax.sound.sampled.AudioSystem.getAudioInputStream(f)
        assertEquals(Triple(4800L, 2, 48000f), Triple(a.frameLength, a.format.channels, a.format.sampleRate))
    }

    // The models that are part of the app

    @Test
    fun `the bundled photo model enlarges a photo`() {
        picture(200, 150) { x, y, c -> (128 + 90 * sin(x / 9.0) * sin(y / 7.0 + c)).toInt() }.use { p ->
            OnnxModel.open(File(bundled, "realesr-general-x4v3.onnx").readBytes(), 2, false).use { m ->
                assertTrue(Upscale.speed(m) in 0.1..5000.0)
                Upscale.run(m, p, File(folder, "raw"), File(folder, "state"), "k", 2, Quiet()).use {
                    var sum = 0.0
                    for (y in 0 until 300 step 3) for (x in 0 until 400 step 3) sum += abs(it.at(x, y, 1) - p.at(x / 2, y / 2, 1))
                    assertTrue(sum / (100 * 134) < 8, "the photo is still the same picture: ${sum / 13400}")
                }
            }
        }
    }

    @Test
    fun `the bundled sound model removes noise`() {
        val r = Random(3)
        val source = sound(1, DoubleArray((12.123 * RATE).toInt()) { r.nextGaussian() * 0.03 })
        OnnxModel.open(File(bundled, "deepfilternet3.onnx").readBytes(), 2, false).use { m ->
            val y = clean(source, 1, SoundSettings("speech", strength = 1f, normalize = false), m)[0]
            val left = sqrt(y.drop(RATE).sumOf { it.toDouble() * it } / (y.size - RATE))
            println("noise left: ${"%.4f".format(left)} of 0.03")
            assertTrue(left < 0.003)
        }
    }

    @Test
    fun `the phone gets a break`() {
        val fine = Condition(80, false, 0, 1L shl 33)
        assertEquals(Advice.GO_ON, Rules.advice(fine))
        assertEquals(Advice.COOL_DOWN, Rules.advice(Condition(80, true, 3, 1L shl 33)))
        assertEquals(Advice.PAUSE_BATTERY, Rules.advice(Condition(14, false, 0, 1L shl 33)))
        assertEquals(Advice.GO_ON, Rules.advice(Condition(14, true, 0, 1L shl 33)))
        assertEquals(Advice.PAUSE_STORAGE, Rules.advice(Condition(80, true, 0, 1000)))
        assertEquals(Advice.GO_ON, Rules.advice(Condition(null, false, 0, 1L shl 33)))
    }
}
