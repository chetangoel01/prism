@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Warning
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// The helper's `downloads` as the TV reads it, in the iPhone's shapes (Sources/Models.swift: Download, Finding).

/** A download to the server, in qBittorrent. `group` is active, paused, finished or problem. */
data class ServerDownload(
    val hash: String, val title: String, val group: String, val detail: String, val paused: Boolean, val progress: Double,
    val size: Long, val added: Long, val completed: Long?,
) {
    val isComplete: Boolean get() = progress >= 1
    /** Still downloading, whether it is going, waiting or paused. */
    val isUnfinished: Boolean get() = !isComplete && group != "problem"
    val amount: String get() = "${percentDone(progress)} of ${fileSize(size)}"
    /** When it finished; from an older helper, when it was added. */
    val finishedAt: Long get() = completed?.takeIf { it > 0 } ?: added

    /** How far it is, how fast it goes and the time left, or what it waits for; when finished, its size and state. */
    val words: String
        get() = when {
            group == "problem" -> detail
            isComplete -> facts(fileSize(size), detail, SimpleDateFormat("MMM d", Locale.US).format(Date(finishedAt * 1000)))
            paused -> "Paused · $amount"
            else -> facts(amount, detail)
        }

    companion object {
        fun from(o: JSONObject) = ServerDownload(o.optString("hash"), o.optString("title"), o.optString("group"),
            o.optString("detail"), o.optBoolean("paused"), o.optDouble("progress", 0.0), o.optLong("size"), o.optLong("added"),
            o.number("completed")?.toLong())
    }
}

/** A title the selector is finding a copy of, before it is a download. As the iPhone's Finding. */
data class Finding(
    val id: String, val kind: String, val state: String, val title: String, val picture: String?, val tmdbId: Int?,
    val season: Int?, val episodes: List<Int>, val episode: Int?, val upgrade: Boolean, val copies: Int, val speed: Long,
    val next: Double, val waits: String, val after: String, val afterUpgrade: Boolean, val reason: String,
) {
    val isStopped: Boolean get() = state == "stopped"
    /** Searching, trying copies or starting the download: the selector works on one title at a time. */
    val isWorking: Boolean get() = state in listOf("searching", "probing", "moving", "grabbing")

    /** "Season 1, Episodes 1–8", "A 4K copy", or nothing for a movie. */
    val facts: String
        get() {
            if (kind == "tv" && season != null) {
                if (episodes.isEmpty()) return "Season $season"
                val run = episodes == (episodes.first()..episodes.last()).toList()
                return "Season $season, " + when {
                    episodes.size == 1 -> "Episode ${episodes.first()}"
                    run -> "Episodes ${episodes.first()}–${episodes.last()}"
                    else -> "Episodes " + episodes.joinToString(", ")
                }
            }
            return if (upgrade) "A 4K copy" else ""
        }

    /** What the selector is doing: "Trying 3 copies · 12 MB/s", "Waiting its turn, after …", "No copy found yet". */
    val words: String
        get() {
            var said = words(state, next, "")
            if (state == "probing" && copies > 0) {
                said = "Trying $copies ${if (copies == 1) "copy" else "copies"}" + if (speed > 0) " · ${fileSize(speed)}/s" else ""
            } else if (state == "waiting" && waits == "downloads") {
                said = "Waiting for other downloads to finish"
            } else if (state == "waiting" && waits == "turn" && after.isNotEmpty()) {
                said += ", after $after" + if (afterUpgrade) "’s 4K check" else ""
            }
            if (isWorking && episodes.size > 1 && episode != null) said = "Episode $episode: " + said.replaceFirstChar { it.lowercase() }
            return if (isStopped) words(state, next, reason) else said
        }

    /** As Discover lists it, for its page; none without a TMDB number. */
    val found: Found? get() = tmdbId?.let { Found(it, if (kind == "tv") "tv" else "movie", title, "", "", 2, picture, null, null, null) }

    companion object {
        fun from(o: JSONObject) = Finding(o.optString("id"), o.optString("kind"), o.optString("state"), o.optString("title"),
            o.text("picture"), o.number("tmdbId")?.toInt(), o.number("season")?.toInt(),
            o.optJSONArray("episodes")?.let { a -> List(a.length()) { a.optInt(it) } } ?: emptyList(), o.number("episode")?.toInt(),
            o.optBoolean("upgrade"), o.optInt("copies"), o.optLong("speed"), o.optDouble("next", 0.0), o.optString("waits"),
            o.optString("after"), o.optBoolean("afterUpgrade"), o.optString("reason"))

        fun words(state: String, next: Double, reason: String): String = when (state) {
            "searching" -> "Looking for copies"
            "probing" -> "Checking the copies"
            "moving", "grabbing" -> "Starting the download"
            "waiting" -> if (next > 0) "Looking again " + at(next) else "Waiting its turn"
            "cooldown" -> "No copy found yet" + if (next > 0) " · looking again " + at(next) else ""
            "stopped" -> if (reason.isEmpty()) "Stopped looking" else "Stopped looking: $reason"
            else -> "Finding a copy"
        }

        /** "at 7:40 PM", "tomorrow at 7:40 PM" or "Mon at 7:40 PM". */
        private fun at(seconds: Double): String {
            val date = Date((seconds * 1000).toLong())
            val clock = SimpleDateFormat("h:mm a", Locale.US).format(date)
            val day = Calendar.getInstance().apply { setTime(date) }
            val today = Calendar.getInstance()
            fun same(a: Calendar, b: Calendar) = a.get(Calendar.YEAR) == b.get(Calendar.YEAR) && a.get(Calendar.DAY_OF_YEAR) == b.get(Calendar.DAY_OF_YEAR)
            if (same(day, today)) return "at $clock"
            if (same(day, (today.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, 1) })) return "tomorrow at $clock"
            return SimpleDateFormat("EEE", Locale.US).format(date) + " at $clock"
        }
    }
}

/** "99%" for something not yet done: rounded down, so it never reads 100% while it still goes. */
fun percentDone(fraction: Double): String = "${minOf((fraction * 100).toInt(), 99).coerceAtLeast(0)}%"

/** The server's downloads, read again every few seconds while Downloads shows, and each one's poster. */
object Downloads {
    var downloads by mutableStateOf<List<ServerDownload>?>(null)
        private set
    var finding by mutableStateOf<List<Finding>>(emptyList())
        private set
    var warnings by mutableStateOf<List<String>>(emptyList())
        private set
    var freeSpace by mutableStateOf(0L)
        private set
    var speed by mutableStateOf(0L)
        private set
    var failure by mutableStateOf<String?>(null)
        private set
    val pictures = mutableStateMapOf<String, String>()

    fun clear() {
        downloads = null
        finding = emptyList()
        warnings = emptyList()
        failure = null
        pictures.clear()
    }

    suspend fun load() {
        val pairing = Connection.pairing
        try {
            val reply = FrontDoor.call("downloads", timeoutSeconds = 30) as? JSONObject ?: return
            if (pairing != Connection.pairing) return
            val listed = reply.optJSONArray("downloads").each(ServerDownload::from)
            downloads = listed
            finding = reply.optJSONArray("finding").each(Finding::from)
            warnings = reply.texts("warnings")
            freeSpace = reply.optLong("freeSpace")
            speed = reply.optLong("downloadSpeed")
            failure = null
            if (listed.any { it.hash !in pictures }) loadPictures()
        } catch (error: Failure) {
            if (pairing == Connection.pairing) failure = error.message
        }
    }

    private suspend fun loadPictures() {
        val read = runCatching { FrontDoor.call("pictures", timeoutSeconds = 30) as? JSONObject }.getOrNull()?.optJSONObject("pictures") ?: return
        for (hash in read.keys()) read.text(hash)?.let { pictures[hash] = it }
        // Those the server has none for aren't asked about again each time.
        downloads?.forEach { if (it.hash !in pictures) pictures[it.hash] = "" }
    }

    /** Pause, resume or remove (off the list; its files stay); says why not, when the server refused. */
    suspend fun change(action: String, download: ServerDownload): String? {
        val failed = runCatching { FrontDoor.call(action, mapOf("hashes" to listOf(download.hash))) }.exceptionOrNull()
        load()
        return failed?.message
    }
}

/**
 * Downloads: what the server is downloading and finding copies of, as the iPhone's, and what finished lately. It reads
 * itself again every three seconds while it shows: not under a page or the player, nor while the app is away. A
 * download opens its choices: its movie or show, when the library has it, Pause or Resume, and Remove from Downloads,
 * which asks first while it isn't finished; its files always stay.
 */
@Composable
fun DownloadsScreen() {
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val showing = lifecycle.isAtLeast(Lifecycle.State.RESUMED) && pages.isEmpty() && !Player.onScreen
    LaunchedEffect(Connection.pairing, showing) {
        while (showing) {
            Downloads.load()
            delay(3000)
        }
    }
    val all = Downloads.downloads ?: return Waiting(Downloads.failure)
    var choices by remember { mutableStateOf<Choices?>(null) }
    var confirm by remember { mutableStateOf<Choices?>(null) }
    val list = rememberLazyListState()
    FollowTabScroll(list)
    // Problems first, then what is under way, waiting or paused; what the selector stopped looking for and the one it
    // is busy with before the downloads, the ones waiting their turn after them; then what finished, newest first.
    val problems = all.filter { it.group == "problem" }
    val going = all.filter { it.group == "active" || it.group == "paused" }
        .sortedBy { if (it.group == "active") 0 else 1 }
    val looking = Downloads.finding.filter { !it.isStopped }
    val finding = Downloads.finding.filter { it.isStopped } + looking.filter { it.isWorking }
    val later = looking.filter { !it.isWorking }
    val finished = all.filter { it.group == "finished" }.sortedByDescending { it.finishedAt }.take(30)
    LazyColumn(Modifier.fillMaxSize(), state = list, horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(top = TvLook.underTabs + 8.dp, bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item {
            Column(Modifier.width(720.dp).padding(start = 16.dp, bottom = 8.dp)) {
                Text("Downloading to ${Connection.serverName}", style = MaterialTheme.typography.titleLarge)
                Text(facts(if (Downloads.speed > 0) "${fileSize(Downloads.speed)}/s in all" else "",
                    if (Downloads.freeSpace > 0) "${fileSize(Downloads.freeSpace)} free on ${Connection.serverName}" else ""),
                    style = MaterialTheme.typography.bodySmall, color = Color.Gray)
                for (warning in Downloads.warnings) {
                    Text(warning, style = MaterialTheme.typography.bodySmall, color = Color(0xFFFFB340), modifier = Modifier.padding(top = 4.dp))
                }
                Downloads.failure?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = Color(0xFFFFB340), modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
        if (problems.isEmpty() && going.isEmpty() && finding.isEmpty() && later.isEmpty()) {
            item {
                Text("Requested movies and shows download here.", color = Color.Gray,
                    modifier = Modifier.width(720.dp).padding(start = 16.dp, top = 8.dp, bottom = 8.dp))
            }
        }
        findingRows("finding", finding)
        items(problems + going, key = { "download-${it.hash}" }) { download -> DownloadRow(download) { choices = choicesFor(download) { confirm = it } } }
        findingRows("later", later)
        if (finished.isNotEmpty()) {
            item { Heading("Finished") }
            items(finished, key = { "finished-${it.hash}" }) { download -> DownloadRow(download) { choices = choicesFor(download) { confirm = it } } }
        }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
    // Remove's question, once the choices it came from have closed.
    confirm?.let { if (choices == null) ChoicesDialog(it) { confirm = null } }
}

private fun LazyListScope.findingRows(where: String, found: List<Finding>) {
    items(found, key = { "$where-${it.id}" }) { title ->
        DownloadsRow(title.picture, title.title, facts(title.facts, title.words), progress = null, paused = false,
            problem = title.isStopped, onClick = { title.found?.let { pages.add(Page.OfTitle(it)) } })
    }
}

@Composable
private fun Heading(text: String) {
    Text(text, style = MaterialTheme.typography.titleSmall, color = Color.Gray,
        modifier = Modifier.width(720.dp).padding(start = 16.dp, top = 20.dp, bottom = 4.dp))
}

@Composable
private fun DownloadRow(download: ServerDownload, onClick: () -> Unit) {
    DownloadsRow(Downloads.pictures[download.hash]?.ifEmpty { null }, download.title, download.words,
        progress = if (download.isUnfinished) download.progress else null, paused = download.paused && download.isUnfinished,
        problem = download.group == "problem", onClick = onClick)
}

/** A row of Downloads: a small poster, the title, what it is doing, and how far it is. */
@Composable
private fun DownloadsRow(picture: String?, title: String, words: String, progress: Double?, paused: Boolean, problem: Boolean, onClick: () -> Unit) {
    ListItem(selected = false, onClick = onClick, modifier = Modifier.width(720.dp),
        leadingContent = {
            Box(Modifier.width(36.dp).height(54.dp).clip(RoundedCornerShape(5.dp)).background(Color(0xFF26262C))) {
                AsyncImage(model = pictureUrl(picture), contentDescription = null, contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize())
            }
        },
        headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = {
            Column {
                Text(words, maxLines = 2, overflow = TextOverflow.Ellipsis, color = if (problem) Color(0xFFFFB340) else Color.Unspecified)
                if (progress != null) {
                    Box(Modifier.padding(top = 6.dp).fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp))
                        .background(Color.White.copy(alpha = 0.25f))) {
                        Box(Modifier.fillMaxWidth(progress.toFloat().coerceIn(0.01f, 1f)).height(4.dp)
                            .background(if (paused) Color.Gray else Color.White))
                    }
                }
            }
        },
        trailingContent = {
            when {
                problem -> Icon(Icons.Filled.Warning, contentDescription = "Needs you", tint = Color(0xFFFFB340))
                paused -> Text("Paused", style = MaterialTheme.typography.labelMedium, color = Color.Gray)
                progress != null -> Text(percentDone(progress), style = MaterialTheme.typography.labelMedium)
            }
        })
}

/** A download's choices: its movie or show, when the library has it; Pause or Resume; Remove from Downloads. */
private fun choicesFor(download: ServerDownload, choose: (Choices) -> Unit): Choices {
    val picture = Downloads.pictures[download.hash]?.ifEmpty { null }
    val movie = picture?.let { p -> Store.library?.movies?.firstOrNull { it.picture == p } }
    val show = picture?.let { p -> Store.library?.shows?.firstOrNull { it.picture == p } }
    val shortTitle = download.title.substringBefore(" (").ifEmpty { download.title }
    return Choices(download.title, buildList {
        if (movie != null) add(Choice("Open Movie") { pages.add(Page.OfMovie(movie)); null })
        if (show != null) add(Choice("Open Show") { pages.add(Page.OfShow(show)); null })
        // Resume leaves a finished download alone, as Resume All does: it would start sharing it again.
        if (!download.paused) add(Choice("Pause") { Downloads.change("pause", download) })
        else if (!download.isComplete) add(Choice("Resume") { Downloads.change("resume", download) })
        if (download.isComplete && download.group == "finished") {
            add(Choice("Remove from Downloads") { Downloads.change("remove", download) })
        } else {
            add(Choice("Remove from Downloads…") {
                choose(Choices("Remove “$shortTitle” from Downloads?", listOf(
                    Choice("Remove from Downloads") { Downloads.change("remove", download) },
                ), message = "Downloaded files stay on the drive." + if (!download.isComplete)
                    " An unfinished movie or show won’t download again by itself. To get it later, delete it on another device and request it again."
                else ""))
                null
            })
        }
    })
}
