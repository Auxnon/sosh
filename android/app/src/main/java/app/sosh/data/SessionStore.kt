package app.sosh.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * What survives a restart: the server's address, the screen's look and the
 * session token. The
 * token is sealed with an AES-GCM key that lives in the Android Keystore
 * (never in the app's files), so a copy of the app's storage alone signs no
 * one in.
 */
class SessionStore(context: Context) {
    private val prefs = context.getSharedPreferences("sosh", Context.MODE_PRIVATE)
    private val alias = "sosh-session"

    var server: String?
        get() = prefs.getString("server", null)
        set(v) = prefs.edit().putString("server", v).apply()

    var look: String?
        get() = prefs.getString("look", null)
        set(v) = prefs.edit().putString("look", v).apply()

    /** The verifier of a Google sign-in under way in the browser (we may be stopped meanwhile). */
    var googleVerifier: String?
        get() = prefs.getString("google", null)
        set(v) = prefs.edit().putString("google", v).apply()

    /**
     * Our session on [server] (null: none). Each server has its own, and only
     * ever sees that one.
     */
    fun token(server: String): String? = prefs.getString("token@$server", null)?.let { open(it) }

    fun setToken(server: String, v: String?) {
        if (v == null) prefs.edit().remove("token@$server").apply()
        else prefs.edit().putString("token@$server", seal(v)).apply()
    }

    /** Every server we've been on, for the picker. */
    var known: Set<String>
        get() = prefs.getStringSet("known", null)?.toSet() ?: emptySet()
        set(v) = prefs.edit().putStringSet("known", v).apply()

    /** Older apps kept one session: it's [server]'s. */
    fun adopt(server: String) {
        val old = prefs.getString("token", null) ?: return
        prefs.edit().putString("token@$server", old).remove("token").apply()
    }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(alias, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    private fun seal(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray())
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun open(sealed: String): String? = try {
        val all = Base64.decode(sealed, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
        String(c.doFinal(all, 12, all.size - 12))
    } catch (e: Exception) {
        null
    }
}
