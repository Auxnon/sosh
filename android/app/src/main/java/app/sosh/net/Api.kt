package app.sosh.net

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/** A refused request: `reason` is the server's (`bad_login`, `forbidden`...). */
class ApiError(val status: Int, val reason: String, message: String) : Exception(message)

/**
 * The account API (`/api`, see the server's router): JSON in, JSON out,
 * signed in with `Authorization: Bearer <token>`. Every request says which
 * app this is (`X-Sosh-Client`); a server that needs a newer one answers
 * `update_required` (with `min` and `download`), handed to `onUpdate`.
 */
class Api(private val base: String, var token: String? = null, private val onUpdate: (JSONObject) -> Unit = {}) {
    private val client = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .addInterceptor { chain -> chain.proceed(chain.request().newBuilder().header("X-Sosh-Client", CLIENT).build()) }
        .build()
    private val json = "application/json".toMediaType()

    private fun refused(code: Int, obj: JSONObject): ApiError {
        val reason = obj.optString("error", "http_$code")
        if (reason == "update_required") onUpdate(obj)
        return ApiError(code, reason, describe(reason, obj))
    }

    suspend fun get(path: String): JSONObject = call("GET", path, null)
    suspend fun post(path: String, body: JSONObject = JSONObject()): JSONObject = call("POST", path, body)
    suspend fun put(path: String, body: JSONObject): JSONObject = call("PUT", path, body)
    suspend fun patch(path: String, body: JSONObject): JSONObject = call("PATCH", path, body)
    suspend fun delete(path: String): JSONObject = call("DELETE", path, null)

    /** Upload a file (`POST /api/media`): the bytes are the body. */
    suspend fun upload(bytes: ByteArray, name: String): JSONObject = withContext(Dispatchers.IO) {
        val url = base.trimEnd('/') + "/api/media?name=" + java.net.URLEncoder.encode(name, "UTF-8")
        val b = Request.Builder().url(url).post(bytes.toRequestBody("application/octet-stream".toMediaType()))
        token?.let { b.header("Authorization", "Bearer $it") }
        client.newCall(b.build()).execute().use { r ->
            val text = r.body?.string().orEmpty()
            val obj = try { JSONObject(text) } catch (e: Exception) { JSONObject() }
            if (!r.isSuccessful) throw refused(r.code, obj)
            obj
        }
    }

    private suspend fun call(method: String, path: String, body: JSONObject?): JSONObject =
        withContext(Dispatchers.IO) {
            val b = Request.Builder().url(base.trimEnd('/') + "/api" + path)
            token?.let { b.header("Authorization", "Bearer $it") }
            val rb = body?.toString()?.toRequestBody(json)
            when (method) {
                "GET" -> b.get()
                "DELETE" -> b.delete()
                else -> b.method(method, rb ?: "{}".toRequestBody(json))
            }
            client.newCall(b.build()).execute().use { r ->
                val text = r.body?.string().orEmpty()
                val obj = try { JSONObject(text) } catch (e: Exception) { JSONObject() }
                if (!r.isSuccessful) throw refused(r.code, obj)
                obj
            }
        }

    companion object {
        /** Who we are, to the server: `android/<version>`. */
        val CLIENT = "android/" + app.sosh.BuildConfig.VERSION_NAME

        private val messages = mapOf(
            "update_required" to "This app is too old for the server: update it.",
            "bag_full" to "No room in your pockets.",
            "not_marbles" to "That isn't a bag of marbles.",
            "wallet_full" to "Your wallet can't hold any more marbles.",
            "invalid_amount" to "That isn't a number of marbles.",
            "not_in_a_server" to "Only server messages can be pinned.",
            "bad_login" to "Wrong email or password.",
            "unconfirmed" to "Confirm your email first: we sent a new code.",
            "bad_code" to "That code didn't work.",
            "rate_limited" to "Too many tries. Wait a few minutes.",
            "google_failed" to "Google sign-in didn't work. Try it again.",
            "google_cancelled" to "Google sign-in was cancelled.",
            "google_unverified" to "Google hasn't verified that email address.",
            "email_in_use" to "That email already has an account here: sign in with its password.",
            "too_many_worlds" to "You've made as many worlds as you can.",
            "world_full" to "The grid is full for now.",
            "calls_off" to "The owner has turned calls off here.",
            "forbidden" to "You can't do that here.",
            "signed_out" to "Signed out.",
            "no_such_user" to "No one has that handle.",
            "not_enough" to "You don't have that many.",
            "no_room" to "No room in your bag for that.",
            "not_yours" to "That isn't yours to open.",
            "already" to "That gift is already settled.",
            "banned" to "You're banned from that server.",
            "yourself" to "That's you.",
            "not_a_member" to "They aren't a member here.",
            "bad_media" to "Only png, jpeg, gif and webp pictures (and games).",
            "too_big" to "That's over 8 MB.",
        )

        /**
         * An address as typed, made whole: `https://` unless it says
         * otherwise or is this device or a bare IP address. Null if it isn't one.
         */
        fun address(typed: String): String? {
            val t = typed.trim().trimEnd('/')
            val host = t.substringAfter("://").lowercase()
            val name = host.substringBefore(':')
            val near = name == "localhost" || Regex("\\d+(\\.\\d+){3}").matches(name)
            val scheme = if ("://" in t) t.substringBefore("://").lowercase() else if (near) "http" else "https"
            if (scheme != "http" && scheme != "https") return null
            if (!Regex("[a-z0-9.-]+(:\\d{1,5})?").matches(host)) return null
            return "$scheme://$host"
        }

        /** A sentence for a reason (and the first field error, if invalid). */
        fun describe(reason: String, body: JSONObject? = null): String {
            if (reason == "invalid" && body != null) {
                val errors = body.optJSONObject("errors")
                if (errors != null) {
                    val key = errors.keys().asSequence().firstOrNull()
                    if (key != null) return "$key ${errors.optJSONArray(key)?.optString(0) ?: "is invalid"}"
                }
            }
            return messages[reason] ?: reason.replace('_', ' ')
        }
    }
}
