package app.restoreai.engine

import java.io.File
import java.io.IOException

/** Real-ESRGAN in tiles. Finished rows of tiles are kept, so the work can stop and go on later. */
object Upscale {
    const val NOTE = "Photo enlarged by AI (Real-ESRGAN). Fine detail may differ from the original."
    const val CLEAN_NOTE = "Photo cleaned by AI (Real-ESRGAN). Fine detail may differ from the original."
    private const val NET = 4 // the model always makes pictures four times as large
    private const val PAD = 16 // seen around each tile, so that no borders show
    const val TILE = 192

    fun tiles(width: Int, height: Int, tile: Int = TILE): Int {
        val core = tile - 2 * PAD
        return ((width + core - 1) / core) * ((height + core - 1) / core)
    }

    /** Seconds for a million pixels of a source photo on this device, measured with one tile. */
    fun speed(model: Model): Double {
        val t = TILE.toLong()
        val input = mapOf("input" to Tensor(FloatArray(3 * TILE * TILE) { (it % 251) / 251f }, 1, 3, t, t))
        model.run(input) // the first run is slower
        val began = System.nanoTime()
        model.run(input)
        val core = TILE - 2 * PAD
        return (System.nanoTime() - began) / 1e9 / (core * core) * 1e6
    }

    /** Writes the result to [raw]. [key] names the source: other work in the folder is not continued. */
    fun run(model: Model, source: Rgb, raw: File, state: File, key: String, scale: Int, work: Work, tile: Int = TILE): Rgb {
        if (scale !in listOf(1, 2, 4)) throw JobError("INVALID_INPUT", "This size is not supported on Android.")
        val w = source.width
        val h = source.height
        val core = tile - 2 * PAD
        val cols = (w + core - 1) / core
        val rows = (h + core - 1) / core
        val total = cols.toLong() * rows
        val name = "$key $w $h $scale $tile"
        var done = 0
        try {
            val saved = state.readLines()
            if (saved[0] == name && raw.length() == w.toLong() * scale * h * scale * 3) done = saved[1].toInt()
        } catch (_: IOException) {
        } catch (_: IndexOutOfBoundsException) {
        } catch (_: NumberFormatException) {
        }
        if (done == 0) raw.delete()
        val out = Rgb(raw, w * scale, h * scale, writable = true)
        try {
            val line = ByteArray(tile * 3)
            val whole = ByteArray(w * 3)
            val input = FloatArray(3 * tile * tile)
            val pieces = ByteArray(core * scale * 3)
            val step = NET / scale // model pixels per result pixel
            for (i in done until total.toInt()) {
                work.check()
                val y = i / cols * core
                val x = i % cols * core
                for (ty in 0 until tile) {
                    val sy = Rgb.mirror(y + ty - PAD, h)
                    if (x >= PAD && x - PAD + tile <= w) {
                        source.row(sy, x - PAD, tile, line)
                    } else {
                        source.row(sy, 0, w, whole)
                        for (tx in 0 until tile) {
                            val sx = Rgb.mirror(x + tx - PAD, w) * 3
                            whole.copyInto(line, tx * 3, sx, sx + 3)
                        }
                    }
                    for (tx in 0 until tile) for (c in 0 until 3) {
                        input[(c * tile + ty) * tile + tx] = (line[tx * 3 + c].toInt() and 255) / 255f
                    }
                }
                val t = tile.toLong()
                val result = model.run(mapOf("input" to Tensor(input, 1, 3, t, t))).values.first().data
                val side = tile * NET
                if (result.size != 3 * side * side) throw JobError("INFERENCE_FAILED", "The AI model gave an unexpected answer.")
                val ch = minOf(core, h - y) * scale
                val cw = minOf(core, w - x) * scale
                for (oy in 0 until ch) {
                    for (ox in 0 until cw) for (c in 0 until 3) {
                        var sum = 0f
                        for (dy in 0 until step) {
                            val at = (c * side + PAD * NET + oy * step + dy) * side + PAD * NET + ox * step
                            for (dx in 0 until step) sum += result[at + dx].coerceIn(0f, 1f)
                        }
                        pieces[ox * 3 + c] = (sum / (step * step) * 255 + 0.5f).toInt().toByte()
                    }
                    out.putRow(y * scale + oy, x * scale, cw, pieces)
                }
                if ((i + 1) % cols == 0 || i + 1 == total.toInt()) {
                    out.flush()
                    save(state, "$name\n${i + 1}")
                }
                work.progress(i + 1L, total)
            }
            return out
        } catch (e: Throwable) {
            out.close()
            throw e
        }
    }

    private fun save(file: File, text: String) {
        val part = File(file.path + ".part")
        part.writeText(text)
        if (!part.renameTo(file)) throw IOException("rename")
    }
}
