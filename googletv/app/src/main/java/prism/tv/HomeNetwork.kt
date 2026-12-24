package prism.tv

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.mutableStateListOf
import okhttp3.Handshake
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

/**
 * A server's door for TVs on the home network (server/frontdoor.py --lan-port): HTTPS with the server's own
 * certificate, which no authority signed. This TV trusts the certificate it sees the first time it reaches the server,
 * keeps it with the pairing, and refuses any other after, as ssh trusts a host's key. The number matched on another
 * device is what lets the TV in.
 */
object Pins {
    /** The door's port, as a typed home-network address gets it. */
    const val PORT = 4173

    /** The certificate each server showed before this TV connected to it, by origin; the pairing keeps it after. */
    private val seen = ConcurrentHashMap<String, String>()
    private val clients = ConcurrentHashMap<String, OkHttpClient>()

    /** A home network's door: HTTPS to an address, never a name, as no authority vouches for the certificate. */
    fun applies(url: HttpUrl) = url.isHttps && isAddress(url.host)

    fun origin(url: HttpUrl) = "https://${if (url.host.contains(':')) "[${url.host}]" else url.host}:${url.port}"

    private fun origin(server: String) = server.toHttpUrlOrNull()?.let { origin(it) }

    /** The certificate this TV saw at that server, for its pairing. */
    fun seen(server: String): String? = origin(server)?.let { seen[it] }

    /** Disconnected: the next time, the server's certificate is taken as it is then, as when it was new. */
    fun forget(server: String) {
        origin(server)?.let { seen.remove(it) }
    }

    /**
     * The certificate a reply came over, when none was seen yet: a connection kept open from before (Disconnect, then
     * Connect again) checks none, as its certificate was checked when it was made.
     */
    private fun saw(url: HttpUrl, handshake: Handshake?) {
        val leaf = handshake?.peerCertificates?.firstOrNull() ?: return
        seen.putIfAbsent(origin(url), fingerprint(leaf.encoded))
    }

    private fun fingerprint(certificate: ByteArray) =
        MessageDigest.getInstance("SHA-256").digest(certificate).joinToString("") { "%02x".format(it) }

    /** The client for a home network's door, checking its certificate against the one this TV pinned. */
    fun client(base: OkHttpClient, url: HttpUrl): OkHttpClient {
        val origin = origin(url)
        return clients.getOrPut(origin) {
            val trust = object : X509TrustManager {
                override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = throw CertificateException()
                override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) = check(origin, chain)
                override fun getAcceptedIssuers() = arrayOf<X509Certificate>()
            }
            val context = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
            // The certificate names no address: the pin is what says it's the server.
            base.newBuilder().sslSocketFactory(context.socketFactory, trust).hostnameVerifier { _, _ -> true }
                .addNetworkInterceptor { chain ->
                    saw(chain.request().url, chain.connection()?.handshake())
                    chain.proceed(chain.request())
                }
                .build()
        }
    }

    private fun check(origin: String, chain: Array<X509Certificate>) {
        val pin = fingerprint(chain.firstOrNull()?.encoded ?: throw NotPinned())
        val pairing = Connection.pairing?.takeIf { origin(it.server) == origin && it.pin != null }
        val expected = pairing?.pin ?: seen.putIfAbsent(origin, pin) ?: return
        if (expected != pin) throw NotPinned()
    }

    /** A certificate other than the one this TV pinned. */
    class NotPinned : CertificateException("Not the server this TV connected to")

    /** "192.168.1.20" or an IPv6 address, as OkHttp gives a host: not a name. */
    fun isAddress(host: String) = host.contains(':') ||
        host.split('.').let { parts -> parts.size == 4 && parts.all { it.toIntOrNull() in 0..255 } }

    /** An address on a home network (10/8, 172.16/12, 192.168/16), where a server's door for TVs is. */
    fun isHomeNetwork(host: String): Boolean {
        val parts = host.split('.').map { it.toIntOrNull() ?: return false }
        if (parts.size != 4) return false
        return parts[0] == 10 || (parts[0] == 172 && parts[1] in 16..31) || (parts[0] == 192 && parts[1] == 168)
    }
}

/**
 * The servers that say on this network where their door for TVs is (Bonjour's _prism-tv._tcp, with the server's
 * address as "ip"), while Connect looks. As the Apple TV's.
 */
object Nearby {
    data class Server(val name: String, val address: String)

    val servers = mutableStateListOf<Server>()
    private const val TYPE = "_prism-tv._tcp"
    private val main = Handler(Looper.getMainLooper())
    private var nsd: NsdManager? = null
    private var listener: NsdManager.DiscoveryListener? = null
    /** Android resolves one at a time before 14: the rest wait here. */
    private val waiting = ArrayDeque<NsdServiceInfo>()
    private var resolving = false

    fun start(context: Context) {
        if (listener != null) return
        val manager = context.getSystemService(NsdManager::class.java) ?: return
        val found = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) {
                main.post { waiting.add(info); next() }
            }
            override fun onServiceLost(info: NsdServiceInfo) {
                main.post { servers.removeAll { it.name == info.serviceName } }
            }
            override fun onStartDiscoveryFailed(type: String, code: Int) {
                main.post { if (listener === this) listener = null }
            }
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
        }
        nsd = manager
        listener = found
        runCatching { manager.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, found) }.onFailure { listener = null }
    }

    fun stop() {
        listener?.let { found -> runCatching { nsd?.stopServiceDiscovery(found) } }
        listener = null
        waiting.clear()
        servers.clear()
    }

    private fun next() {
        if (resolving || listener == null) return
        val info = waiting.removeFirstOrNull() ?: return
        resolving = true
        @Suppress("DEPRECATION")     // Its replacement needs Android 14.
        runCatching {
            nsd?.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                    main.post { resolving = false; next() }
                }
                override fun onServiceResolved(info: NsdServiceInfo) {
                    main.post { resolved(info) }
                }
            })
        }.onFailure { resolving = false }
    }

    private fun resolved(info: NsdServiceInfo) {
        resolving = false
        val said = info.attributes["ip"]?.toString(Charsets.UTF_8)
        val ip = said?.takeIf { Pins.isAddress(it) } ?: info.host?.hostAddress
        val address = ip?.let { "https://${if (it.contains(':')) "[${it.substringBefore('%')}]" else it}:${info.port}" }
        if (address?.toHttpUrlOrNull() != null && listener != null) {
            servers.removeAll { it.name == info.serviceName }
            servers.add(Server(info.serviceName, address))
        }
        next()
    }
}
