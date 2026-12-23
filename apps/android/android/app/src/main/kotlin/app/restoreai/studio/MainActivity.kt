package app.restoreai.studio

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.content.ContentValues
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Size
import app.restoreai.engine.Finder
import app.restoreai.engine.JobError
import app.restoreai.engine.OnnxModel
import app.restoreai.engine.PairLink
import app.restoreai.engine.Pairing
import app.restoreai.engine.PcLink
import app.restoreai.engine.Place
import app.restoreai.engine.Rules
import app.restoreai.engine.Upscale
import com.google.zxing.client.android.Intents
import com.journeyapps.barcodescanner.CaptureActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

private const val PICK = 7001
private const val SCAN = 7002
private const val SPARE_BYTES = 200L * 1024 * 1024

class AppError(val code: String, message: String) : Exception(message)

/** Everything that needs Android itself: device facts, choosing, copying and measuring files. */
class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val network = Executors.newSingleThreadExecutor() // a PC that does not answer must not hold up the rest
    private var picking: MethodChannel.Result? = null
    private var scanning: MethodChannel.Result? = null
    private var pairing: Pairing? = null
    private var code: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "restoreai/device").setMethodCallHandler(::handle)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "restoreai/jobs").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                Jobs.listener = events::success
            }

            override fun onCancel(arguments: Any?) {
                Jobs.listener = null
            }
        })
    }

    override fun onDestroy() {
        Jobs.listener = null // the work itself goes on in its service
        worker.shutdown() // a copy that is running may finish
        network.shutdown()
        super.onDestroy()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "folders" -> result.success(
                mapOf("files" to filesDir.path, "cache" to cacheDir.path, "database" to getDatabasePath("x").parent),
            )
            "capabilities" -> run(result) { capabilities() }
            "pick" -> pick(call, result)
            "importUri" -> run(result) { copyIn(Uri.parse(call.argument<String>("uri")!!)) }
            "mediaInfo" -> run(result) { mediaInfo(call.argument("path")!!, call.argument("kind")!!) }
            "thumbnail" -> run(result) { thumbnail(call.argument("path")!!, call.argument("to")!!) }
            "export" -> run(result) {
                export(call.argument("path")!!, call.argument("name")!!, call.argument("mime")!!)
            }
            "jobs" -> run(result) {
                Jobs.open(applicationContext)
                Jobs.all()
            }
            "startJob" -> run(result) {
                Jobs.open(applicationContext)
                val spec = JSONObject(call.argument<String>("spec")!!)
                if (spec.has("pc") && Pcs.isCloud(applicationContext, spec.getString("pc")) && spec.optString("consent").isEmpty()) {
                    throw AppError("CONSENT_MISSING", "Agree to send this file to the cloud first.")
                }
                val job = Jobs.add(call.argument("id")!!, spec)
                try {
                    work()
                } catch (e: Exception) {
                    Jobs.stop(job.id, "interrupted") // Android does not allow it right now
                    throw AppError("DEVICE_ERROR", "Android did not allow the work to start. Open the app and continue it.")
                }
            }
            "stopJob" -> run(result) {
                Jobs.open(applicationContext)
                val keep = call.argument<Boolean>("keep") == true
                val idle = Jobs.stop(call.argument("id")!!, if (keep) "interrupted" else "cancelled")
                if (idle?.onPc == true && !keep) network.execute { Runner(applicationContext, idle) {}.cancelOnPc() }
            }
            "forgetJob" -> run(result) {
                Jobs.open(applicationContext)
                Jobs.forget(call.argument("id")!!)
            }
            "scan" -> scan(result)
            "pcs" -> run(result) { Pcs.list(applicationContext) }
            "pcSearch" -> run(result, network) {
                Finder.search().map { mapOf("id" to it.id, "name" to it.name, "host" to it.place.host, "port" to it.place.port) }
            }
            "pcPairBegin" -> run(result, network) { beginPairing(call) }
            "pcPairFinish" -> run(result, network) { finishPairing(call.argument("code")) }
            "pcAbout" -> run(result, network) { Pcs.ask(applicationContext, call.argument("id")!!, PcLink::about).toString() }
            "pcPlan" -> run(result, network) {
                val work = JSONObject(call.argument<String>("work")!!)
                Pcs.ask(applicationContext, call.argument("id")!!) { it.plan(work) }.toString()
            }
            "speedTest" -> run(result) {
                val model = assets.open("flutter_assets/${call.argument<String>("asset")}").use { it.readBytes() }
                OnnxModel.open(model, Rules.threads(Runtime.getRuntime().availableProcessors()), false).use(Upscale::speed)
            }
            "cloudDelete" -> run(result, network) { Pcs.ask(applicationContext, call.argument("id")!!, PcLink::deleteAll) }
            "pcRemove" -> run(result, network) {
                val id: String = call.argument("id")!!
                try {
                    Pcs.ask(applicationContext, id, PcLink::leave)
                    true
                } catch (_: IOException) {
                    false // the PC is off; the user is told to remove the phone there too
                } catch (_: JobError) {
                    true // the PC had already removed it
                } finally {
                    Pcs.remove(applicationContext, id)
                }
            }
            else -> result.notImplemented()
        }
    }

    // Windows PCs

    private fun scan(result: MethodChannel.Result) {
        if (scanning != null) return result.error("BUSY", "The camera is already open.", null)
        scanning = result
        @Suppress("DEPRECATION")
        startActivityForResult(
            Intent(this, CaptureActivity::class.java).setAction(Intents.Scan.ACTION)
                .putExtra(Intents.Scan.FORMATS, "QR_CODE")
                .putExtra(Intents.Scan.BEEP_ENABLED, false)
                .putExtra(Intents.Scan.ORIENTATION_LOCKED, false)
                .putExtra(Intents.Scan.PROMPT_MESSAGE, "Point the camera at the QR code"),
            SCAN,
        )
    }

    /** From a QR code, or with the address of a PC and a code the user types later. Tells which PC answered. */
    private fun beginPairing(call: MethodCall): Map<String, Any?> {
        val link = call.argument<String>("link")?.let(PairLink::parse)
        val places = link?.places ?: listOf(Place(call.argument("host")!!, call.argument("port")!!))
        code = link?.code
        pairing = null
        var problem: IOException? = null
        for (place in places) {
            val p = Pairing(PcLink(place, link?.fingerprint), Pcs.phoneId(applicationContext), Pcs.phoneName(applicationContext))
            try {
                p.begin()
            } catch (e: IOException) {
                problem = e
                continue
            }
            pairing = p
            return mapOf("id" to p.id, "name" to p.name, "host" to place.host, "cloud" to p.cloud)
        }
        throw problem!!
    }

    private fun finishPairing(typed: String?) {
        val p = pairing ?: throw AppError("PAIRING_FAILED", "Start pairing again.")
        pairing = null
        val token = p.finish(code ?: typed ?: "")
        Pcs.add(applicationContext, p.id, p.name, p.fingerprint, p.place, token, p.cloud)
    }

    /** The work goes on when the app is left. The notification that shows it needs a permission since Android 13. */
    private fun work() {
        main.post {
            if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0) // refused: the work is done all the same
            }
        }
        WorkService.start(applicationContext)
    }

    private fun run(result: MethodChannel.Result, on: java.util.concurrent.Executor = worker, work: () -> Any?) {
        on.execute {
            try {
                val value = work()
                main.post { result.success(if (value == Unit) null else value) }
            } catch (e: AppError) {
                main.post { result.error(e.code, e.message, null) }
            } catch (e: JobError) {
                main.post { result.error(e.code, e.message, null) }
            } catch (e: IOException) {
                main.post {
                    if (on === network) {
                        result.error("PC_UNREACHABLE", "The PC does not answer. Open RestoreAI Studio there and use the same Wi-Fi.", null)
                    } else {
                        result.error("DEVICE_ERROR", "A file could not be read or written.", null)
                    }
                }
            } catch (e: Exception) {
                main.post { result.error("DEVICE_ERROR", "Android reported a problem: ${e.javaClass.simpleName}.", null) }
            }
        }
    }

    // Choosing files

    private fun pick(call: MethodCall, result: MethodChannel.Result) {
        if (picking != null) return result.error("BUSY", "The file picker is already open.", null)
        val types = call.argument<List<String>>("types")!!
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(types.singleOrNull() ?: "*/*")
            .putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.argument<Boolean>("multiple") ?: false)
        picking = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK)
        } catch (_: android.content.ActivityNotFoundException) {
            picking = null
            result.error("NO_PICKER", "This device has no app for choosing files.", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == SCAN) {
            val asked = scanning
            scanning = null
            if (data?.getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false) == true) {
                asked?.error("NO_CAMERA", "Android did not allow the camera. Choose the PC from the list and type its code instead.", null)
            } else {
                asked?.success(if (resultCode == Activity.RESULT_OK) data?.getStringExtra(Intents.Scan.RESULT) else null)
            }
            return
        }
        if (requestCode != PICK) {
            @Suppress("DEPRECATION")
            return super.onActivityResult(requestCode, resultCode, data)
        }
        val result = picking ?: return
        picking = null
        if (resultCode != Activity.RESULT_OK || data == null) return result.success(emptyList<Any>())
        val clip = data.clipData
        val uris = if (clip != null) (0 until clip.itemCount).map { clip.getItemAt(it).uri } else listOfNotNull(data.data)
        run(result) { uris.map(::copyIn) }
    }

    /** Copies a chosen file into the app, piece by piece. The original is only read. */
    private fun copyIn(uri: Uri): Map<String, Any?> {
        var name = "file"
        var size = -1L
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) {
                name = it.getString(0) ?: name
                if (!it.isNull(1)) size = it.getLong(1)
            }
        }
        name = name.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_").takeLast(120).trimStart('.').ifBlank { "file" }
        val free = StatFs(filesDir.path).availableBytes
        if (size > free - SPARE_BYTES) {
            throw AppError("DISK_FULL", "There is not enough free space to import this file.")
        }
        val folder = File(filesDir, "Originals/${UUID.randomUUID()}")
        val target = File(folder, name)
        val part = File(folder, "$name.part")
        try {
            if (!folder.mkdirs()) throw IOException("mkdirs")
            val input = contentResolver.openInputStream(uri) ?: throw AppError("FILE_MISSING", "This file cannot be read.")
            input.use { from ->
                part.outputStream().use { to ->
                    val buffer = ByteArray(1 shl 20)
                    var copied = 0L
                    while (true) {
                        val n = from.read(buffer)
                        if (n < 0) break
                        to.write(buffer, 0, n)
                        copied += n
                        // Some providers do not say how large the file is.
                        if (copied > free - SPARE_BYTES) {
                            throw AppError("DISK_FULL", "There is not enough free space to import this file.")
                        }
                    }
                    to.fd.sync()
                }
            }
            if (size >= 0 && part.length() != size) throw AppError("FILE_DAMAGED", "The file could not be copied completely.")
            if (!part.renameTo(target)) throw IOException("rename")
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw if (e is AppError) e else AppError("FILE_MISSING", "This file cannot be read.")
        }
        return mapOf("path" to target.path, "name" to name, "size" to target.length(), "mime" to contentResolver.getType(uri))
    }

    // Measuring files

    private fun mediaInfo(path: String, kind: String): Map<String, Any?> {
        if (kind == "photo") {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, o)
            if (o.outWidth <= 0) throw AppError("FILE_DAMAGED", "This photo cannot be opened. It may be damaged.")
            val turned = ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) in 5..8
            return mapOf(
                "width" to if (turned) o.outHeight else o.outWidth,
                "height" to if (turned) o.outWidth else o.outHeight,
            )
        }
        val out = mutableMapOf<String, Any?>()
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(path)
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/") && "codec" !in out) {
                    out["codec"] = mime.removePrefix("video/")
                    if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) out["frame_rate"] = f.getInteger(MediaFormat.KEY_FRAME_RATE)
                } else if (mime.startsWith("audio/") && "audio" !in out) {
                    out["audio"] = mime.removePrefix("audio/")
                    if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE)) out["sample_rate"] = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) out["channels"] = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                }
            }
        } catch (_: IOException) {
            throw AppError("FILE_DAMAGED", "This file cannot be opened. It may be damaged, or Android does not know its format.")
        } finally {
            extractor.release()
        }
        if ((if (kind == "video") "codec" else "audio") !in out) {
            throw AppError("FILE_DAMAGED", if (kind == "video") "This file has no video in it." else "This file has no sound in it.")
        }
        val meta = MediaMetadataRetriever()
        try {
            meta.setDataSource(path)
            fun number(key: Int) = meta.extractMetadata(key)?.toLongOrNull()
            out["seconds"] = (number(MediaMetadataRetriever.METADATA_KEY_DURATION) ?: 0) / 1000.0
            if (kind == "video") {
                val w = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                val h = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                val turned = (number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) ?: 0) % 180 != 0L
                out["width"] = if (turned) h else w
                out["height"] = if (turned) w else h
                out["frames"] = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)
            }
        } finally {
            meta.release()
        }
        return out
    }

    private fun thumbnail(path: String, to: String): String {
        val bitmap = ThumbnailUtils.createVideoThumbnail(File(path), Size(640, 640), null)
        val part = File("$to.part")
        part.parentFile?.mkdirs()
        part.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        bitmap.recycle()
        if (!part.renameTo(File(to))) throw IOException("rename")
        return to
    }

    /** Puts a copy in Download/RestoreAI, where every app can find it. Android numbers equal names. */
    private fun export(path: String, name: String, mime: String): Map<String, Any?> {
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/RestoreAI")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw AppError("WRITE_FAILED", "The file could not be saved.")
        try {
            val source = File(path)
            val written = contentResolver.openOutputStream(uri)!!.use { to -> source.inputStream().use { it.copyTo(to, 1 shl 20) } }
            if (written != source.length()) throw IOException("size")
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        } catch (_: Exception) {
            contentResolver.delete(uri, null, null) // the unfinished copy made here
            throw AppError("WRITE_FAILED", "The file could not be saved. Check the free space.")
        }
        val saved = contentResolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
        return mapOf("uri" to uri.toString(), "name" to (saved ?: name))
    }

    // The device

    private fun capabilities(): Map<String, Any?> {
        val activity = getSystemService(ActivityManager::class.java)
        val memory = ActivityManager.MemoryInfo().also(activity::getMemoryInfo)
        val disk = StatFs(filesDir.path)
        val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val power = getSystemService(PowerManager::class.java)
        return mapOf(
            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "android" to Build.VERSION.RELEASE,
            "api" to Build.VERSION.SDK_INT,
            "chip" to if (Build.VERSION.SDK_INT >= 31 && Build.SOC_MODEL != Build.UNKNOWN) {
                "${Build.SOC_MANUFACTURER} ${Build.SOC_MODEL}"
            } else {
                null
            },
            "abi" to Build.SUPPORTED_ABIS.firstOrNull(),
            "cores" to Runtime.getRuntime().availableProcessors(),
            "ram_bytes" to memory.totalMem,
            "ram_free_bytes" to memory.availMem,
            "ram_threshold_bytes" to memory.threshold,
            "low_ram_device" to activity.isLowRamDevice,
            "disk_free_bytes" to disk.availableBytes,
            "disk_bytes" to disk.totalBytes,
            "battery_percent" to if (level >= 0 && scale > 0) level * 100 / scale else null,
            "charging" to ((battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0),
            "power_saver" to power.isPowerSaveMode,
            "thermal_status" to power.currentThermalStatus,
        )
    }
}
