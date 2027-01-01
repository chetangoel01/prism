package prism.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

// Discover's replies as the TV reads them, in the iPhone's shapes (Sources/Models.swift): SearchResults.Title,
// Discovery, TitleAbout, TitleDetails, RequestOutcome and RequestList. Only what the TV shows.

/** A movie or a show as Discover lists it (the helper's search result): Seerr's state for it in `status`. */
data class Found(
    val id: Int, val type: String, val title: String, val year: String, val summary: String, val status: Int,
    val picture: String?, val date: String?, val backdrop: String?, val rank: Int?,
) {
    val key: String get() = "$type:$id"
    val isMovie: Boolean get() = type == "movie"

    /** Seerr's state for it in words: "Requested", "In your library" and so on, or nothing. */
    val note: String get() = noteOf(status)

    /** "Out Dec 16" or "Premieres Dec 25" for a date still to come; nothing otherwise. */
    val coming: String
        get() {
            val day = runCatching { LocalDate.parse(date ?: return "") }.getOrNull() ?: return ""
            if (!day.isAfter(LocalDate.now())) return ""
            val words = day.format(DateTimeFormatter.ofPattern("MMM d", Locale.US))
            return if (isMovie) "Out $words" else "Premieres $words"
        }

    companion object {
        fun from(o: JSONObject) = Found(o.optInt("id"), o.optString("type"), o.optString("title"), o.optString("year"),
            o.optString("summary"), o.optInt("status"), o.text("picture"), o.text("date"), o.text("backdrop"),
            o.number("rank")?.toInt())

        fun list(array: JSONArray?) = array.each(::from).filter { it.id > 0 && it.type in listOf("movie", "tv") }

        fun noteOf(status: Int) = when (status) {
            2, 3 -> "Requested"
            4 -> "Partly in your library"
            5 -> "In your library"
            6 -> "Blocked"
            else -> ""
        }
    }
}

/** A top list on Discover: IMDb's, Letterboxd's or Rotten Tomatoes'. */
data class ChartSummary(val id: String, val name: String, val count: Int, val pictures: List<String>)

/** A streaming service to browse by, with TMDB's number for it. */
data class Service(val id: Int, val name: String, val picture: String?)

/** The helper's `browse`: Discover's rows. */
data class Discovery(
    val featured: List<Found>, val trending: List<Found>, val movies: List<Found>, val shows: List<Found>,
    val coming: List<Found>, val because: List<Pair<String, List<Found>>>, val charts: List<ChartSummary>,
    val services: List<Service>,
) {
    companion object {
        fun from(o: JSONObject) = Discovery(Found.list(o.optJSONArray("featured")), Found.list(o.optJSONArray("trending")),
            Found.list(o.optJSONArray("movies")), Found.list(o.optJSONArray("shows")), Found.list(o.optJSONArray("coming")),
            o.optJSONArray("because").each { it.optString("name") to Found.list(it.optJSONArray("results")) }
                .filter { it.second.isNotEmpty() }.distinctBy { it.first },
            o.optJSONArray("charts").each { ChartSummary(it.optString("id"), it.optString("name"), it.optInt("count"), it.texts("pictures")) }
                .distinctBy { it.id },
            o.optJSONArray("services").each { Service(it.optInt("id"), it.optString("name"), it.text("picture")) }.distinctBy { it.id })
    }
}

/** The helper's `about`: a title's ratings, trailer, cast and more like it. */
data class TitleAbout(
    val imdb: Double?, val tomatoes: Int?, val audience: Int?, val letterboxd: Double?, val trailer: String?,
    val backdrop: String?, val runtime: Int, val genres: List<String>, val certification: String, val tagline: String,
    val networks: List<String>, val seasons: Int?, val streaming: List<String>, val cast: List<Person>, val more: List<Found>,
) {
    data class Person(val id: Int, val name: String, val character: String, val picture: String?)

    /** "IMDb 8.4 · Rotten Tomatoes 92% · Letterboxd 4.4", leaving out what there is no score for. */
    val ratings: String
        get() = listOfNotNull(
            imdb?.let { "IMDb %.1f".format(Locale.US, it) },
            tomatoes?.let { "Rotten Tomatoes $it%" },
            letterboxd?.let { "Letterboxd %.1f".format(Locale.US, it) },
        ).joinToString(" · ")

    companion object {
        fun from(o: JSONObject): TitleAbout {
            val ratings = o.optJSONObject("ratings")
            val tomatoes = ratings?.optJSONObject("rottenTomatoes")
            return TitleAbout(ratings?.optJSONObject("imdb")?.number("score"), tomatoes?.number("critics")?.toInt(),
                tomatoes?.number("audience")?.toInt(), ratings?.optJSONObject("letterboxd")?.number("score"),
                o.text("trailer")?.takeIf { Regex("[A-Za-z0-9_-]{6,20}").matches(it) }, o.text("backdrop"), o.optInt("runtime"),
                o.texts("genres"), o.optString("certification"), o.optString("tagline"), o.texts("networks"),
                o.number("seasons")?.toInt(), o.texts("streaming"),
                o.optJSONArray("cast").each { Person(it.optInt("id"), it.optString("name"), it.optString("character"), it.text("picture")) },
                Found.list(o.optJSONArray("more")))
        }
    }
}

/** The helper's `title`: whether it can be asked for now, and each season's. */
data class TitleDetails(val status: Int?, val canRequest: Boolean, val message: String, val seasons: List<Season>) {
    data class Season(val number: Int, val episodes: Int, val requestable: Boolean)

    /** The seasons not yet asked for. */
    val requestable: Set<Int> get() = seasons.filter { it.requestable }.map { it.number }.toSet()

    companion object {
        fun from(o: JSONObject) = TitleDetails(o.number("status")?.toInt(), o.optBoolean("canRequest"), o.optString("message"),
            o.optJSONArray("seasons").each { Season(it.optInt("number"), it.optInt("episodes"), it.optBoolean("requestable")) })
    }
}

/** The helper's `request`: what Seerr said. */
data class RequestOutcome(val outcome: String, val message: String, val detail: String?) {
    /** Seerr has the request: not when it was turned down, or may never have got there. */
    val wasSent: Boolean get() = outcome in listOf("requested", "pending", "duplicate")
    val words: String get() = listOfNotNull(message.ifEmpty { null }, detail?.ifEmpty { null }).joinToString(" ")

    companion object {
        fun from(o: JSONObject) = RequestOutcome(o.optString("outcome"), o.optString("message"), o.text("detail"))
    }
}

/** A title someone asked for that isn't all in the library yet: its newest request's state, or what the selector does. */
data class Asked(val type: String, val title: String, val year: String, val picture: String?, val tmdbId: Int?, val note: String) {
    /** As Discover lists it, for its page; none for one without a TMDB number. */
    val found: Found?
        get() = tmdbId?.let { Found(it, type, title, year, "", if (note == "Partly in your library") 4 else 2, picture, null, null, null) }

    companion object {
        /**
         * The helper's `requests` as the iPhone's Your Requests lists them (ActiveRequest): a title once, with its
         * requests and the selector's jobs for it; while the selector looks for a missing part, or while a request is
         * open and the title isn't all in. Movies waiting for a 4K copy are left out: the library has them.
         */
        fun from(o: JSONObject): List<Asked> {
            class Item(val type: String, var title: String, var year: String, var picture: String?, val tmdbId: Int?,
                       val tvdbId: Int?) {
                val statuses = mutableListOf<Pair<String, Boolean>>()
                val looking = mutableListOf<String>()
            }
            val items = mutableListOf<Item>()
            fun find(type: String, tmdb: Int?, tvdb: Int?, title: String) = items.firstOrNull {
                it.type == type && if (tmdb != null || tvdb != null) (tmdb != null && it.tmdbId == tmdb) || (tvdb != null && it.tvdbId == tvdb)
                else it.title.equals(title, ignoreCase = true)
            }
            for (request in o.optJSONArray("requests").each { it }) {
                val type = request.optString("type")
                val tmdb = request.number("tmdbId")?.toInt()
                val tvdb = request.number("tvdbId")?.toInt()
                val item = find(type, tmdb, tvdb, request.optString("title"))
                    ?: Item(type, request.optString("title"), request.optString("year"), request.text("picture"), tmdb, tvdb).also { items.add(it) }
                val status = request.optString("status")
                item.statuses.add(status to (request.optBoolean("done") || status == "In your library"))
            }
            for (job in o.optJSONArray("looking").each { it }) {
                if (job.flag("upgrade") != false) continue
                val tmdb = job.number("tmdbId")?.toInt()
                val tvdb = job.number("tvdbId")?.toInt()
                // A show's row the helper keys by its request ("request:12", one Sonarr wasn't given) still names its TVDB ID.
                val type = if (job.optString("id").startsWith("tv:") || tvdb != null) "tv" else "movie"
                val title = if (tmdb == null) job.optString("title").replace(Regex(" S\\d+E\\d+$"), "") else job.optString("title")
                val item = find(type, tmdb, tvdb, title)
                    ?: Item(type, title, "", job.text("picture"), tmdb, tvdb).also { items.add(it) }
                if (item.picture == null) item.picture = job.text("picture")
                item.looking.add(job.optString("state"))
            }
            return items.filter { item ->
                item.looking.isNotEmpty() || (item.statuses.any { !it.second } && item.statuses.none { it.first == "In your library" })
            }.map { item ->
                Asked(item.type, item.title, item.year, item.picture, item.tmdbId,
                    if (item.looking.isNotEmpty()) (if (item.looking.first() == "stopped") "Stopped looking" else "Looking for a copy")
                    else item.statuses.firstOrNull()?.first.orEmpty())
            }
        }
    }
}

/** The helper's `person`: who they are and what they made. */
data class PersonDetails(val name: String, val department: String, val born: String, val place: String, val biography: String,
                         val picture: String?, val cast: List<Found>, val directing: List<Found>) {
    companion object {
        fun from(o: JSONObject) = PersonDetails(o.optString("name"), o.optString("department"), o.optString("born"),
            o.optString("place"), o.optString("biography"), o.text("picture"), Found.list(o.optJSONArray("cast")),
            Found.list(o.optJSONArray("directing")))
    }
}

/** A genre by its name, with TMDB's number for movies, for shows or both. TMDB's shows join some movie genres in one. */
data class Genre(val name: String, val movie: Int?, val tv: Int?) {
    companion object {
        private val joined = mapOf("Action & Adventure" to listOf("Action", "Adventure"),
            "Sci-Fi & Fantasy" to listOf("Science Fiction", "Fantasy"), "War & Politics" to listOf("War"))

        fun all(o: JSONObject): List<Genre> {
            val movies = o.optJSONArray("movie").each { it.optString("name") to it.optInt("id") }.toMap()
            val shows = mutableMapOf<String, Int>()
            for ((name, id) in o.optJSONArray("tv").each { it.optString("name") to it.optInt("id") }) {
                val under = joined[name].orEmpty().filter { it in movies }
                for (each in under.ifEmpty { listOf(name) }) shows.putIfAbsent(each, id)
            }
            return (movies.keys + shows.keys).sorted().map { Genre(it, movies[it], shows[it]) }
        }
    }
}

/**
 * What a list page shows: a top list, or Explore's titles, by genre, by streaming service, Bollywood's (Hindi movies
 * and shows), or every movie or show. `choice` is what it opens with; Bollywood's language stays Hindi.
 */
data class Listing(val name: String, val chart: String? = null, val genre: Genre? = null, val service: Service? = null,
                   val choice: ExploreChoice? = null, val bollywood: Boolean = false) {
    /** What the page is for, which its Clear goes back to: a genre's titles, for movies where the genre has them; a
     *  service's; Bollywood's; or every movie. */
    val base: ExploreChoice
        get() = ExploreChoice(type = if (genre != null && genre.movie == null) "tv" else "movie", genre = genre, service = service,
                              language = if (bollywood) BOLLYWOOD else null)

    /** What it opens with: the choice given (a row's See All, or All Shows), else what it is for. */
    val start: ExploreChoice get() = choice ?: base
}

/** Bollywood's movies and shows, by the language TMDB says they were made in. */
const val BOLLYWOOD = "hi"

/** Explore's titles: movies or shows in one order, narrowed by any of genre, decade, lowest score, streaming service and
 *  original language, as the phone's Explore (ExploreChoice in Sources/Discover.swift). */
data class ExploreChoice(val type: String = "movie", val sort: String = "popular", val genre: Genre? = null, val decade: Int? = null,
                         val rating: Int? = null, val service: Service? = null, val language: String? = null) {
    val genreId: Int? get() = if (type == "movie") genre?.movie else genre?.tv

    /** The same for movies or shows; a genre only the other has is dropped. */
    fun of(type: String): ExploreChoice = copy(type = type).let { if (it.genreId == null) it.copy(genre = null) else it }

    fun fields(page: Int): Map<String, Any?> = mapOf("type" to type, "sort" to sort, "page" to page, "genre" to genreId,
        "decade" to decade, "rating" to rating, "service" to service?.id, "language" to language)
}

/**
 * Discover, read from the server: its rows, the requests, each title's ratings and request state as they are read,
 * and what this TV asked for since, which the rows mark at once.
 */
object Discover {
    var rows by mutableStateOf<Discovery?>(null)
        private set
    var asked by mutableStateOf<List<Asked>>(emptyList())
        private set
    var genres by mutableStateOf<List<Genre>>(emptyList())
        private set
    var failure by mutableStateOf<String?>(null)
        private set
    val abouts = mutableStateMapOf<String, TitleAbout>()
    val details = mutableStateMapOf<String, TitleDetails>()
    /** Titles requested from this TV since the rows were read: their new state, by key. */
    val requested = mutableStateMapOf<String, Int>()

    fun clear() {
        rows = null
        asked = emptyList()
        genres = emptyList()
        failure = null
        abouts.clear()
        details.clear()
        requested.clear()
    }

    /** Seerr's state for a title, with what this TV asked for since. */
    fun status(title: Found): Int = requested[title.key] ?: details[title.key]?.status ?: title.status

    /** Everything Discover opens with, in one call (the helper's `screen`): its rows, the requests and the genres, and
     *  each title's request state and the big pictures' ratings, where the server has read them ahead. */
    suspend fun load() {
        val pairing = Connection.pairing
        val reply = try {
            FrontDoor.call("screen", mapOf("names" to listOf("discover"), "fresh" to false), timeoutSeconds = 60) as? JSONObject
        } catch (error: Failure) {
            if (rows == null && pairing == Connection.pairing) failure = error.message
            return
        }
        if (pairing != Connection.pairing || reply == null) return
        var read: Discovery? = null
        for (answer in reply.optJSONArray("answers").each { it }) {
            val data = answer.optJSONObject("data") ?: continue
            val fields = answer.optJSONObject("fields")
            when (answer.optString("action")) {
                "browse" -> read = Discovery.from(data)
                "requests" -> asked = Asked.from(data)
                "genres" -> genres = Genre.all(data)
                "about" -> fields?.let { abouts["${it.optString("type")}:${it.optInt("id")}"] = TitleAbout.from(data) }
                "title" -> fields?.let { details["${it.optString("type")}:${it.optInt("id")}"] = TitleDetails.from(data) }
            }
        }
        if (read != null) {
            rows = read
            requested.clear()
            failure = null
        } else if (rows == null) {
            failure = "Discover couldn’t be read from ${Connection.serverName}."
        }
    }

    suspend fun loadRequests() {
        val pairing = Connection.pairing
        val read = runCatching { FrontDoor.call("requests", timeoutSeconds = 60) as? JSONObject }.getOrNull() ?: return
        if (pairing == Connection.pairing) asked = Asked.from(read)
    }

    /** TMDB's genres on their own, for a list's Genre filter or Bollywood's, where Discover wasn't read yet. */
    suspend fun loadGenres() {
        if (genres.isNotEmpty()) return
        val pairing = Connection.pairing
        val read = runCatching { FrontDoor.call("genres", timeoutSeconds = 30) as? JSONObject }.getOrNull() ?: return
        if (pairing == Connection.pairing && genres.isEmpty()) genres = Genre.all(read)
    }

    suspend fun loadAbout(title: Found) {
        if (abouts.containsKey(title.key)) return
        val pairing = Connection.pairing
        val read = runCatching { FrontDoor.call("about", mapOf("type" to title.type, "id" to title.id), timeoutSeconds = 30) as? JSONObject }
            .getOrNull() ?: return
        if (pairing == Connection.pairing) abouts[title.key] = TitleAbout.from(read)
    }

    /** The title's request state, read again; says why not, when it couldn't be. */
    suspend fun loadDetails(title: Found): String? {
        val pairing = Connection.pairing
        return try {
            val read = FrontDoor.call("title", mapOf("type" to title.type, "id" to title.id), timeoutSeconds = 30) as? JSONObject
            if (read != null && pairing == Connection.pairing) details[title.key] = TitleDetails.from(read)
            null
        } catch (error: Failure) {
            error.message
        }
    }

    /** Asks for a movie, or a show's seasons; the outcome in Seerr's words, and whether it took. */
    suspend fun request(title: Found, seasons: List<Int>?): Pair<Boolean, String> {
        val (took, words) = try {
            val reply = FrontDoor.call("request", mapOf("type" to title.type, "id" to title.id,
                "seasons" to if (title.isMovie) null else seasons), timeoutSeconds = 60) as? JSONObject
            val outcome = reply?.let { RequestOutcome.from(it) }
            (outcome?.wasSent == true) to (outcome?.words ?: "")
        } catch (error: Failure) {
            false to (error.message ?: "")
        }
        if (took) requested[title.key] = 2
        loadDetails(title)
        // The server's own state, where it says more than "requested" (in the library, partly or wholly, or blocked).
        details[title.key]?.let { if (!it.canRequest && it.status != null && it.status > 2) requested[title.key] = it.status }
        loadRequests()
        return took to words
    }
}

/**
 * Bollywood: Discover narrowed by its switch to titles made in Hindi. Movies and shows from Explore, each row one of its
 * choices, and the movies and shows the library has that were made in Hindi (from the library itself). The switch is
 * kept while the app runs and forgotten with the server; the rows are read once for each server, and again after an hour.
 */
object Bollywood {
    /** Whether Discover shows Bollywood's titles, not everything. */
    var on by mutableStateOf(false)

    /** A row: its name and the choice behind it, which See All opens with every filter. */
    class Row(val name: String, val choice: ExploreChoice)

    val ROWS = listOf(
        Row("Popular Movies", ExploreChoice(language = BOLLYWOOD)),
        Row("Popular Shows", ExploreChoice(type = "tv", language = BOLLYWOOD)),
        Row("New Movies", ExploreChoice(sort = "new", language = BOLLYWOOD)),
        Row("New Shows", ExploreChoice(type = "tv", sort = "new", language = BOLLYWOOD)),
        Row("Top Rated Movies", ExploreChoice(sort = "top", language = BOLLYWOOD)),
        Row("Top Rated Shows", ExploreChoice(type = "tv", sort = "top", language = BOLLYWOOD)),
        Row("Best of the 2010s", ExploreChoice(sort = "top", decade = 2010, language = BOLLYWOOD)),
        Row("Best of the 2000s", ExploreChoice(sort = "top", decade = 2000, language = BOLLYWOOD)),
        Row("Best of the ’90s", ExploreChoice(sort = "top", decade = 1990, language = BOLLYWOOD)),
        Row("Best of the ’70s", ExploreChoice(sort = "top", decade = 1970, language = BOLLYWOOD)),
    )

    /** The genres it offers to browse, as TMDB names them, where the server's list has them. */
    val GENRES = listOf("Romance", "Comedy", "Drama", "Action", "Thriller", "Crime", "Family", "Music", "History")

    /** Each row's titles, by its name, once read; a row Seerr gave nothing for is empty, and one it couldn't read is
     *  missing (or as it was last read). */
    var rows by mutableStateOf<Map<String, List<Found>>?>(null)
        private set
    var failure by mutableStateOf<String?>(null)
        private set
    private var readAt = 0L

    fun clear() {
        on = false
        rows = null
        failure = null
        readAt = 0L
    }

    /** The movies and shows in the library made in Hindi, as the server names the language, newest first: a show once it
     *  has an episode. */
    fun owned(library: Library): List<Any> = (library.movies.filter { it.language == "Hindi" }.map { it to it.added } +
        library.shows.filter { it.language == "Hindi" && it.owned > 0 }.map { it to it.added })
        .sortedByDescending { it.second }.map { it.first }

    /** The big pictures: the most popular movies and shows with a backdrop. */
    fun featured(): List<Found> {
        val read = rows ?: return emptyList()
        fun popular(row: String, most: Int) = read[row].orEmpty().filter { it.backdrop != null }.take(most)
        return (popular("Popular Movies", 4) + popular("Popular Shows", 2)).distinctBy { it.key }
    }

    /** Every row at once, a few calls at a time; Discover shows them as they all come. */
    suspend fun load(again: Boolean = false) {
        if (rows != null && !again && System.currentTimeMillis() - readAt < 3_600_000) return
        val pairing = Connection.pairing
        val failures = mutableListOf<String>()
        val read = ROWS.mapLimited(3) { row ->
            row.name to try {
                val reply = FrontDoor.call("explore", row.choice.fields(1), timeoutSeconds = 60) as? JSONObject
                Found.list(reply?.optJSONArray("results"))
            } catch (error: Failure) {
                failures.add(error.message ?: "")
                null
            }
        }
        if (pairing != Connection.pairing) return
        if (read.all { it.second == null }) {
            if (rows == null) failure = failures.firstOrNull()?.ifEmpty { null } ?: "Bollywood couldn’t be read from ${Connection.serverName}."
            return
        }
        // A row that couldn't be read keeps what it had, and is read again the next time Bollywood shows, not an hour on.
        rows = rows.orEmpty() + read.mapNotNull { (name, found) -> found?.let { name to it } }
        failure = null
        readAt = if (failures.isEmpty()) System.currentTimeMillis() else 0L
    }
}
