package prism.tv

import android.app.Application
import android.content.Context
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.json.JSONObject

class PrismApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Connection.start(this)
    }
}

/** The pairing with the server, and what the Connect screens say. As the Apple TV's Connection. */
object Connection {
    private lateinit var context: Context
    var pairing by mutableStateOf<Pairing?>(null)
        private set
    /** Shown on Connect: why this TV is there again. */
    var notice by mutableStateOf<String?>(null)
    /** The server Connect shows: the one last connected to, or a preview's. */
    var lastServer by mutableStateOf<String?>(null)
        private set

    fun start(context: Context) {
        this.context = context.applicationContext
        pairing = Pairing.read(context)
        lastServer = context.getSharedPreferences("connection", Context.MODE_PRIVATE).getString("lastServer", null)
        Preferences.load(context)
        Books.start(context)
    }

    /** The server's own name, for everything the app says about it. */
    val serverName: String
        get() = pairing?.serverName ?: pairing?.server?.let { android.net.Uri.parse(it).host } ?: "the server"

    /** This TV's name, as Android TV's Settings → Device name has it. */
    val deviceName: String
        get() = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.ifEmpty { null } ?: Build.MODEL

    val model: String get() = Build.MODEL

    fun paired(pairing: Pairing) {
        Pairing.keep(context, pairing)
        this.pairing = pairing
        lastServer = pairing.server
        context.getSharedPreferences("connection", Context.MODE_PRIVATE).edit().putString("lastServer", pairing.server).apply()
        notice = null
    }

    /** This TV forgets the server: Connect shows again, with the server it was connected to. */
    fun forget() {
        Player.close()
        pairing?.let { Pins.forget(it.server) }
        Pairing.keep(context, null)
        pairing = null
        Store.clear()
        Books.clear()
        Discover.clear()
        Bollywood.clear()
        LibraryChoice.movies.reset()
        LibraryChoice.shows.reset()
        Downloads.clear()
        pages.clear()
        Opener.last = null
    }

    /** The server refused this TV's key: another device removed it (`by`, when the server knows). */
    fun removed(by: String?) {
        if (pairing == null) return
        notice = if (by != null) "$by removed this TV." else "This TV was removed from $serverName."
        forget()
    }

    /**
     * A typed address as the front door's: one on the home network ("192.168.1.20") as its door for TVs,
     * https://192.168.1.20:4173; one on the tailnet ("100.64.0.1") as http://100.64.0.1:4172, and a name
     * ("server.example.ts.net") as https, as the iPhone's.
     */
    fun address(text: String): String? {
        val trimmed = text.trim().trimEnd('/')
        if (trimmed.isEmpty() || trimmed.contains(' ')) return null
        val whole = if (trimmed.contains("://")) trimmed else {
            val host = trimmed.substringBefore(':')
            val hasPort = trimmed.contains(':')
            when {
                Pins.isHomeNetwork(host) -> "https://$trimmed" + if (hasPort) "" else ":${Pins.PORT}"
                Pins.isAddress(host) || host == "localhost" -> "http://$trimmed" + if (hasPort) "" else ":4172"
                else -> "https://$trimmed"
            }
        }
        // Only an address OkHttp takes (http or https, a host, a port that is a number): anything else would stop the app.
        val url = whole.toHttpUrlOrNull() ?: return null
        return if (url.host.isEmpty()) null else whole
    }
}

/**
 * How the person likes things played, kept on the server so every device uses the same (the helper's `preferences`),
 * and this TV's own streaming quality.
 */
object Preferences {
    private lateinit var context: Context
    var skipIntros by mutableStateOf(false)
        private set
    var playNextEpisode by mutableStateOf(true)
        private set
    /** Which seasons of a show its Request ticks first: "all", "first" or "latest", as on the other devices. */
    var showSeasons by mutableStateOf("all")
        private set
    /** A book's Back and Forward, in seconds, and how fast it plays, as on the person's other devices. */
    var skipBack by mutableStateOf(15)
        private set
    var skipForward by mutableStateOf(30)
        private set
    var bookSpeed by mutableStateOf(1f)
        private set
    val speeds = listOf(0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)
    /** Bits a second the stream may carry: -1 for Automatic, 0 for the original. As the iPhone's Quality. */
    var quality by mutableStateOf(-1)
        private set

    val qualities = listOf(-1 to "Automatic", 0 to "Original", 20_000_000 to "20 Mbps", 8_000_000 to "8 Mbps", 3_000_000 to "3 Mbps")

    /** The audio a title starts in: "original", or a language ("eng"), where the title has it. As on the other devices. */
    var audioLanguage by mutableStateOf("original")
        private set
    /** Subtitles a title starts with: "automatic" (when the audio isn't in `subtitleLanguage`), "always" or "off". */
    var subtitles by mutableStateOf("automatic")
        private set
    var subtitleLanguage by mutableStateOf("eng")
        private set
    /** The audio and subtitle languages last picked in each show, by Jellyfin's ID ("off" for no subtitles). */
    var tracks by mutableStateOf<Map<String, Picks>>(emptyMap())
        private set

    data class Picks(val audio: String? = null, val subtitles: String? = null)

    /** Languages Settings offers, as the server takes them (Jellyfin's three letters). */
    val languages = listOf("eng", "hin", "spa", "fre", "ger", "ita", "jpn", "kor", "por", "chi", "rus", "ara", "tam", "tel",
        "nor", "swe", "dan", "dut", "pol", "tur", "tha")

    fun load(context: Context) {
        this.context = context
        quality = context.getSharedPreferences("player", Context.MODE_PRIVATE).getInt("quality", -1)
    }

    fun choose(quality: Int) {
        this.quality = quality
        context.getSharedPreferences("player", Context.MODE_PRIVATE).edit().putInt("quality", quality).apply()
    }

    suspend fun read() {
        val values = runCatching { FrontDoor.call("preferences") as? JSONObject }.getOrNull() ?: return
        skipIntros = values.optBoolean("skipIntros", false)
        playNextEpisode = values.optBoolean("playNextEpisode", true)
        showSeasons = values.optString("showSeasons", "all")
        skipBack = values.optInt("skipBack", 15).coerceIn(5, 120)
        skipForward = values.optInt("skipForward", 30).coerceIn(5, 120)
        bookSpeed = values.optDouble("bookSpeed", 1.0).toFloat().takeIf { it in speeds } ?: 1f
        audioLanguage = values.optString("audioLanguage", "original")
        subtitles = values.optString("subtitles", "automatic").takeIf { it in setOf("automatic", "always", "off") } ?: "automatic"
        subtitleLanguage = values.optString("subtitleLanguage", "eng").ifEmpty { "eng" }
        tracks = values.optJSONObject("tracks")?.let { shows ->
            shows.keys().asSequence().mapNotNull { show ->
                shows.optJSONObject(show)?.let { show to Picks(it.text("audio"), it.text("subtitles")) }
            }.toMap()
        } ?: emptyMap()
    }

    /** Audio Language, Subtitles or Subtitle Language, for every device. */
    suspend fun change(key: String, value: String) {
        when (key) {
            "audioLanguage" -> audioLanguage = value
            "subtitles" -> subtitles = value
            "subtitleLanguage" -> subtitleLanguage = value
            else -> return
        }
        runCatching { FrontDoor.call("setPreferences", mapOf("changes" to mapOf(key to value))) }
    }

    /** The audio or the subtitles picked in a show, kept for its other episodes on every device. */
    suspend fun remember(show: String, audio: String? = null, subtitles: String? = null) {
        val was = tracks[show] ?: Picks()
        val now = Picks(audio ?: was.audio, subtitles ?: was.subtitles)
        if (now == was) return
        tracks = tracks + (show to now)
        val picks = buildMap { now.audio?.let { put("audio", it) }; now.subtitles?.let { put("subtitles", it) } }
        runCatching { FrontDoor.call("setPreferences", mapOf("changes" to mapOf("tracks" to mapOf(show to picks)))) }
    }

    /** A book's speed, for every device: 1 is sent as a whole number, as the server keeps it. */
    suspend fun changeSpeed(speed: Float) {
        bookSpeed = speed
        val value: Any = if (speed == 1f) 1 else speed.toDouble()
        runCatching { FrontDoor.call("setPreferences", mapOf("changes" to mapOf("bookSpeed" to value))) }
    }

    /** The seasons a show's Request ticks first, of those that can be asked for: not the specials, unless only those. */
    fun startingSeasons(requestable: Set<Int>): Set<Int> {
        val numbered = requestable.filter { it > 0 }
        return when (showSeasons) {
            "latest" -> numbered.maxOrNull()?.let { setOf(it) } ?: requestable
            "first" -> numbered.minOrNull()?.let { setOf(it) } ?: requestable
            else -> requestable
        }
    }

    suspend fun change(key: String, value: Boolean) {
        when (key) {
            "skipIntros" -> skipIntros = value
            "playNextEpisode" -> playNextEpisode = value
        }
        runCatching { FrontDoor.call("setPreferences", mapOf("changes" to mapOf(key to value))) }
    }
}

/** What the screens show, read from the server: the library, each show's episodes and each movie's logo. */
object Store {
    var library by mutableStateOf<Library?>(null)
        private set
    var failure by mutableStateOf<String?>(null)
        private set
    val episodes = mutableStateMapOf<Int, Episodes>()
    val logos = mutableStateMapOf<Int, String>()
    var watching by mutableStateOf<List<Watching>>(emptyList())
        private set

    fun clear() {
        library = null
        failure = null
        episodes.clear()
        logos.clear()
        watching = emptyList()
    }

    suspend fun refreshEverything() {
        coroutineScope {
            val preferences = async { Preferences.read() }
            val books = async { Books.load() }
            loadLibrary()
            loadContinueWatching()
            preferences.await()
            books.await()
        }
    }

    suspend fun loadLibrary() {
        try {
            library = Library.from(FrontDoor.call("library", timeoutSeconds = 40) as? JSONObject ?: JSONObject())
            failure = null
        } catch (error: Failure) {
            if (library == null) failure = error.message
        }
    }

    suspend fun loadEpisodes(show: Show) {
        val read = runCatching { FrontDoor.call("episodes", mapOf("tvdb" to show.tvdbId), timeoutSeconds = 40) as? JSONObject }.getOrNull()
        if (read != null) episodes[show.tvdbId] = Episodes.from(read)
    }

    suspend fun loadLogo(tmdb: Int) {
        if (logos.containsKey(tmdb)) return
        val read = runCatching { FrontDoor.call("movieLogo", mapOf("tmdb" to tmdb), timeoutSeconds = 8) as? JSONObject }.getOrNull()
        read?.text("logo")?.let { logos[tmdb] = it }
    }

    /**
     * Movies part way through, and each started show's episode up next, newest first. Jellyfin keeps where the person
     * is per episode, so each show with episodes is asked, a few at a time. Those taken off Continue Watching stay off.
     */
    suspend fun loadContinueWatching() {
        val library = library ?: return
        val shows = library.shows.filter { it.owned > 0 }.take(40)
        val gate = Semaphore(6)
        coroutineScope { shows.map { show -> async { gate.withPermit { loadEpisodes(show) } } }.awaitAll() }
        val movies = library.movies.filter { it.viewing?.resumeAt != null && it.left != true }.map { Watching.InMovie(it) }
        val next = shows.mapNotNull { show ->
            val list = episodes[show.tvdbId] ?: return@mapNotNull null
            val episode = list.episodes.firstOrNull { it.id == list.next } ?: return@mapNotNull null
            if (list.left == true || episode.played || list.episodes.none { it.played || it.position > 0 }) return@mapNotNull null
            Watching.InShow(show, episode, list.last ?: 0.0)
        }
        watching = (movies + next).sortedByDescending { it.last }
    }

    /**
     * Marks a movie or an episode watched, as playing it to its end does, or unwatched, as if never started; either way
     * it starts from the beginning next. Says why not, when the server refuses.
     */
    suspend fun markWatched(what: String, id: String, watched: Boolean, show: Show? = null): String? {
        val failed = runCatching {
            FrontDoor.call("markWatched", mapOf("what" to what, "id" to (if (what == "movie") id.toIntOrNull() ?: 0 else id), "watched" to watched))
        }.exceptionOrNull()
        if (show != null) loadEpisodes(show) else loadLibrary()
        loadContinueWatching()
        return failed?.message
    }

    /** Off Continue Watching until it's played again; where the person got to stays. */
    suspend fun leaveWatching(what: String, id: Int): String? {
        val failed = runCatching { FrontDoor.call("leaveWatching", mapOf("what" to what, "id" to id)) }.exceptionOrNull()
        if (what == "movie") loadLibrary()
        loadContinueWatching()
        return failed?.message
    }

    /** The episode a show's Play plays: up next, else the first. */
    fun nextEpisode(show: Show): Episode? {
        val list = episodes[show.tvdbId] ?: return null
        return list.episodes.firstOrNull { it.id == list.next } ?: list.episodes.firstOrNull { it.season > 0 } ?: list.episodes.firstOrNull()
    }

    /** Recently added, newest first. */
    val added: List<Any>
        get() {
            val library = library ?: return emptyList()
            return (library.movies.map { it to it.added } + library.shows.map { it to it.added }).sortedByDescending { it.second }.map { it.first }
        }
}

/**
 * Words a preview starts the app with, for tests/googletv-screens.py: `adb shell am start ... --es state "tab:movies"`.
 * "connect:http://127.0.0.1:4178", "join:1", "tab:home|movies|shows|books|discover|downloads|search|settings",
 * "open:movie|show|discover-movie|discover-show|person|list|book", "ask:seasons|speed|sleep|chapters", "search:the",
 * "play:movie|episode|book", "at:60".
 */
object Preview {
    var words: Map<String, String> = emptyMap()
        private set

    fun read(state: String?) {
        words = state.orEmpty().split(' ').filter { it.contains(':') }.associate { it.substringBefore(':') to it.substringAfter(':') }
    }

    fun word(key: String): String? = words[key]
}

/** Up to `limit` of the calls at once. */
suspend fun <T, R> List<T>.mapLimited(limit: Int, make: suspend (T) -> R): List<R> {
    val gate = Semaphore(limit)
    return coroutineScope { map { item -> async { gate.withPermit { make(item) } } }.awaitAll() }
}
