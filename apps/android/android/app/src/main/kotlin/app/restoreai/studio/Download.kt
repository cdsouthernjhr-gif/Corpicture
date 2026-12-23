package app.restoreai.studio

import android.content.Context
import android.os.StatFs
import app.restoreai.engine.JobError
import app.restoreai.engine.Rules
import app.restoreai.engine.Work
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.MessageDigest

/** Fetches one model from the address in the model list. It can stop and go on; the finished file is checked. */
class Download(private val context: Context, private val job: Job, private val work: Work) {
    fun run() {
        val m = job.spec.getJSONObject("params")
        val url = URI(m.getString("url")).toURL()
        val size = m.getLong("size")
        val target = File(context.filesDir, "Models/${m.getString("id")}.onnx")
        if (url.protocol != "https") throw JobError("INVALID_INPUT", "This address is not safe.")
        target.parentFile!!.mkdirs()
        val part = File(job.folder, "model.part")
        if (part.length() > size) part.delete()
        if (StatFs(context.filesDir.path).availableBytes < size - part.length() + Rules.SPARE_BYTES) {
            throw JobError("INSUFFICIENT_STORAGE", "There is not enough free storage for this model (${size / 1_000_000} MB).")
        }
        var tries = 0
        while (part.length() < size) {
            val before = part.length()
            try {
                fetch(url, part, size)
            } catch (e: IOException) {
                // A lost connection: go on where it stopped, but not for ever.
                tries = if (part.length() > before) 0 else tries + 1
                if (tries >= 4) {
                    throw JobError("DOWNLOAD_FAILED", "The model could not be downloaded. Check the internet connection and try again. (${e.message?.takeIf { it.startsWith("HTTP ") } ?: e.javaClass.simpleName})")
                }
                repeat(2 * tries + 1) {
                    work.check()
                    Thread.sleep(1000)
                }
            }
        }
        if (part.length() != size || hash(part) != m.getString("sha256")) {
            part.delete()
            throw JobError("DOWNLOAD_FAILED", "The downloaded file is not the expected model and was deleted. Try again.")
        }
        if (!part.renameTo(target)) throw IOException("rename")
        job.output = target.path
    }

    private fun fetch(url: URL, part: File, size: Long) {
        val c = url.openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 20_000
            c.readTimeout = 30_000
            c.setRequestProperty("Accept-Encoding", "identity")
            if (part.length() > 0) c.setRequestProperty("Range", "bytes=${part.length()}-")
            val code = c.responseCode
            if (code != 200 && code != 206) throw IOException("HTTP $code")
            RandomAccessFile(part, "rw").use { out ->
                if (code == 200) out.setLength(0) // the server sends everything again
                out.seek(out.length())
                c.inputStream.use { input ->
                    val buffer = ByteArray(1 shl 16)
                    while (true) {
                        work.check()
                        val n = input.read(buffer)
                        if (n < 0) break
                        if (out.filePointer + n > size) throw JobError("DOWNLOAD_FAILED", "The server sent a different file. Nothing was installed.")
                        out.write(buffer, 0, n)
                        work.progress(out.filePointer, size)
                    }
                }
            }
        } finally {
            c.disconnect()
        }
    }

    private fun hash(file: File): String {
        val d = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(1 shl 20)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                d.update(buffer, 0, n)
            }
        }
        return d.digest().joinToString("") { "%02x".format(it) }
    }
}
