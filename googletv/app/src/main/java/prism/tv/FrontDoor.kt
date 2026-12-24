package prism.tv

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.UnknownHostException
import javax.net.ssl.SSLException
import java.util.concurrent.TimeUnit

/** Why the server gave no answer, in words the screens show. */
sealed class Failure(message: String) : Exception(message) {
    class Refused(message: String) : Failure(message)
    /** The front door's 403: this TV is on the tailnet under someone else's login. */
    class OtherAccount(message: String) : Failure(message)
    class NoAnswer : Failure("${Connection.serverName} is not answering.")
    class Missing : Failure("The helper is not installed on ${Connection.serverName}.")
    class NotPaired : Failure("This TV isn’t connected to ${Connection.serverName}.")
    /** A server from before Connect, whose front door has no /hello or /join. */
    class OldServer : Failure("${Connection.serverName} runs an older Prism.")
}

/** Where the front door is and this TV's key, kept in the app's own storage. As the iPhone's pairing. */
data class Pairing(val server: String, val key: String, val id: String, val name: String,
                   val serverName: String? = null, val owner: String? = null,
                   /** On the home network, the server's certificate as this TV pinned it (Pins). */
                   val pin: String? = null) {
    companion object {
        private const val FILE = "pairing"

        fun read(context: Context): Pairing? {
            val kept = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            val server = kept.getString("server", null) ?: return null
            val key = kept.getString("key", null) ?: return null
            return Pairing(server, key, kept.getString("id", "") ?: "", kept.getString("name", "") ?: "",
                kept.getString("serverName", null), kept.getString("owner", null), kept.getString("pin", null))
        }

        fun keep(context: Context, pairing: Pairing?) {
            context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().apply {
                clear()
                if (pairing != null) {
                    putString("server", pairing.server); putString("key", pairing.key); putString("id", pairing.id)
                    putString("name", pairing.name); putString("serverName", pairing.serverName); putString("owner", pairing.owner)
                    putString("pin", pairing.pin)
                }
            }.apply()
        }
    }
}

/**
 * The front door's HTTP, as the iPhone and Apple TV use it (Sources/FrontDoor.swift): /call with this TV's key, and the
 * addresses that need none (/hello, /join, /pair). Every reply is {"ok", "message", "data"}.
 */
object FrontDoor {
    /** The kind of device this is, as the server lists it. */
    const val KIND = "googletv"

    private val client = OkHttpClient.Builder()
        .connectTimeout(8, TimeUnit.SECONDS)
        .retryOnConnectionFailure(false)
        .build()
    private val json = "application/json".toMediaType()

    /** One of the front door's own addresses, which need no key. Returns the reply's data. */
    suspend fun ask(server: String, method: String, path: String, body: JSONObject? = null, timeoutSeconds: Long = 20): Any? {
        val url = (server.trimEnd('/') + "/" + path).toHttpUrlOrNull()
            ?: throw Failure.Refused("That isn’t a server address this TV can use.")
        val request = Request.Builder().url(url)
            .method(method, body?.toString()?.toRequestBody(json) ?: if (method == "POST") "{}".toRequestBody(json) else null)
            .build()
        return send(request, timeoutSeconds, oldServerOn404 = path == "hello" || path == "join")
    }

    /** A helper action through /call, with this TV's key. */
    suspend fun call(action: String, fields: Map<String, Any?> = emptyMap(), timeoutSeconds: Long = 25): Any? {
        val pairing = Connection.pairing ?: throw Failure.NotPaired()
        val body = JSONObject()
        for ((key, value) in fields) body.put(key, wrap(value))
        body.put("action", action)
        val url = (pairing.server.trimEnd('/') + "/call").toHttpUrlOrNull() ?: throw Failure.NotPaired()
        val request = Request.Builder().url(url)
            .post(body.toString().toRequestBody(json))
            .header("Authorization", "Bearer ${pairing.key}")
            .build()
        return send(request, timeoutSeconds)
    }

    private fun wrap(value: Any?): Any? = when (value) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().also { o -> value.forEach { (k, v) -> o.put(k.toString(), wrap(v)) } }
        is List<*> -> JSONArray().also { a -> value.forEach { a.put(wrap(it)) } }
        else -> value
    }

    private suspend fun send(request: Request, timeoutSeconds: Long, oldServerOn404: Boolean = false): Any? =
        withContext(Dispatchers.IO) {
            val base = if (Pins.applies(request.url)) Pins.client(client, request.url) else client
            val call = base.newBuilder().callTimeout(timeoutSeconds, TimeUnit.SECONDS).build().newCall(request)
            val (status, text) = try {
                call.execute().use { response ->
                    if (Pins.applies(request.url)) Pins.saw(request.url, response.handshake)
                    response.code to response.body.string()
                }
            } catch (error: SSLException) {
                if (generateSequence<Throwable>(error) { it.cause }.any { it is Pins.NotPinned }) {
                    throw Failure.Refused("This isn’t the server this TV connected to. If ${Connection.serverName} was set up " +
                        "again, choose Disconnect in Settings, then connect again.")
                }
                throw Failure.NoAnswer()
            } catch (error: UnknownHostException) {
                throw Failure.Refused("This TV can’t look up ${request.url.host}. In the Tailscale app, turn on Tailscale’s DNS settings.")
            } catch (error: IOException) {
                throw Failure.NoAnswer()
            }
            val reply = runCatching { JSONObject(text) }.getOrNull()
            when {
                status == 200 -> {}
                status == 401 -> {
                    val by = reply?.optString("by")?.ifEmpty { null }
                    withContext(Dispatchers.Main) { Connection.removed(by) }
                    throw Failure.NotPaired()
                }
                status == 403 -> throw Failure.OtherAccount(reply?.optString("message")?.ifEmpty { null }
                    ?: "This TV is signed in to Tailscale with another account.")
                status == 404 && oldServerOn404 -> throw Failure.OldServer()
                status in 400..499 -> throw Failure.Refused(reply?.optString("message")?.ifEmpty { null }
                    ?: "${Connection.serverName} refused that.")
                status == 502 -> throw Failure.Missing()
                else -> throw Failure.NoAnswer()
            }
            if (reply == null) throw Failure.NoAnswer()
            if (!reply.optBoolean("ok")) throw Failure.Refused(reply.optString("message").ifEmpty { "${Connection.serverName} could not do that." })
            reply.opt("data")?.takeUnless { it == JSONObject.NULL }
        }
}
