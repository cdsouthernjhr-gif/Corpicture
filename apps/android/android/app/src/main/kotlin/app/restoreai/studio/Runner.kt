package app.restoreai.studio

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.os.BatteryManager
import android.os.PowerManager
import android.os.StatFs
import app.restoreai.engine.Advice
import app.restoreai.engine.Colorize
import app.restoreai.engine.Condition
import app.restoreai.engine.JobError
import app.restoreai.engine.OnnxModel
import app.restoreai.engine.Png
import app.restoreai.engine.RemoteJob
import app.restoreai.engine.Repair
import app.restoreai.engine.Rgb
import app.restoreai.engine.Rules
import app.restoreai.engine.Sound
import app.restoreai.engine.SoundSettings
import app.restoreai.engine.SoundSink
import app.restoreai.engine.Stopped
import app.restoreai.engine.Stroke
import app.restoreai.engine.Upscale
import app.restoreai.engine.WavFile
import app.restoreai.engine.Work
import org.json.JSONObject
import java.io.File
import java.io.IOException

private const val MB = 1024L * 1024

/** The loudest value of every small part, for drawing the sound. */
private class Peaks(private val samples: Long, private val channels: Int) : SoundSink {
    private val top = FloatArray(COUNT)
    private var at = 0L

    override fun write(samples: FloatArray, count: Int) {
        for (i in 0 until count) {
            val k = ((at + i) * COUNT / this.samples).coerceAtMost(COUNT - 1L).toInt()
            for (c in 0 until channels) top[k] = maxOf(top[k], kotlin.math.abs(samples[i * channels + c]))
        }
        at += count
    }

    /** Listens to what goes to another place. */
    fun of(sink: SoundSink) = SoundSink { samples, count ->
        write(samples, count)
        sink.write(samples, count)
    }

    fun list() = top.map { Math.round(it * 1000) / 1000.0 }

    private companion object {
        const val COUNT = 600
    }
}

/** Does one job from start to end. */
class Runner(private val context: Context, private val job: Job, private val show: (Job) -> Unit) : Work {
    private val began = System.nanoTime()
    private var asked = 0L
    private var from = 0.0 // which part of the bar the current step has
    private var share = 1.0
    private var stepBegan = 0L
    private var stepFrom = -1.0

    fun run() {
        job.stats = null
        Jobs.changed(job, true)
        try {
            job.save()
            check()
            when (job.type) {
                "photo_upscale", "photo_repair", "photo_colorize" -> photo()
                "audio_restore", "audio_preview" -> sound()
                "model_download" -> Download(context, job, this).run()
                "pc_job" -> onPc()
                else -> throw JobError("INVALID_INPUT", "This kind of work is not possible on Android.")
            }
            job.progress = 1.0
            job.note = null
            job.stats = mapOf("seconds" to (System.nanoTime() - began) / 1e9, "peak_ram_mb" to peakRam()) + job.stats.orEmpty()
            end("done")
        } catch (e: Stopped) {
            end(if (e.why == Stopped.Why.PAUSED) "interrupted" else "cancelled")
        } catch (_: RemoteJob.Unreachable) {
            job.note = if (cloud) {
                "The cloud cannot be reached. Check the internet connection and continue."
            } else {
                "The PC cannot be reached. Open RestoreAI Studio there, use the same Wi-Fi, and continue."
            }
            end("interrupted")
        } catch (e: JobError) {
            fail(e.code, e.message)
        } catch (e: AppError) {
            fail(e.code, e.message)
        } catch (_: OutOfMemoryError) {
            fail("INSUFFICIENT_RAM", "The device ran out of memory. Close other apps, or use the Windows app for this file.")
        } catch (e: IOException) {
            val full = StatFs(context.filesDir.path).availableBytes < 50 * MB
            fail(
                if (full) "INSUFFICIENT_STORAGE" else "FILE_DAMAGED",
                if (full) "The storage is full. Free some space and try again." else "A file could not be read or written.",
            )
        } catch (e: Exception) {
            fail("INFERENCE_FAILED", "The work stopped with an error: ${e.javaClass.simpleName}.")
        }
    }

    private fun fail(code: String, message: String?) {
        job.code = code
        job.error = message
        end("failed")
    }

    private fun end(status: String) {
        job.eta = null
        job.status = status
        if (status != "interrupted" && !(status == "failed" && job.type == "model_download")) {
            // Only a pause and a broken download keep their working files. The description stays until the app has noted the end.
            job.folder.listFiles().orEmpty().filter { it.name != "job.json" && it.name != "state.json" }.forEach(File::delete)
        }
        try {
            job.save()
        } catch (_: IOException) {
            // The storage is full. The app still learns the end from the message below.
        }
        Jobs.changed(job, true)
    }

    private fun peakRam() = File("/proc/self/status").useLines { lines ->
        lines.firstOrNull { it.startsWith("VmHWM") }?.filter(Char::isDigit)?.toLongOrNull()?.div(1024)
    }

    // Progress and breaks

    fun step(from: Double, share: Double) {
        this.from = from
        this.share = share
        stepFrom = -1.0
    }

    override fun progress(done: Long, total: Long) {
        val part = done.toDouble() / total.coerceAtLeast(1)
        val now = System.nanoTime()
        if (stepFrom < 0) {
            stepFrom = part
            stepBegan = now
        } else if (part - stepFrom > 0.02) {
            job.eta = ((now - stepBegan) / 1e9 * (1 - part) / (part - stepFrom)).toLong()
        }
        job.progress = from + share * part
        Jobs.changed(job)
        show(job)
    }

    private fun condition(): Condition {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        return Condition(
            if (level >= 0 && scale > 0) level * 100 / scale else null,
            (battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0,
            context.getSystemService(PowerManager::class.java).currentThermalStatus,
            StatFs(context.filesDir.path).availableBytes,
        )
    }

    private fun obey() {
        when (job.stop) {
            "cancelled" -> throw Stopped(Stopped.Why.CANCELLED)
            "interrupted" -> throw Stopped(Stopped.Why.PAUSED)
        }
    }

    override fun check() {
        obey()
        val now = System.nanoTime()
        if (now - asked < 5e9) return
        asked = now
        val advice = Rules.advice(condition())
        // Work on a PC needs little of the phone, so only the storage matters there.
        when (if (job.onPc && advice != Advice.PAUSE_STORAGE) Advice.GO_ON else advice) {
            Advice.GO_ON -> return
            Advice.PAUSE_BATTERY -> {
                job.note = "Paused because the battery is low. Connect the charger and continue."
                throw Stopped(Stopped.Why.PAUSED)
            }
            Advice.PAUSE_STORAGE -> {
                job.note = "Paused because the storage is almost full."
                throw Stopped(Stopped.Why.PAUSED)
            }
            Advice.COOL_DOWN -> {
                job.note = "Waiting until the device is cooler"
                job.eta = null
                Jobs.changed(job, true)
                show(job)
                do {
                    repeat(60) {
                        obey()
                        Thread.sleep(1000)
                    }
                } while (Rules.advice(condition()) == Advice.COOL_DOWN)
                job.note = null
                stepFrom = -1.0
                asked = System.nanoTime()
            }
        }
    }

    // Shared parts

    private fun needSpace(bytes: Long) {
        if (StatFs(context.filesDir.path).availableBytes < bytes + Rules.SPARE_BYTES) {
            throw JobError("INSUFFICIENT_STORAGE", "This needs about ${(bytes / MB) + 1} MB of free storage for a while. Free some space and try again.")
        }
    }

    private fun needMemory(mb: Long) {
        val memory = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
        if (memory.availMem - memory.threshold < mb * MB) {
            throw JobError("INSUFFICIENT_RAM", "This needs about $mb MB of free memory. Close other apps, or use the Windows app for this file.")
        }
    }

    private fun model(): OnnxModel {
        val m = job.spec.getJSONObject("model")
        needMemory(m.getLong("ram_mb"))
        val threads = Rules.threads(Runtime.getRuntime().availableProcessors())
        val lean = m.optBoolean("lean")
        if (m.has("asset")) return OnnxModel.open(context.assets.open("flutter_assets/${m.getString("asset")}").use { it.readBytes() }, threads, lean)
        val file = File(m.getString("path"))
        if (!file.isFile) throw JobError("MODEL_NOT_INSTALLED", "The AI model for this is not on this device. Download it first.")
        return OnnxModel.open(file.path, threads, lean)
    }

    /** A new name in the results folder. Existing files are never replaced. */
    private fun keep(part: File, tag: String, ending: String): String {
        return keepAs(part, "${File(job.spec.getString("source")).nameWithoutExtension.take(80)}_$tag", ending)
    }

    private fun keepAs(part: File, stem: String, ending: String): String {
        val folder = File(job.spec.getString("results")).apply { mkdirs() }
        var n = 1
        var file = File(folder, "$stem$ending")
        while (!file.createNewFile()) file = File(folder, "$stem (${++n})$ending")
        if (!part.renameTo(file)) {
            file.delete()
            throw IOException("rename")
        }
        return file.path
    }

    // Work on a paired PC or cloud server

    private val cloud get() = job.onPc && Pcs.isCloud(context, job.spec.getString("pc"))
    private val there get() = if (cloud) "cloud" else "PC"

    private fun remote(): RemoteJob {
        val source = File(job.spec.getString("source"))
        val id = job.spec.getString("pc")
        val request = JSONObject().put("kind", job.spec.getString("kind")).put("type", job.spec.getString("work")).put("params", job.spec.getJSONObject("params"))
        return RemoteJob(
            Pcs.get(context, id).link, job.id, source, source.name, request, job.folder, this,
            tell = {
                job.note = it
                job.eta = null
                step(0.0, 1.0)
                Jobs.changed(job, true)
                show(job)
            },
            find = { Pcs.find(context, id) },
            space = ::needSpace,
            there = there,
        )
    }

    private fun onPc() {
        if (!File(job.spec.getString("source")).isFile) throw JobError("FILE_MISSING", "The file is not on this device any more.")
        val remote = remote()
        try {
            val r = remote.run()
            val ending = File(r.name).extension.let { if (it.isEmpty()) "" else ".$it" }
            job.output = keepAs(r.file, File(r.name).nameWithoutExtension.take(90), ending)
            job.stats = mapOf("seconds" to r.seconds, "cost" to r.cost, "currency" to r.currency) + if (job.spec.getString("kind") == "audio") drawing() else emptyMap()
            quietly(remote::saved)
        } catch (e: Stopped) {
            val sending = job.note == "Checking the file" || job.note == "Sending to the $there"
            job.note = if (e.why == Stopped.Why.CANCELLED) {
                quietly(remote::cancel)
                null
            } else if (remote.pauseThere()) {
                "Paused on the $there"
            } else {
                "What the $there has begun goes on there. Continue to fetch the result.".takeUnless { sending }
            }
            throw e
        } catch (e: JobError) {
            if (e.code != "NOT_PAIRED") quietly(remote::cancel) // nothing of a failed job stays on the PC
            job.note = null
            throw e
        }
    }

    /** The shapes of the sound before and after, as for work on the phone. Without them the result is still good. */
    private fun drawing(): Map<String, Any?> = try {
        fun peaks(file: File): Pair<List<Double>, Double> {
            val input = Media.soundOf(file)
            needSpace((input.seconds * app.restoreai.engine.RATE * input.channels * 2).toLong())
            val pcm = File(job.folder, "peaks.pcm")
            val samples = Media.decode(file, pcm, 0.0, null, this)
            val peaks = Peaks(samples, input.channels)
            Media.read(pcm, input.channels, peaks)
            pcm.delete()
            return peaks.list() to samples.toDouble() / app.restoreai.engine.RATE
        }
        job.note = "Drawing the sound"
        val after = peaks(File(job.output!!))
        mapOf("peaks" to peaks(File(job.spec.getString("source"))).first, "peaks_after" to after.first, "length" to after.second)
    } catch (_: JobError) {
        emptyMap()
    } catch (_: IOException) {
        emptyMap()
    }

    /** Tells the PC that a job which is not running here is not wanted any more. */
    fun cancelOnPc() = quietly { remote().cancel() }

    /** For messages that make no difference to the result. The PC shows such work in its list, where it can be deleted. */
    private fun quietly(action: () -> Unit) {
        repeat(3) {
            try {
                return action()
            } catch (_: IOException) {
                Thread.sleep(500)
            } catch (_: JobError) {
                return
            }
        }
    }

    // Photos

    private fun decode(source: File, to: File): Rgb {
        val bitmap = try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(source)) { decoder, info, _ ->
                if (info.size.width * 1L * info.size.height > MAX_PIXELS) {
                    throw JobError("INVALID_INPUT", "This photo is larger than ${MAX_PIXELS / 1_000_000} million pixels. Use the Windows app for it.")
                }
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            }
        } catch (_: ImageDecoder.DecodeException) {
            throw JobError("FILE_DAMAGED", "This photo cannot be opened. It may be damaged.")
        }
        try {
            val w = bitmap.width
            val photo = Rgb(to, w, bitmap.height, writable = true)
            val pixels = IntArray(w)
            val row = ByteArray(w * 3)
            for (y in 0 until bitmap.height) {
                bitmap.getPixels(pixels, 0, w, 0, y, w, 1)
                for (x in 0 until w) {
                    row[x * 3] = (pixels[x] shr 16).toByte()
                    row[x * 3 + 1] = (pixels[x] shr 8).toByte()
                    row[x * 3 + 2] = pixels[x].toByte()
                }
                photo.putRow(y, 0, w, row)
            }
            return photo
        } finally {
            bitmap.recycle()
        }
    }

    private fun photo() {
        val source = File(job.spec.getString("source"))
        if (!source.isFile) throw JobError("FILE_MISSING", "The photo is not on this device any more.")
        val p = job.spec.getJSONObject("params")
        val part = File(job.folder, "result.png")
        needSpace(source.length() * 4)
        decode(source, File(job.folder, "source.rgb")).use { photo ->
            val scale = if (job.type == "photo_upscale") p.getInt("scale") else 1
            val pixels = photo.width.toLong() * scale * photo.height * scale
            if (pixels > MAX_RESULT) {
                throw JobError("INVALID_INPUT", "The result would have ${pixels / 1_000_000} million pixels. Choose a smaller size, or use the Windows app.")
            }
            needSpace(pixels * 5)
            var tag = ""
            var note = ""
            val result = when (job.type) {
                "photo_upscale" -> {
                    tag = if (scale == 1) "clean" else "x$scale"
                    note = if (scale == 1) Upscale.CLEAN_NOTE else Upscale.NOTE
                    step(0.0, 0.93)
                    model().use {
                        val key = "${source.path} ${source.length()} ${source.lastModified()}"
                        Upscale.run(it, photo, File(job.folder, "raw.rgb"), File(job.folder, "raw.state"), key, scale, this)
                    }.also { job.stats = mapOf("tiles" to Upscale.tiles(photo.width, photo.height)) }
                }
                "photo_repair" -> {
                    if (pixels > Repair.MAX_PIXELS) {
                        throw JobError("INVALID_INPUT", "Repairs on Android are possible up to 24 million pixels. Use the Windows app for this photo.")
                    }
                    tag = "repaired"
                    note = Repair.NOTE
                    val mask = Repair.mask(photo.width, photo.height, strokes(p))
                    val copy = File(job.folder, "raw.rgb")
                    photo.file.copyTo(copy, overwrite = true)
                    step(0.0, 0.95)
                    Rgb(copy, photo.width, photo.height, writable = true).also { out -> model().use { Repair.run(it, out, mask, this) } }
                }
                else -> {
                    tag = "color"
                    note = Colorize.NOTE
                    step(0.0, 0.9)
                    Rgb(File(job.folder, "raw.rgb"), photo.width, photo.height, writable = true).also { out ->
                        fun number(key: String, usual: Double) = p.optDouble(key, usual).toFloat()
                        model().use {
                            Colorize.run(it, photo, out, number("strength", 1.0), number("saturation", 0.0), number("warmth", 0.0), this)
                        }
                    }
                }
            }
            result.use {
                Png.write(it, part, note, ::check)
                Png.verify(part, it.width, it.height)
            }
            job.output = keep(part, tag, ".png")
        }
    }

    private fun strokes(p: JSONObject): List<Stroke> {
        val list = p.getJSONArray("strokes")
        return List(list.length()) { i ->
            val s = list.getJSONObject(i)
            val points = s.getJSONArray("points")
            Stroke(FloatArray(points.length()) { points.getDouble(it).toFloat() }, s.getDouble("width").toFloat(), s.optBoolean("erase"))
        }.filter { it.points.size >= 2 }
    }

    // Sound

    private fun sound() {
        val source = File(job.spec.getString("source"))
        if (!source.isFile) throw JobError("FILE_MISSING", "The recording is not on this device any more.")
        val p = job.spec.getJSONObject("params")
        val s = p.getJSONObject("sound")
        fun number(key: String) = s.optDouble(key, 0.0).toFloat()
        val settings = SoundSettings(
            s.optString("noise", "off"), number("strength"), number("hiss"), s.optInt("hum"), number("clarity"),
            s.optBoolean("normalize"), number("volume"),
        )
        val preview = job.type == "audio_preview"
        val video = p.optBoolean("into_video")
        val start = if (preview) p.getDouble("start") else 0.0
        val seconds = if (preview) PREVIEW else null
        val input = Media.soundOf(source)
        val length = minOf(input.seconds, seconds ?: input.seconds)
        if (length > Sound.MAX_SECONDS) throw JobError("INVALID_INPUT", "Recordings up to 3 hours can be restored on Android. Use the Windows app for this one.")
        needSpace(Sound.tempBytes(length, input.channels) + if (video) source.length() else 0)
        val pcm = File(job.folder, "source.pcm")
        step(0.0, 0.15)
        val samples = Media.decode(source, pcm, start, seconds, this)
        val before = Peaks(samples, input.channels)
        Media.read(pcm, input.channels, before)
        val after = Peaks(samples, input.channels)
        val wav = preview || !video && s.optString("format") == "wav"
        val part = File(job.folder, if (wav) "result.wav" else "result.m4a")
        step(0.15, 0.8)
        val model = if (settings.needsModel) model() else null
        try {
            if (wav) {
                WavFile(part, input.channels).use { Sound.run(model, pcm, input.channels, settings, File(job.folder, "clean.raw"), after.of(it), this) }
            } else {
                AacFile(part, input.channels, bitrate(s.optString("quality"))).use {
                    Sound.run(model, pcm, input.channels, settings, File(job.folder, "clean.raw"), after.of(it), this)
                    it.finish()
                }
            }
        } finally {
            model?.close()
        }
        val want = samples.toDouble() / app.restoreai.engine.RATE
        if (kotlin.math.abs(Media.soundOf(part).seconds - want) > 0.2) {
            throw JobError("OUTPUT_INVALID", "The finished sound does not have the length of the original. It was not saved.")
        }
        step(0.95, 0.05)
        var original: String? = null
        if (video) {
            val whole = File(job.folder, "result.mp4")
            Media.replaceSound(source, part, whole, this)
            job.output = keep(whole, "sound", ".mp4")
        } else {
            if (preview) {
                val untouched = File(job.folder, "before.wav")
                WavFile(untouched, input.channels).use { Media.read(pcm, input.channels, it) }
                original = keep(untouched, "original", ".wav")
            }
            job.output = keep(part, if (preview) "preview" else "restored", if (wav) ".wav" else ".m4a")
        }
        job.stats = mapOf("before" to original, "length" to want, "peaks" to before.list(), "peaks_after" to after.list())
    }

    private fun bitrate(quality: String) = when (quality) {
        "small" -> 96_000
        "standard" -> 160_000
        else -> 256_000
    }

    companion object {
        const val PREVIEW = 15.0
        private const val MAX_PIXELS = 60_000_000L
        private const val MAX_RESULT = 200_000_000L
    }
}
