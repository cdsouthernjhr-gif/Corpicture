package app.restoreai.engine

import java.io.Closeable
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.min

/** A picture kept in a file, three bytes per pixel, so that large photos do not fill the memory. */
class Rgb(val file: File, val width: Int, val height: Int, writable: Boolean = false) : Closeable {
    private val raf = RandomAccessFile(file, if (writable) "rw" else "r")
    private val channel = raf.channel
    val bytes = width * 3L * height

    init {
        if (writable && raf.length() != bytes) raf.setLength(bytes)
        if (raf.length() != bytes) {
            raf.close()
            throw JobError("FILE_DAMAGED", "The working copy of the photo is incomplete.")
        }
    }

    /** Reads pixels of one row. They must lie inside the picture. */
    fun row(y: Int, x: Int, count: Int, into: ByteArray, at: Int = 0) {
        val b = ByteBuffer.wrap(into, at, count * 3)
        var pos = (y.toLong() * width + x) * 3
        while (b.hasRemaining()) {
            val n = channel.read(b, pos)
            if (n < 0) throw JobError("FILE_DAMAGED", "The working copy of the photo is incomplete.")
            pos += n
        }
    }

    fun putRow(y: Int, x: Int, count: Int, from: ByteArray, at: Int = 0) {
        val b = ByteBuffer.wrap(from, at, count * 3)
        var pos = (y.toLong() * width + x) * 3
        while (b.hasRemaining()) pos += channel.write(b, pos)
    }

    fun flush() = channel.force(false)

    override fun close() = raf.close()

    companion object {
        /** A place outside a picture of n pixels is mirrored back into it. */
        fun mirror(i: Int, n: Int): Int {
            val m = Math.floorMod(i, 2 * n)
            return if (m < n) m else 2 * n - 1 - m
        }
    }

    /**
     * Makes a square part smaller by averaging: [size] pixels from (x, y) become [to] pixels.
     * Places outside the picture are mirrored. The answer has values from 0 to 255, colour by colour (3, to, to).
     */
    fun shrink(x: Int, y: Int, sizeX: Int, sizeY: Int, to: Int): FloatArray {
        val out = FloatArray(3 * to * to)
        val row = ByteArray(width * 3)
        val line = FloatArray(3 * to)
        val columns = Shares(sizeX, to)
        val rows = Shares(sizeY, to)
        var loaded = -1
        for (j in 0 until to) {
            for (k in rows.first[j]..rows.last[j]) {
                val from = mirror(y + k, height)
                if (from != loaded) {
                    row(from, 0, width, row)
                    loaded = from
                }
                line.fill(0f)
                for (i in 0 until to) {
                    var r = 0f
                    var g = 0f
                    var b = 0f
                    for (c in columns.first[i]..columns.last[i]) {
                        val w = columns.share(i, c)
                        val p = mirror(x + c, width) * 3
                        r += w * (row[p].toInt() and 255)
                        g += w * (row[p + 1].toInt() and 255)
                        b += w * (row[p + 2].toInt() and 255)
                    }
                    line[i] = r
                    line[to + i] = g
                    line[2 * to + i] = b
                }
                val w = rows.share(j, k)
                for (c in 0 until 3) for (i in 0 until to) out[(c * to + j) * to + i] += w * line[c * to + i]
            }
        }
        return out
    }

    /** How much each of [from] pixels counts for each of [to] larger ones. */
    private class Shares(from: Int, to: Int) {
        private val step = from.toDouble() / to
        val first = IntArray(to) { floor(it * step + 1e-9).toInt() }
        val last = IntArray(to) { min(from, ceil((it + 1) * step - 1e-9).toInt()) - 1 }

        fun share(i: Int, k: Int): Float {
            val a = maxOf(i * step, k.toDouble())
            val b = minOf((i + 1) * step, k + 1.0)
            return ((b - a) / step).toFloat()
        }
    }
}
