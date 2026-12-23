package app.restoreai.engine

import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.util.zip.CRC32
import java.util.zip.DataFormatException
import java.util.zip.Deflater
import java.util.zip.Inflater

/** PNG files of any size, written and checked row by row. */
object Png {
    private val SIGN = byteArrayOf(0x89.toByte(), 80, 78, 71, 13, 10, 26, 10)

    fun write(picture: Rgb, to: File, note: String, check: () -> Unit) {
        val deflater = Deflater(4)
        try {
            DataOutputStream(to.outputStream().buffered(1 shl 16)).use { out ->
                out.write(SIGN)
                val head = java.nio.ByteBuffer.allocate(13).putInt(picture.width).putInt(picture.height)
                    .put(8).put(2).put(0).put(0).put(0)
                chunk(out, "IHDR", head.array(), 13)
                text(out, "Software", "RestoreAI Studio")
                text(out, "Comment", note)
                val n = picture.width * 3
                val row = ByteArray(n)
                val above = ByteArray(n)
                val line = ByteArray(n + 1)
                val packed = ByteArray(1 shl 16)
                fun drain() {
                    while (true) {
                        val k = deflater.deflate(packed)
                        if (k == 0) break
                        chunk(out, "IDAT", packed, k)
                    }
                }
                for (y in 0 until picture.height) {
                    picture.row(y, 0, picture.width, row)
                    line[0] = 4 // Paeth: small files for photos
                    for (i in 0 until n) {
                        val a = if (i >= 3) row[i - 3].toInt() and 255 else 0
                        val b = above[i].toInt() and 255
                        val c = if (i >= 3) above[i - 3].toInt() and 255 else 0
                        line[i + 1] = (row[i] - paeth(a, b, c)).toByte()
                    }
                    row.copyInto(above)
                    deflater.setInput(line)
                    while (!deflater.needsInput()) {
                        val k = deflater.deflate(packed)
                        if (k > 0) chunk(out, "IDAT", packed, k) else break
                    }
                    if (y % 64 == 0) check()
                }
                deflater.finish()
                drain()
                chunk(out, "IEND", ByteArray(0), 0)
            }
        } finally {
            deflater.end()
        }
    }

    private fun paeth(a: Int, b: Int, c: Int): Int {
        val p = a + b - c
        val pa = kotlin.math.abs(p - a)
        val pb = kotlin.math.abs(p - b)
        val pc = kotlin.math.abs(p - c)
        return if (pa <= pb && pa <= pc) a else if (pb <= pc) b else c
    }

    private fun text(out: DataOutputStream, key: String, value: String) {
        val b = "$key\u0000$value".toByteArray(Charsets.ISO_8859_1)
        chunk(out, "tEXt", b, b.size)
    }

    private fun chunk(out: DataOutputStream, name: String, data: ByteArray, n: Int) {
        val type = name.toByteArray(Charsets.US_ASCII)
        val crc = CRC32().apply { update(type); update(data, 0, n) }
        out.writeInt(n)
        out.write(type)
        out.write(data, 0, n)
        out.writeInt(crc.value.toInt())
    }

    /** Reads the whole file back. Throws when anything of the picture is missing or wrong. */
    fun verify(file: File, width: Int, height: Int) {
        val inflater = Inflater()
        var pixels = 0L
        try {
            DataInputStream(BufferedInputStream(file.inputStream(), 1 shl 16)).use { input ->
                val sign = ByteArray(8).also(input::readFully)
                if (!sign.contentEquals(SIGN)) throw IOException("sign")
                val plain = ByteArray(1 shl 16)
                while (true) {
                    val n = input.readInt()
                    if (n < 0 || n > 1 shl 20) throw IOException("size")
                    val type = ByteArray(4).also(input::readFully)
                    val data = ByteArray(n).also(input::readFully)
                    val crc = CRC32().apply { update(type); update(data) }
                    if (crc.value.toInt() != input.readInt()) throw IOException("crc")
                    when (String(type, Charsets.US_ASCII)) {
                        "IHDR" -> java.nio.ByteBuffer.wrap(data).let {
                            if (it.getInt() != width || it.getInt() != height) throw IOException("dimensions")
                        }
                        "IDAT" -> {
                            inflater.setInput(data)
                            while (!inflater.needsInput() && !inflater.finished()) pixels += inflater.inflate(plain)
                        }
                        "IEND" -> break
                    }
                }
            }
            if (!inflater.finished() || pixels != (width * 3L + 1) * height) throw IOException("length")
        } catch (e: Exception) {
            if (e !is IOException && e !is EOFException && e !is DataFormatException) throw e
            throw JobError("OUTPUT_INVALID", "The result was damaged while it was saved. Try again.")
        } finally {
            inflater.end()
        }
    }
}
