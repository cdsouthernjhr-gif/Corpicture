package app.restoreai.engine

import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.crypto.Mac
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

const val BRIDGE_PORT = 47653

private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

/** A random name that nobody can guess: for this phone, and for each attempt to pair. */
fun newId() = hex(ByteArray(16).also { SecureRandom().nextBytes(it) })

private fun sha256(file: File, check: () -> Unit): String {
    val d = MessageDigest.getInstance("SHA-256")
    file.inputStream().use { input ->
        val buffer = ByteArray(1 shl 20)
        while (true) {
            check()
            val n = input.read(buffer)
            if (n < 0) return hex(d.digest())
            d.update(buffer, 0, n)
        }
    }
}

/** Where a PC can be reached in this network. */
data class Place(val host: String, val port: Int)

/** What the QR code of the PC says. */
class PairLink(val places: List<Place>, val fingerprint: String, val code: String) {
    companion object {
        fun parse(text: String): PairLink {
            val bad = JobError("INVALID_INPUT", "This is not the QR code of RestoreAI Studio on a PC.")
            if (!text.startsWith("restoreai://pair?") || text.length > 1000) throw bad
            val values = text.substringAfter('?').split('&').associate { it.substringBefore('=') to URLDecoder.decode(it.substringAfter('=', ""), "UTF-8") }
            val port = values["p"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: throw bad
            val hosts = values["a"].orEmpty().split(',').filter { Regex("[0-9A-Za-z.-]{1,253}").matches(it) }
            val fingerprint = values["f"]?.takeIf { Regex("[0-9a-f]{64}").matches(it) } ?: throw bad
            if (hosts.isEmpty()) throw JobError("PC_UNREACHABLE", "The PC is not connected to a network.")
            return PairLink(hosts.map { Place(it, port) }, fingerprint, values["c"]?.takeIf { it.length in 6..32 } ?: throw bad)
        }
    }
}

/**
 * A connection to one PC. Only the certificate with [fingerprint] is accepted, so another device with the same address
 * cannot take its place. Without a fingerprint, for pairing with a typed code, the certificate that was seen goes into
 * the proof, and the code settles whether it is the right one.
 */
class PcLink(@Volatile var place: Place, private val fingerprint: String?, private val token: String? = null) {
    @Volatile var seen: String? = null
        private set

    private val trust = object : X509TrustManager {
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, type: String?) = throw CertificateException("not used")

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, type: String?) {
            val found = hex(MessageDigest.getInstance("SHA-256").digest(chain?.firstOrNull()?.encoded ?: throw CertificateException("none")))
            val wanted = fingerprint ?: seen
            if (wanted != null && found != wanted) throw CertificateException("another certificate")
            seen = found
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }
    private val sockets = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }.socketFactory
    private val anyName = HostnameVerifier { _, _ -> true } // the certificate itself was compared, a name adds nothing

    /** An answer of the PC. Its refusals become a [JobError], a lost connection an [IOException]. */
    fun send(method: String, path: String, body: ByteArray? = null, timeout: Int = 60_000): ByteArray {
        val c = URI("https://${place.host}:${place.port}$path").toURL().openConnection(java.net.Proxy.NO_PROXY) as HttpsURLConnection
        c.sslSocketFactory = sockets
        c.hostnameVerifier = anyName
        c.requestMethod = method
        c.connectTimeout = 6_000
        c.readTimeout = timeout
        c.instanceFollowRedirects = false
        c.useCaches = false
        if (token != null) c.setRequestProperty("Authorization", "Bearer $token")
        try {
            if (body != null) {
                c.doOutput = true
                c.setRequestProperty("Content-Type", "application/octet-stream")
                c.setFixedLengthStreamingMode(body.size)
                c.outputStream.use { it.write(body) }
            }
            val code = c.responseCode
            if (code == 200) return c.inputStream.use { it.readBytes() } // read to the end, so that the connection is used again
            val answer = c.errorStream?.use { it.readBytes() }?.decodeToString().orEmpty()
            val o = try {
                JSONObject(answer)
            } catch (_: JSONException) {
                throw IOException("HTTP $code")
            }
            throw JobError(o.optString("code", "PROCESSING_FAILED"), o.optString("detail", "The PC refused this."))
        } catch (e: IOException) {
            c.disconnect()
            throw e
        } catch (e: IllegalArgumentException) {
            throw JobError("INVALID_INPUT", "This address cannot be used.")
        }
    }

    fun json(method: String, path: String, body: JSONObject? = null, timeout: Int = 60_000): JSONObject =
        JSONObject(send(method, path, body?.toString()?.encodeToByteArray(), timeout).decodeToString())

    fun about() = json("GET", "/v1/pc", timeout = 10_000)

    /** Asks what this work would mean for the PC. Nothing is started. */
    fun plan(work: JSONObject) = json("POST", "/v1/plan", work, 15_000)

    /** A cloud server deletes everything this phone has there. */
    fun deleteAll() {
        json("DELETE", "/v1/data")
    }

    /** The PC forgets this phone. */
    fun leave() {
        json("DELETE", "/v1/pc", timeout = 20_000)
    }
}

/** Pairing: [begin] tells which PC answered, the user agrees, and [finish] gives the token. See pairing.py for the proof. */
class Pairing(private val link: PcLink, private val phoneId: String, private val phoneName: String) {
    private val mine = newId()
    private var session = ""
    private var nonce = ""
    lateinit var id: String
        private set
    lateinit var name: String
        private set
    /** A server in the internet, not a PC at home. */
    var cloud = false
        private set
    val fingerprint get() = link.seen!!
    val place get() = link.place

    fun begin() {
        val a = link.json("POST", "/v1/pair", JSONObject().put("id", phoneId).put("name", phoneName).put("nonce", mine), 10_000)
        session = a.getString("session")
        nonce = a.getString("nonce")
        id = a.getString("id")
        name = a.getString("name")
        cloud = a.optBoolean("cloud")
        if (listOf(session, nonce, id).any { !Regex("[0-9a-f]{32}").matches(it) }) {
            throw JobError("PAIRING_FAILED", "The PC gave an answer that cannot be used.")
        }
    }

    fun finish(code: String): String {
        val clean = code.uppercase().filter(Char::isLetterOrDigit)
        val parts = listOf(fingerprint, id, name, phoneId, phoneName)
        val a = link.json("POST", "/v1/pair/$session", JSONObject().put("proof", proof(clean, "phone", parts)), 20_000)
        // Only the PC that made the code can answer with this.
        if (!MessageDigest.isEqual(proof(clean, "pc", parts).encodeToByteArray(), a.getString("proof").encodeToByteArray())) {
            throw JobError("PAIRING_FAILED", "This is not the PC that shows the code. Nothing was paired.")
        }
        return a.getString("token")
    }

    private fun proof(code: String, role: String, parts: List<String>): String {
        val salt = (mine + nonce).encodeToByteArray()
        val key = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(PBEKeySpec(code.toCharArray(), salt, 200_000, 256)).encoded
        val text = (listOf("restoreai-pair-1", role) + parts + listOf(mine, nonce)).joinToString("\n")
        return hex(Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(text.encodeToByteArray()))
    }
}

/** A PC that answered in this network. Its name is only a claim until it has been paired. */
data class FoundPc(val id: String, val name: String, val place: Place)

object Finder {
    /** Asks everybody in the same network and collects the answers for a moment. */
    fun search(milliseconds: Long = 2500, port: Int = BRIDGE_PORT, only: String? = null, extra: List<String> = emptyList()): List<FoundPc> {
        val question = "RESTOREAI-FIND-1".encodeToByteArray()
        val targets = LinkedHashSet<InetAddress>()
        targets += InetAddress.getByName("255.255.255.255")
        try {
            for (n in NetworkInterface.getNetworkInterfaces()) {
                if (n.isUp && !n.isLoopback) n.interfaceAddresses.mapNotNullTo(targets) { it.broadcast }
            }
        } catch (_: IOException) {
            // Some devices do not tell; the first address is enough for most networks.
        }
        extra.mapTo(targets) { InetAddress.getByName(it) }
        val found = LinkedHashMap<String, FoundPc>()
        try {
            DatagramSocket().use { s ->
                s.broadcast = true
                val ends = System.nanoTime() + milliseconds * 1_000_000
                var again = 0L
                val buffer = ByteArray(600)
                while (System.nanoTime() < ends) {
                    if (System.nanoTime() >= again) { // more than once, because such messages can get lost
                        for (t in targets) try {
                            s.send(DatagramPacket(question, question.size, t, port))
                        } catch (_: IOException) {
                            // not reachable from here
                        }
                        again = System.nanoTime() + 700_000_000
                    }
                    s.soTimeout = 200
                    val p = DatagramPacket(buffer, buffer.size)
                    try {
                        s.receive(p)
                        val o = JSONObject(String(buffer, 0, p.length))
                        val pc = FoundPc(o.getString("id"), o.getString("name").take(60), Place(p.address.hostAddress!!, o.getInt("port")))
                        found[pc.id] = pc
                        if (pc.id == only) return listOf(pc)
                    } catch (_: SocketTimeoutException) {
                        // nobody yet
                    } catch (_: JSONException) {
                        // something else that uses this port
                    }
                }
            }
        } catch (_: IOException) {
            // no network
        }
        return found.values.filter { only == null || it.id == only }
    }
}

/**
 * Work on the PC, followed from the phone: send the file, wait, fetch the result. Every step can be repeated, so a lost
 * connection, a pause or a restart of either side only costs the piece that was on its way.
 */
class RemoteJob(
    private val link: PcLink,
    private val key: String,
    private val source: File,
    private val name: String,
    private val request: JSONObject, // kind, type and params
    private val folder: File, // for the working files
    private val work: Work,
    private val tell: (String?) -> Unit,
    private val find: () -> Place?, // looks for the PC at another address
    private val patience: Long = 10 * 60_000,
    private val space: (Long) -> Unit = {},
    private val there: String = "PC", // or "cloud", for the messages
) {
    /** [cost]: what the owner of a cloud server pays for this work, if the server knows its price. */
    class Result(val file: File, val name: String, val seconds: Double, val cost: Double?, val currency: String)

    private fun path(rest: String = "") = "/v1/jobs/${URLEncoder.encode(key, "UTF-8")}$rest"

    private fun pause(milliseconds: Long) {
        val ends = System.nanoTime() + milliseconds * 1_000_000
        while (System.nanoTime() < ends) {
            work.check()
            Thread.sleep(200)
        }
    }

    private var step: String? = null

    /** Does one request, and does it again as long as only the connection is the problem. */
    private fun <T> patiently(action: () -> T): T {
        var lost = 0L
        var wait = 1000L
        while (true) {
            work.check()
            try {
                return action().also { if (lost != 0L) tell(step) }
            } catch (_: IOException) {
                if (lost == 0L) lost = System.nanoTime()
                if ((System.nanoTime() - lost) / 1_000_000 > patience) throw Unreachable()
                tell("No connection to the $there. Trying again…")
                pause(wait)
                wait = minOf(wait * 2, 15_000)
                find()?.let { link.place = it }
            }
        }
    }

    /** The PC did not answer for a long time. The work can be continued later. */
    class Unreachable : Exception()

    private fun now(text: String) {
        step = text
        tell(text)
    }

    fun run(): Result {
        now("Checking the file")
        val sum = checksum()
        val spec = JSONObject(request.toString()).put("key", key).put("name", name).put("size", source.length()).put("sha256", sum)
        var state = patiently { link.json("POST", "/v1/jobs", spec) }
        var damaged = 0
        var began = System.nanoTime()
        while (true) {
            when (state.getString("status")) {
                "uploading" -> {
                    if (state.getLong("received") == 0L && ++damaged > 3) {
                        throw JobError("DOWNLOAD_FAILED", "The file arrived damaged three times. Check the connection and try again.")
                    }
                    send(state.getLong("received"))
                    began = System.nanoTime()
                }
                "queued" -> now("Waiting for the $there")
                "running" -> {
                    now(if (state.isNull("note")) "The $there is working" else state.getString("note"))
                    work.progress((state.getDouble("progress") * 1000).toLong(), 1000)
                }
                "done" -> return fetch(state)
                "interrupted" -> if (state.optString("note") == "Paused.") {
                    now("Paused on the $there") // somebody did that there, so it waits
                } else {
                    state = patiently { link.json("POST", "/v1/jobs", spec) } // it was closed there and opened
                }
                "cancelled" -> throw JobError("PROCESSING_FAILED", if (state.isNull("error")) "The work was cancelled on the $there." else state.getString("error"))
                "delivered" -> throw JobError("NOT_FOUND", "The $there has already given back this result. Start a new job.")
                else -> throw JobError(
                    if (state.isNull("error_code")) "PROCESSING_FAILED" else state.getString("error_code"),
                    if (state.isNull("error")) "The $there could not do this work." else state.getString("error"),
                )
            }
            // Often at first, then rarely: a long video does not need the phone awake every second.
            if (state.getString("status") != "uploading") pause(if (System.nanoTime() - began < 60e9) 1000 else 5000)
            state = patiently { link.json("GET", path()) }
        }
    }

    /** Remembered next to the working files, because a long video takes a while. */
    private fun checksum(): String {
        val file = File(folder, "sum")
        val mark = "${source.length()} ${source.lastModified()}"
        val old = if (file.exists()) file.readLines() else emptyList()
        if (old.size == 2 && old[0] == mark) return old[1]
        return sha256(source, work::check).also { file.writeText("$mark\n$it") }
    }

    private fun send(from: Long) {
        now("Sending to the $there")
        val size = source.length()
        var at = from
        RandomAccessFile(source, "r").use { f ->
            while (at < size) {
                val piece = ByteArray(minOf(PIECE.toLong(), size - at).toInt())
                f.seek(at)
                f.readFully(piece)
                val got = patiently { JSONObject(link.send("PUT", path("/data?offset=$at"), piece).decodeToString()).getLong("received") }
                if (got !in 0..size) throw JobError("PROCESSING_FAILED", "The $there gave an answer that cannot be used.")
                if (got < at) return // the PC lost what it had; the state tells where to begin
                at = got
                work.progress(at, size)
            }
        }
    }

    private fun fetch(state: JSONObject): Result {
        now("Fetching the result")
        val info = state.getJSONObject("result")
        val size = info.getLong("size")
        val sum = info.getString("sha256")
        val part = File(folder, "result-${sum.take(16)}.part") // a part of another result is never continued
        if (part.length() > size) part.delete()
        space(size - part.length())
        RandomAccessFile(part, "rw").use { out ->
            while (out.length() < size) {
                val piece = patiently { link.send("GET", path("/result?offset=${out.length()}")) }
                if (piece.isEmpty() || out.length() + piece.size > size) throw JobError("OUTPUT_INVALID", "The result on the $there has changed. Try again.")
                out.seek(out.length())
                out.write(piece)
                work.progress(out.length(), size)
            }
        }
        if (sha256(part, work::check) != sum) {
            part.delete()
            throw JobError("DOWNLOAD_FAILED", "The result was damaged on the way. Continue to fetch it again.")
        }
        val given = info.getString("name").substringAfterLast('/').substringAfterLast('\\').replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_").trimStart('.').ifEmpty { "result" }
        return Result(
            part, given, state.optDouble("seconds", 0.0),
            if (state.isNull("cost")) null else state.optDouble("cost"), state.optString("currency"),
        )
    }

    /** Call this after the result was saved: the PC then deletes its copies. */
    fun saved() {
        link.send("POST", path("/received"), ByteArray(0), 20_000)
    }

    fun cancel() {
        link.send("POST", path("/cancel"), ByteArray(0), 30_000)
    }

    /** True when the PC really pauses. Other work goes on there and can be fetched later. */
    fun pauseThere(): Boolean = try {
        link.send("POST", path("/pause"), ByteArray(0), 10_000)
        true
    } catch (_: JobError) {
        false
    } catch (_: IOException) {
        false
    }

    private companion object {
        const val PIECE = 1 shl 20
    }
}
