package app.restoreai.studio

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** One piece of work with everything needed to do it, also after the app was closed. */
class Job(val id: String, val folder: File, val spec: JSONObject) {
    val type: String = spec.getString("type")

    @Volatile var status = "queued"
    @Volatile var progress = 0.0
    @Volatile var eta: Long? = null
    @Volatile var note: String? = null
    @Volatile var error: String? = null
    @Volatile var code: String? = null
    @Volatile var output: String? = null
    @Volatile var stats: Map<String, Any?>? = null

    /** Work on the phone and work on a PC do not wait for each other. */
    val onPc get() = type == "pc_job"

    /** What the user asked for while the job runs. */
    @Volatile var stop: String? = null

    fun report(): Map<String, Any?> = mapOf(
        "id" to id, "type" to type, "status" to status, "progress" to progress, "eta" to eta, "note" to note,
        "error" to error, "error_code" to code, "output_path" to output, "stats" to stats,
    )

    fun save() {
        val part = File(folder, "state.part")
        part.writeText(JSONObject(report()).toString())
        part.renameTo(File(folder, "state.json"))
    }

    fun load() {
        val file = File(folder, "state.json")
        val s = if (file.exists()) JSONObject(file.readText()) else return
        fun text(key: String) = if (s.isNull(key)) null else s.getString(key)
        status = s.getString("status")
        progress = s.getDouble("progress")
        note = text("note")
        error = text("error")
        code = text("error_code")
        output = text("output_path")
        stats = s.optJSONObject("stats")?.let { o -> o.keys().asSequence().associateWith { plain(o.get(it)) } }
    }
}

private fun plain(v: Any?): Any? = when (v) {
    is JSONArray -> List(v.length()) { plain(v.get(it)) }
    JSONObject.NULL -> null
    else -> v
}

/** The queue. It lives as long as the process, with or without the screen of the app. */
object Jobs {
    private val main = Handler(Looper.getMainLooper())
    private val jobs = LinkedHashMap<String, Job>()
    private var root: File? = null
    private var told = 0L

    /** Called on the main thread. */
    @Volatile var listener: ((Map<String, Any?>) -> Unit)? = null

    @Synchronized
    fun open(context: Context) {
        if (root != null) return
        val folder = File(context.filesDir, "Jobs")
        folder.mkdirs()
        root = folder
        for (d in folder.listFiles().orEmpty().sortedBy { it.lastModified() }) {
            try {
                val job = Job(d.name, d, JSONObject(File(d, "job.json").readText()))
                job.load()
                if (job.status == "running" || job.status == "queued") {
                    job.status = "interrupted" // the app or the device was switched off
                    job.save()
                }
                jobs[job.id] = job
            } catch (_: Exception) {
                d.deleteRecursively() // working files without a usable description
            }
        }
    }

    @Synchronized
    fun all() = jobs.values.map(Job::report)

    /** A paused job with the same name goes on with its working files. */
    @Synchronized
    fun add(id: String, spec: JSONObject): Job {
        if (!Regex("[A-Za-z0-9_-]{1,80}").matches(id)) throw AppError("INVALID_INPUT", "This job has no usable name.")
        jobs[id]?.let { if (it.status == "running" || it.status == "queued") throw AppError("BUSY", "This job is already running.") }
        val folder = File(root!!, id).apply { mkdirs() }
        File(folder, "job.json").writeText(spec.toString())
        return Job(id, folder, spec).also {
            jobs.remove(id)
            jobs[id] = it
            it.save()
            changed(it, true)
        }
    }

    @Synchronized
    fun next(onPc: Boolean): Job? = jobs.values.firstOrNull { it.status == "queued" && it.onPc == onPc }?.also { it.status = "running" }

    @Synchronized
    fun waiting(onPc: Boolean) = jobs.values.any { it.status == "queued" && it.onPc == onPc }

    /** [how]: cancelled or interrupted (a pause that can be continued). Returns the job if it was not running. */
    @Synchronized
    fun stop(id: String, how: String): Job? {
        val job = jobs[id] ?: return null
        job.stop = how
        if (job.status == "queued" || (job.status == "interrupted" && how == "cancelled")) {
            job.status = how
            job.save()
            changed(job, true)
            return job
        }
        return null
    }

    @Synchronized
    fun pauseAll(note: String) {
        for (j in jobs.values) if (j.status == "running" || j.status == "queued") {
            j.note = note
            stop(j.id, "interrupted")
        }
    }

    /** The app has noted the end of this job, so its working files are not needed any more. */
    @Synchronized
    fun forget(id: String) {
        val job = jobs[id] ?: return
        if (job.status == "running") return
        jobs.remove(id)
        job.folder.deleteRecursively()
    }

    fun changed(job: Job, now: Boolean = false) {
        val time = System.nanoTime() / 1_000_000
        if (!now && time - told < 400) return
        told = time
        val report = job.report()
        main.post { listener?.invoke(report) }
    }
}
