package app.restoreai.studio

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import app.restoreai.engine.Finder
import app.restoreai.engine.JobError
import app.restoreai.engine.PcLink
import app.restoreai.engine.Place
import app.restoreai.engine.newId
import org.json.JSONObject
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The PCs this phone is paired with. The tokens are encrypted with a key that never leaves the Android Keystore. */
object Pcs {
    class Pc(val id: String, val name: String, val cloud: Boolean, val link: PcLink)

    private const val KEY = "restoreai-bridge"

    private fun prefs(context: Context) = context.getSharedPreferences("bridge", Context.MODE_PRIVATE)

    @Synchronized
    fun phoneId(context: Context): String {
        val p = prefs(context)
        return p.getString("phone", null) ?: newId().also { p.edit().putString("phone", it).commit() }
    }

    fun phoneName(context: Context): String {
        val name = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
        return name.filter { !it.isISOControl() }.trim().take(60).ifEmpty { "Android" }
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(KEY, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(KEY, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
        }.generateKey()
    }

    private fun entry(context: Context, id: String) = prefs(context).getString("pc-$id", null)?.let(::JSONObject)

    /** Without anything secret, for the screen. */
    @Synchronized
    fun list(context: Context) = prefs(context).all.keys.filter { it.startsWith("pc-") }.map {
        val o = entry(context, it.removePrefix("pc-"))!!
        mapOf("id" to o.getString("id"), "name" to o.getString("name"), "host" to o.getString("host"), "port" to o.getInt("port"), "paired_at" to o.getLong("paired_at"), "cloud" to o.optBoolean("cloud"))
    }.sortedBy { it["name"].toString().lowercase() }

    @Synchronized
    fun add(context: Context, id: String, name: String, fingerprint: String, place: Place, token: String, cloud: Boolean) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = cipher.doFinal(token.encodeToByteArray())
        val o = JSONObject().put("id", id).put("name", name).put("fingerprint", fingerprint)
            .put("host", place.host).put("port", place.port).put("paired_at", System.currentTimeMillis()).put("cloud", cloud)
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP)).put("token", Base64.encodeToString(sealed, Base64.NO_WRAP))
        prefs(context).edit().putString("pc-$id", o.toString()).commit()
    }

    @Synchronized
    fun get(context: Context, id: String): Pc {
        val gone = JobError("NOT_PAIRED", "This PC is not paired with the phone any more. Pair it again in Devices.")
        val o = entry(context, id) ?: throw gone
        val token = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(o.getString("iv"), Base64.NO_WRAP)))
                doFinal(Base64.decode(o.getString("token"), Base64.NO_WRAP)).decodeToString()
            }
        } catch (_: GeneralSecurityException) {
            throw gone // the key was lost, for example after the phone was set up again
        }
        return Pc(id, o.getString("name"), o.optBoolean("cloud"), PcLink(Place(o.getString("host"), o.getInt("port")), o.getString("fingerprint"), token))
    }

    @Synchronized
    private fun moved(context: Context, id: String, place: Place) {
        val o = entry(context, id) ?: return
        prefs(context).edit().putString("pc-$id", o.put("host", place.host).put("port", place.port).toString()).apply()
    }

    @Synchronized
    fun remove(context: Context, id: String) {
        prefs(context).edit().remove("pc-$id").commit()
    }

    @Synchronized
    fun isCloud(context: Context, id: String) = entry(context, id)?.optBoolean("cloud") == true

    /** Where the PC is now. Home networks give out new addresses from time to time; a cloud server keeps its address. */
    fun find(context: Context, id: String): Place? = if (isCloud(context, id)) null else Finder.search(only = id).firstOrNull()?.place?.also { moved(context, id, it) }

    /** One request, at the new address if the old one does not answer. */
    fun <T> ask(context: Context, id: String, action: (PcLink) -> T): T {
        val pc = get(context, id)
        return try {
            action(pc.link)
        } catch (e: IOException) {
            pc.link.place = find(context, id) ?: throw e
            action(pc.link)
        }
    }
}
