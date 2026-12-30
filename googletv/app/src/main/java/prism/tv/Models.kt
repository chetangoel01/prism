package prism.tv

import org.json.JSONArray
import org.json.JSONObject

// The helper's replies the TV reads, as the iPhone has them (ios/MediaManager/Replies.swift). Only the fields the TV
// shows; anything else in a reply is left alone.

internal fun JSONObject.text(key: String): String? = if (has(key) && !isNull(key)) optString(key) else null
internal fun JSONObject.number(key: String): Double? = if (has(key) && !isNull(key)) optDouble(key).takeUnless { it.isNaN() } else null
internal fun JSONObject.flag(key: String): Boolean? = if (has(key) && !isNull(key)) optBoolean(key) else null
internal fun JSONObject.texts(key: String): List<String> = optJSONArray(key)?.let { list -> List(list.length()) { list.optString(it) } } ?: emptyList()
internal fun <T> JSONArray?.each(make: (JSONObject) -> T): List<T> =
    if (this == null) emptyList() else List(length()) { index -> optJSONObject(index) }.filterNotNull().map(make)

/** Who the server is and its newest posters, for Connect. `kinds` lists the devices that may ask to connect. */
data class Hello(val name: String, val owner: String, val version: Int?, val kinds: List<String>?, val posters: List<String>) {
    companion object {
        fun from(o: JSONObject) = Hello(o.optString("name"), o.optString("owner"), o.number("version")?.toInt(),
            if (o.has("kinds")) o.texts("kinds") else null, o.texts("posters"))
    }
}

/** The number this TV shows while it waits, and how many of each kind of device can allow it. */
data class Asking(val id: String, val number: String, val expires: Double, val devices: Map<String, Int>) {
    companion object {
        fun from(o: JSONObject): Asking {
            val devices = o.optJSONObject("devices")
            return Asking(o.optString("id"), o.optString("number"), o.optDouble("expires"),
                devices?.keys()?.asSequence()?.associateWith { devices.optInt(it) } ?: emptyMap())
        }
    }
}

/** Where the person is in a movie or an episode, as Jellyfin keeps it. */
data class Viewing(val position: Double, val played: Boolean, val last: Double?) {
    /** Where Play picks up: nowhere for one not started or finished. */
    val resumeAt: Double? get() = if (position > 0 && !played) position else null

    companion object {
        fun from(o: JSONObject?) = o?.let { Viewing(it.optDouble("position", 0.0), it.optBoolean("played"), it.number("last")) }
    }
}

data class Movie(
    val tmdbId: Int, val year: Int, val size: Long, val runtime: Int, val title: String, val certification: String,
    val overview: String, val picture: String?, val backdrop: String?, val added: Double, val video: List<String>,
    val audio: List<String>, val audioLanguages: List<String>, val subtitles: List<String>, val genres: List<String>,
    val viewing: Viewing?, val ready: Boolean?, val left: Boolean?,
    /** The language it was made in, as Radarr names it ("Hindi"); empty from a server that doesn't say. */
    val language: String = "",
) {
    /** False while Jellyfin is still adding its file, in the first minutes after it downloaded. */
    val canPlay: Boolean get() = ready != false

    companion object {
        fun from(o: JSONObject): Movie {
            val video = o.optJSONObject("video")
            val audio = o.optJSONObject("audio")
            return Movie(o.optInt("tmdbId"), o.optInt("year"), o.optLong("size"), o.optInt("runtime"), o.optString("title"),
                o.optString("certification"), o.optString("overview"), o.text("picture"), o.text("backdrop"),
                o.number("added") ?: 0.0,
                listOfNotNull(video?.text("resolution"), video?.text("range"), video?.text("codec")).filter { it.isNotEmpty() },
                listOfNotNull(audio?.text("codec"), audio?.text("channels")).filter { it.isNotEmpty() },
                audio?.texts("languages") ?: emptyList(), o.texts("subtitles"), o.texts("genres"),
                Viewing.from(o.optJSONObject("viewing")), o.flag("ready"), o.flag("left"), o.optString("language"))
        }
    }
}

data class Show(
    val tvdbId: Int, val year: Int, val owned: Int, val total: Int, val title: String, val status: String,
    val overview: String, val picture: String?, val backdrop: String?, val logo: String?, val added: Double,
    val genres: List<String>, val seasons: Int,
    /** TMDB's number for it, as Discover knows shows; none when Sonarr doesn't know it. */
    val tmdbId: Int? = null,
    /** The language it was made in, as Sonarr names it; empty from a server that doesn't say. */
    val language: String = "",
) {
    companion object {
        fun from(o: JSONObject) = Show(o.optInt("tvdbId"), o.optInt("year"), o.optInt("owned"), o.optInt("total"),
            o.optString("title"), o.optString("status"), o.optString("overview"), o.text("picture"), o.text("backdrop"),
            o.text("logo"), o.number("added") ?: 0.0, o.texts("genres"),
            o.optJSONArray("seasons").each { it.optInt("number") }.count { it > 0 }, o.number("tmdbId")?.toInt(),
            o.optString("language"))
    }
}

/** The helper's `library` reply: what Radarr and Sonarr have files for. */
data class Library(val movies: List<Movie>, val shows: List<Show>, val errors: List<String>) {
    companion object {
        fun from(o: JSONObject) = Library(o.optJSONArray("movies").each(Movie::from), o.optJSONArray("shows").each(Show::from),
            o.texts("errors"))
    }
}

data class Episode(
    val id: String, val title: String, val season: Int, val number: Int, val runtime: Int, val position: Double,
    val played: Boolean, val still: String?, val overview: String?,
) {
    companion object {
        fun from(o: JSONObject) = Episode(o.optString("id"), o.optString("title"), o.optInt("season"), o.optInt("number"),
            o.optInt("runtime"), o.optDouble("position", 0.0), o.optBoolean("played"), o.text("still"), o.text("overview"))
    }
}

/** The helper's `episodes` reply: what Jellyfin has of one show, in order, and the one to play next. */
data class Episodes(val episodes: List<Episode>, val next: String?, val last: Double?, val left: Boolean?) {
    companion object {
        fun from(o: JSONObject) = Episodes(o.optJSONArray("episodes").each(Episode::from), o.text("next"), o.number("last"),
            o.flag("left"))
    }
}

/** The helper's `play` reply: what to stream and where the person left off. */
data class Playback(
    val what: String, val id: String, val session: String, val source: String, val title: String, val subtitle: String,
    val url: String, val master: String?, val position: Double, val duration: Double, val next: Next?,
    val segments: List<Segment>, val picture: String?, val stream: String?, val chapters: List<Chapter> = emptyList(),
    /** A book's file type, where the server knows it ("audio/mp4"). */
    val mime: String? = null,
    /** The title's audio tracks, the one streaming (Jellyfin's number for it), and the title's original language ("jpn"). */
    val audio: List<Audio> = emptyList(), val audioIndex: Int? = null, val original: String = "",
    /** Its subtitles as the players list them: text ones, which the player draws, then picture ones, which the server
     *  burns into a stream of their own. */
    val subtitles: List<Subtitles> = emptyList(),
    /** How Jellyfin's pictures of the title are laid out, for the picture over the timeline; none until it made them. */
    val thumbnails: Thumbnails? = null,
    /** The cap it streams under, in bits a second (0 for none), what streams, and where the server found the TV. */
    val cap: Int? = null, val bitrate: Int? = null, val network: String? = null,
    /** An episode's show, by Jellyfin's ID: what its picks are remembered by. */
    val show: String? = null,
) {
    data class Next(val id: String, val title: String, val subtitle: String)
    /** An intro, a recap or the credits, as Intro Skipper found them on the server. */
    data class Segment(val kind: String, val start: Double, val end: Double)
    /** A book's or a title's chapter, from where it starts. */
    data class Chapter(val title: String, val start: Double)
    data class Audio(val title: String, val index: Int, val language: String)
    data class Subtitles(val title: String, val index: Int, val burnIn: Boolean, val language: String, val forced: Boolean)
    /** Sheets of `columns` by `rows` pictures `width` by `height`, one every `interval` seconds, `count` in all. */
    data class Thumbnails(val width: Int, val height: Int, val columns: Int, val rows: Int, val count: Int, val interval: Double)

    val credits: Segment? get() = segments.firstOrNull { it.kind == "credits" }
    val isBook: Boolean get() = what == "book"
    val playingAudio: Audio? get() = audio.firstOrNull { it.index == audioIndex }

    /** The chapter playing at `time`: the last that starts by then. */
    fun chapterAt(time: Double): Int = chapters.indexOfLast { it.start <= time + 0.5 }.coerceAtLeast(0)

    /** Where a chapter ends: the next one's start, else the book's end. */
    fun chapterEnd(index: Int, length: Double): Double = chapters.getOrNull(index + 1)?.start ?: length

    companion object {
        fun from(o: JSONObject) = Playback(o.optString("what"), o.optString("id"), o.optString("session"),
            o.optString("source"), o.optString("title"), o.optString("subtitle"), o.optString("url"), o.text("master"),
            o.optDouble("position", 0.0), o.optDouble("duration", 0.0),
            o.optJSONObject("next")?.let { Next(it.optString("id"), it.optString("title"), it.optString("subtitle")) },
            o.optJSONArray("segments").each { Segment(it.optString("kind"), it.optDouble("start"), it.optDouble("end")) },
            o.text("picture"), o.text("stream"),
            o.optJSONArray("chapters").each { Chapter(it.optString("title"), it.optDouble("start", 0.0)) }.sortedBy { it.start },
            o.text("mime"),
            o.optJSONArray("audio").each { Audio(it.optString("title"), it.optInt("index", -1), it.text("language").orEmpty()) }
                .filter { it.index >= 0 },
            o.number("audioIndex")?.toInt(), o.text("original").orEmpty(),
            o.optJSONArray("subtitles").each {
                Subtitles(it.optString("title"), it.optInt("index", -1), it.optBoolean("burnIn"), it.text("language").orEmpty(),
                    it.optBoolean("forced"))
            }.filter { it.index >= 0 },
            o.optJSONObject("thumbnails")?.let {
                Thumbnails(it.optInt("width"), it.optInt("height"), it.optInt("columns"), it.optInt("rows"), it.optInt("count"),
                    it.optDouble("interval", 0.0))
            }?.takeIf { it.width > 0 && it.height > 0 && it.columns > 0 && it.rows > 0 && it.count > 0 && it.interval > 0 },
            o.number("cap")?.toInt(), o.number("bitrate")?.toInt(), o.text("network"), o.text("show"))
    }
}

/** A movie, or a show's next episode, part way through or up next: Home's Continue Watching. */
sealed class Watching {
    abstract val key: String
    abstract val last: Double

    data class InMovie(val movie: Movie) : Watching() {
        override val key get() = "movie-${movie.tmdbId}"
        override val last get() = movie.viewing?.last ?: 0.0
    }

    data class InShow(val show: Show, val episode: Episode, override val last: Double) : Watching() {
        override val key get() = "episode-${episode.id}"
    }
}

/** "tmdb:/abc.jpg" as an address; "wide:" first for a backdrop's size, and "small:" for a poster on Connect's wall. A book's
 *  "library:<id>" cover comes from the server instead (BookCover). */
fun pictureUrl(id: String?): String? {
    if (id == null) return null
    val wide = id.startsWith("wide:")
    val small = id.startsWith("small:")
    val rest = id.removePrefix("wide:").removePrefix("small:")
    val colon = rest.indexOf(':').takeIf { it > 0 } ?: return null
    val name = rest.substring(colon + 1)
    val isPath = Regex("""(/[A-Za-z0-9_\-]+)+\.(jpg|png)""").matches(name)
    return when (rest.substring(0, colon)) {
        "tmdb" -> if (isPath) "https://image.tmdb.org/t/p/${if (wide) "w1280" else if (small) "w185" else "w500"}$name" else null
        "tvdb" -> if (isPath) "https://artworks.thetvdb.com$name" else null
        // A book's cover, as the iPhone's: Open Library's by its number, Hardcover's from its own picture folders.
        "openlibrary" -> if (name.isNotEmpty() && name.length <= 12 && name.all { it.isDigit() }) "https://covers.openlibrary.org/b/id/$name-L.jpg?default=false" else null
        "hardcover" -> if (Regex("""/(edition|editions|external_data|book_mappings|books?)/\d{1,12}/[\w.%\-]{1,200}\.(jpg|jpeg|png|webp)""").matches(name))
            "https://assets.hardcover.app$name" else null
        else -> null
    }
}

/** "2 hr 6 min". */
fun runtime(minutes: Int): String = when {
    minutes <= 0 -> ""
    minutes < 60 -> "$minutes min"
    minutes % 60 == 0 -> "${minutes / 60} hr"
    else -> "${minutes / 60} hr ${minutes % 60} min"
}

fun timeLeft(seconds: Double): String = runtime((maxOf(seconds, 60.0) / 60).toInt()) + " left"

/** "2024 · Drama · 2 hr 6 min", leaving out what's empty. */
fun facts(vararg parts: String): String = parts.filter { it.isNotEmpty() }.joinToString(" · ")

/** "27.2 GB". */
fun fileSize(bytes: Long): String = when {
    bytes >= 1_000_000_000 -> "%.2f GB".format(bytes / 1e9)
    bytes >= 1_000_000 -> "%.0f MB".format(bytes / 1e6)
    else -> "${bytes / 1000} KB"
}

/** "eng" as English. */
fun languageNames(codes: List<String>): String = codes.filter { it != "und" }.joinToString(", ") { code ->
    java.util.Locale.forLanguageTag(code).getDisplayLanguage(java.util.Locale.getDefault()).ifEmpty { code.uppercase() }
}
