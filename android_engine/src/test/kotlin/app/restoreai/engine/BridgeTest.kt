package app.restoreai.engine

import org.json.JSONObject
import org.junit.jupiter.api.Assumptions.assumeTrue
import java.awt.image.BufferedImage
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.imageio.ImageIO
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** A Wi-Fi that breaks: it passes everything on, and cuts each connection after some bytes. */
private class BadWifi(private val to: Int) : AutoCloseable {
    private val server = ServerSocket(0)
    val port get() = server.localPort
    val off = AtomicBoolean()
    val cuts = AtomicInteger() // how many more connections are cut
    val made = AtomicInteger()

    init {
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val a = try { server.accept() } catch (_: IOException) { return@thread }
                made.incrementAndGet()
                if (off.get()) { a.close(); continue }
                val b = Socket("127.0.0.1", to)
                val left = if (cuts.getAndUpdate { maxOf(0, it - 1) } > 0) 400_000L else Long.MAX_VALUE
                pass(a, b, left)
                pass(b, a, left)
            }
        }
    }

    private fun pass(from: Socket, to: Socket, limit: Long) = thread(isDaemon = true) {
        var left = limit
        val buffer = ByteArray(8192)
        try {
            while (left > 0 && !off.get()) {
                val n = from.getInputStream().read(buffer)
                if (n < 0) break
                to.getOutputStream().write(buffer, 0, n)
                left -= n
            }
        } catch (_: IOException) {
        }
        from.close()
        to.close()
    }

    override fun close() = server.close()
}

/** The phone side against the real Windows backend. tests/bridge_pc.sh starts one and names it in RESTOREAI_BRIDGE. */
class BridgeTest {
    private val folder: File = kotlin.io.path.createTempDirectory("bridge").toFile()
    private val pc = System.getenv("RESTOREAI_BRIDGE").orEmpty().split(' ')
    private val told = ArrayList<String>()

    @BeforeTest
    fun started() = assumeTrue(pc.size == 2, "no backend was started for this test")

    @AfterTest
    fun clean() {
        folder.deleteRecursively()
    }

    /** What the user does on the PC. */
    private fun onPc(method: String, path: String, body: String? = null): String {
        val c = URI("http://127.0.0.1:${pc[0]}$path").toURL().openConnection() as HttpURLConnection
        c.requestMethod = method
        c.setRequestProperty("x-restoreai-token", pc[1])
        if (body != null) {
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.outputStream.use { it.write(body.toByteArray()) }
        }
        return (if (c.responseCode < 400) c.inputStream else c.errorStream).readBytes().decodeToString()
    }

    private fun pairing(): PairLink {
        onPc("PUT", "/bridge", """{"enabled": true}""")
        return PairLink.parse(JSONObject(onPc("POST", "/bridge/pairing")).getJSONObject("pairing").getString("link"))
    }

    private val phone = newId()

    private fun pair(link: PairLink = pairing(), place: Place = Place("127.0.0.1", link.places[0].port)): PcLink {
        val p = Pairing(PcLink(place, link.fingerprint), phone, "Telefon é")
        p.begin()
        return PcLink(place, link.fingerprint, p.finish(link.code))
    }

    private fun photo(size: Int): File {
        val im = BufferedImage(size, size, BufferedImage.TYPE_INT_RGB)
        val r = java.util.Random(1)
        for (y in 0 until size) for (x in 0 until size) im.setRGB(x, y, r.nextInt(1 shl 24)) // does not compress, so the file is large
        return File(folder, "Ibu & ayah.png").also { ImageIO.write(im, "png", it) }
    }

    private fun job(link: PcLink, file: File, work: Work = Free, key: String = "job-${newId()}", patience: Long = 60_000, find: () -> Place? = { null }) =
        RemoteJob(
            link, key, file, file.name, JSONObject("""{"kind":"photo","type":"photo_edit","params":{"brightness":0.1}}"""),
            folder, work, { told += it ?: "" }, find, patience,
        )

    private object Free : Work {
        override fun progress(done: Long, total: Long) = Unit
        override fun check() = Unit
    }

    @Test
    fun `a wrong code or another PC is refused`() {
        val link = pairing()
        val place = Place("127.0.0.1", link.places[0].port)
        val p = Pairing(PcLink(place, link.fingerprint), phone, "Phone")
        p.begin()
        assertEquals("PAIRING_FAILED", assertFailsWith<JobError> { p.finish("AAAAAAAA") }.code)
        assertFailsWith<IOException> { Pairing(PcLink(place, "0".repeat(64)), phone, "Phone").begin() } // another certificate
        val typed = Pairing(PcLink(place, null), phone, "Phone") // the code typed by hand, with a space and small letters
        typed.begin()
        val token = typed.finish(link.code.lowercase().chunked(4).joinToString(" "))
        assertEquals(link.fingerprint, typed.fingerprint)
        assertTrue(PcLink(place, typed.fingerprint, token).about().getJSONObject("functions").getJSONObject("photo_edit").getBoolean("ready"))
    }

    @Test
    fun `the PC is found in the network`() {
        pairing()
        val found = Finder.search(3000, extra = listOf("127.0.0.1"))
        assertEquals(JSONObject(onPc("GET", "/bridge")).getString("id"), found.first().id)
    }

    @Test
    fun `a photo goes there and back over a bad connection`() {
        val link = pairing()
        BadWifi(link.places[0].port).use { wifi ->
            val pc = pair(link, Place("127.0.0.1", wifi.port))
            val file = photo(1200) // about 4 MB
            wifi.cuts.set(3)
            val job = job(pc, file)
            val result = job.run()
            assertEquals(1200, ImageIO.read(result.file).width)
            assertTrue(result.name.endsWith(".png") && result.name.startsWith("Ibu"), result.name)
            assertTrue(told.any { "No connection" in it }, told.toString())
            assertTrue(listOf("Sending to the PC", "Fetching the result").all { it in told }, told.toString())
            job.saved()
            assertEquals("[]", onPc("GET", "/jobs"))
            assertEquals("[]", onPc("GET", "/projects"))
        }
    }

    @Test
    fun `a photo goes to a real cloud server, which keeps nothing`() {
        val (port, door) = System.getenv("RESTOREAI_CLOUD").split(' ').map(String::toInt)
        fun server(command: String) = URI("http://127.0.0.1:$door/$command").toURL().readText()
        val place = Place("127.0.0.1", port)
        val code = server("pair").substringAfter("Code:").trim().take(8)
        val p = Pairing(PcLink(place, null), phone, "Phone")
        p.begin()
        assertTrue(p.cloud)
        val cloud = PcLink(place, p.fingerprint, p.finish(code))
        assertEquals("USD", cloud.about().getJSONObject("cloud").getString("currency"))
        val file = photo(300)
        val job = RemoteJob(
            cloud, "job-${newId()}", file, file.name, JSONObject("""{"kind":"photo","type":"photo_edit","params":{"rotate":90}}"""),
            folder, Free, { told += it ?: "" }, { null }, there = "cloud",
        )
        val result = job.run()
        assertEquals(300, ImageIO.read(result.file).width)
        assertTrue(result.cost!! > 0 && result.currency == "USD", "${result.cost}")
        assertTrue("Sending to the cloud" in told && told.none { "PC" in it }, told.toString())
        job.saved()
        cloud.deleteAll()
        assertFailsWith<JobError> { job.saved() } // the server does not know the job any more
        cloud.leave()
        assertEquals("NOT_PAIRED", assertFailsWith<JobError> { cloud.about() }.code)
        assertTrue("No device" in server("devices"))
    }

    @Test
    fun `the PC judges work before it is sent`() {
        val pc = pair()
        fun ask(type: String, side: Int) = pc.plan(
            JSONObject().put("type", type).put("kind", "photo").put("ending", ".jpg").put("size", 1000).put("width", side).put("height", side),
        )
        assertTrue(ask("photo_edit", 1000).isNull("problem"))
        assertEquals("INSUFFICIENT_RAM", ask("photo_upscale", 50_000).getString("code"))
    }

    @Test
    fun `a paused upload goes on where it stopped`() {
        val pc = pair()
        val file = photo(1200)
        val key = "job-${newId()}"
        val stop = Quiet(stopAt = 2_000_000)
        assertFailsWith<Stopped> { job(pc, file, stop, key).run() }
        val seen = ArrayList<Long>()
        val again = object : Work {
            override fun progress(done: Long, total: Long) { if (total == file.length()) seen += done }
            override fun check() = Unit
        }
        job(pc, file, again, key).run()
        assertTrue(seen.first() > 2_000_000, "$seen")
    }

    @Test
    fun `a removed phone is stopped at once and a lost PC pauses the job`() {
        val link = pairing()
        BadWifi(link.places[0].port).use { wifi ->
            val pc = pair(link, Place("127.0.0.1", wifi.port))
            val file = photo(600)
            var searched = 0
            wifi.off.set(true)
            assertFailsWith<RemoteJob.Unreachable> { job(pc, file, patience = 2500, find = { searched++; null }).run() }
            assertTrue(searched > 0)
            // The PC has another address now, and the search finds it.
            job(pc, file, find = { Place("127.0.0.1", link.places[0].port) }).run()
            onPc("DELETE", "/bridge/devices/$phone")
            assertEquals("NOT_PAIRED", assertFailsWith<JobError> { pc.about() }.code)
            assertEquals("NOT_PAIRED", assertFailsWith<JobError> { job(pc, file).run() }.code)
        }
    }

    @Test
    fun `refusals of the PC are explained and cancel leaves nothing`() {
        val pc = pair()
        val text = File(folder, "a.exe").apply { writeText("x") }
        assertEquals("UNSUPPORTED_FILE", assertFailsWith<JobError> { job(pc, text).run() }.code)
        val file = photo(1200)
        val key = "job-${newId()}"
        assertFailsWith<Stopped> { job(pc, file, Quiet(stopAt = 1_000_000), key).run() }
        job(pc, file, key = key).cancel()
        assertEquals("cancelled", pc.json("GET", "/v1/jobs/$key").getString("status"))
        pc.leave()
        assertEquals("NOT_PAIRED", assertFailsWith<JobError> { pc.about() }.code)
    }

    @Test
    fun `other QR codes are refused`() {
        for (bad in listOf("https://example.com", "restoreai://pair?a=1.2.3.4", "restoreai://pair?a=evil.com/x&p=1&f=${"a".repeat(64)}&c=AAAAAAAA")) {
            assertFailsWith<JobError> { PairLink.parse(bad) }
        }
    }
}
