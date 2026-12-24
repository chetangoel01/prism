@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.tv.material3.Button
import androidx.tv.material3.Card
import androidx.tv.material3.CardDefaults
import androidx.tv.material3.Checkbox
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.FilterChip
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * A title from Discover: its picture, facts and ratings, and Request, or where it stands: Requested, In Your Library
 * (with Play or Episodes). A show's seasons are chosen in a list over the page. Its trailer opens in YouTube; then its
 * cast, more like it, and its details.
 */
@Composable
fun DiscoverPage(title: Found, askSeasons: Boolean) {
    val about = Discover.abouts[title.key]
    val details = Discover.details[title.key]
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val first = remember { FocusRequester() }
    var unread by remember { mutableStateOf<String?>(null) }
    var said by remember { mutableStateOf<String?>(null) }
    var sending by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var pageFocused by remember { mutableStateOf(false) }
    val onTop by rememberUpdatedState(LocalOnTop.current)
    LaunchedEffect(title.key) {
        launch { Discover.loadAbout(title) }
        if (title.isMovie) launch { Store.loadLogo(title.id) }
        unread = Discover.loadDetails(title)
        if (askSeasons && !title.isMovie && Discover.details[title.key]?.canRequest == true) picking = true
    }
    LaunchedEffect(Unit) { runCatching { first.requestFocus() } }

    val movie = if (title.isMovie) Store.library?.movies?.firstOrNull { it.tmdbId == title.id } else null
    val show = if (!title.isMovie) Store.library?.shows?.firstOrNull { it.tmdbId == title.id && it.owned > 0 } else null
    val status = Discover.status(title)
    val canAsk = details?.canRequest ?: (status in 0..1)
    val state = if (canAsk) null else Found.noteOf(status).ifEmpty { null }
    val looking = Discover.asked.firstOrNull { it.type == title.type && it.tmdbId == title.id }?.note
    val line = unread ?: said ?: looking?.takeIf { state != null && it != state }
        ?: details?.message?.takeIf { !canAsk && state == null && it.isNotEmpty() }

    fun ask(seasons: List<Int>?) {
        sending = true
        scope.launch {
            val (took, words) = Discover.request(title, seasons)
            said = words.ifEmpty { if (took) "Requested." else "${Connection.serverName} couldn’t ask for it." }
            sending = false
            // Request may have given way, with focus, to what it became: then focus goes to the first button rather
            // than to nothing. Anywhere else on the page, it stays where the remote took it meanwhile.
            val lost = withTimeoutOrNull(1000) { snapshotFlow { pageFocused }.first { !it } } != null
            if (lost && onTop && !Player.onScreen) runCatching { first.requestFocus() }
        }
    }

    CompositionLocalProvider(LocalBringIntoViewSpec provides ScrollWhenNeeded) {
    LazyColumn(Modifier.fillMaxSize().onFocusChanged { pageFocused = it.hasFocus }, contentPadding = PaddingValues(bottom = 40.dp)) {
        item {
            TitleTop(title.backdrop ?: about?.backdrop, Store.logos[title.id].takeIf { title.isMovie && movie != null }, title.title,
                facts(title.year, about?.certification.orEmpty(), runtime(about?.runtime ?: 0),
                    about?.genres?.take(3)?.joinToString(", ").orEmpty(), if (title.isMovie) "" else seasonsWords(about?.seasons)),
                title.summary.ifEmpty { about?.tagline.orEmpty() }, about?.ratings.orEmpty(), line) {
                var focusFirst = true
                fun firstOne(modifier: Modifier = Modifier) = if (focusFirst) { focusFirst = false; modifier.focusRequester(first) } else modifier
                if (movie != null && movie.canPlay) {
                    val play = remember { FocusRequester() }
                    Button(onClick = { Opener.last = play; Player.play("movie", movie.tmdbId.toString()) },
                        modifier = firstOne().focusRequester(play)) {
                        Icon(Icons.Filled.PlayArrow, contentDescription = null)
                        Text(if (movie.viewing?.resumeAt != null) "Resume" else "Play", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                }
                if (show != null) {
                    val episodes = remember { FocusRequester() }
                    Button(onClick = { Opener.last = episodes; pages.add(Page.OfShow(show)) }, modifier = firstOne().focusRequester(episodes)) {
                        Icon(Icons.Filled.PlayArrow, contentDescription = null)
                        Text("Episodes", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                }
                when {
                    unread != null -> OutlinedButton(onClick = { scope.launch { unread = Discover.loadDetails(title) } }, modifier = firstOne()) {
                        Icon(Icons.Filled.Refresh, contentDescription = null)
                        Text("Try Again", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                    state != null -> OutlinedButton(onClick = {}, modifier = firstOne()) {
                        Icon(Icons.Filled.Check, contentDescription = null)
                        Text(state.replace("in your library", "in Your Library").replace("In your library", "In Your Library"),
                            softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                    canAsk -> {
                        val press = {
                            if (title.isMovie) ask(null)
                            else if (Discover.details[title.key] != null) picking = true
                            else scope.launch { unread = Discover.loadDetails(title); if (unread == null) picking = true }
                        }
                        val words = when {
                            sending -> "Requesting…"
                            title.isMovie -> "Request"
                            status == 4 || show != null -> "Request More Seasons"
                            else -> "Request"
                        }
                        if (movie == null && show == null) {
                            Button(onClick = { if (!sending) press() }, modifier = firstOne()) {
                                Icon(Icons.Filled.Add, contentDescription = null)
                                Text(words, softWrap = false, modifier = Modifier.padding(start = 6.dp))
                            }
                        } else {
                            OutlinedButton(onClick = { if (!sending) press() }, modifier = firstOne()) {
                                Icon(Icons.Filled.Add, contentDescription = null)
                                Text(words, softWrap = false, modifier = Modifier.padding(start = 6.dp))
                            }
                        }
                    }
                }
                about?.trailer?.let { trailer ->
                    OutlinedButton(onClick = {
                        // In YouTube, as the TV's own apps open trailers; Back comes back here.
                        val opened = runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.youtube.com/watch?v=$trailer")))
                        }.isSuccess
                        if (!opened) said = "This TV has no app to play the trailer in."
                    }, modifier = firstOne()) {
                        Icon(Icons.Filled.PlayArrow, contentDescription = null)
                        Text("Trailer", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                }
            }
        }
        val cast = about?.cast.orEmpty().distinctBy { it.id }
        if (cast.isNotEmpty()) {
            shelf("Cast") {
                items(cast, key = { it.id }) { person ->
                    PersonCard(person.picture, person.name, person.character) { pages.add(Page.OfPerson(person.id, person.name)) }
                }
            }
        }
        titles("More Like This", about?.more.orEmpty())
        item {
            Information(listOf(
                (if (title.isMovie) "Released" else "First aired") to day(title.date, title.year),
                "Runtime" to runtime(about?.runtime ?: 0),
                "Rated" to about?.certification.orEmpty(),
                "Genres" to about?.genres.orEmpty().joinToString(", "),
                "Network" to about?.networks.orEmpty().joinToString(", "),
                "Seasons" to (about?.seasons?.takeIf { !title.isMovie && it > 0 }?.toString() ?: ""),
                "Streaming on" to about?.streaming.orEmpty().joinToString(", "),
            ))
        }
    }
    }
    val asking = Discover.details[title.key]
    if (picking && asking != null && LocalOnTop.current) {
        SeasonsDialog(title, asking, dismiss = { picking = false }) { seasons ->
            picking = false
            ask(seasons)
        }
    }
}

private fun seasonsWords(count: Int?) = count?.takeIf { it > 0 }?.let { "$it season" + if (it == 1) "" else "s" } ?: ""

/** "Dec 16, 2026", else the year. */
private fun day(date: String?, year: String): String =
    runCatching { LocalDate.parse(date ?: "").format(DateTimeFormatter.ofPattern("MMM d, yyyy", Locale.US)) }.getOrNull() ?: year

/** What the Request button of a show's seasons says: "Request Season 2", "Request All 4 Seasons", "Request 3 Seasons",
 *  or "Pick Seasons" when none is ticked. As the iPhone's. */
fun seasonsName(ticked: Set<Int>, all: Set<Int>): String = when (ticked.size) {
    0 -> "Pick Seasons"
    1 -> "Request ${if (ticked.first() == 0) "Specials" else "Season ${ticked.first()}"}"
    all.size -> "Request All ${ticked.size} Seasons"
    else -> "Request ${ticked.size} Seasons"
}

/** A show's seasons to ask for, ticked as Settings' "Seasons to Request" has it on the other devices; those already in
 *  the library or asked for are shown but can't be ticked. */
@Composable
private fun SeasonsDialog(title: Found, details: TitleDetails, dismiss: () -> Unit, ask: (List<Int>) -> Unit) {
    val requestable = details.requestable
    val all = details.seasons.map { it.number }.toSet()
    val ticked = remember { mutableStateListOf<Int>().apply { addAll(Preferences.startingSeasons(requestable)) } }
    val first = remember { FocusRequester() }
    val send = remember { FocusRequester() }
    val shown = details.seasons.sortedBy { if (it.number == 0) Int.MAX_VALUE else it.number }
    // Down from the last season goes to Request, the button the dialog is for, rather than whichever is nearer.
    val last = shown.lastOrNull { it.requestable }?.number
    Dialog(onDismissRequest = dismiss) {
        Column(Modifier.width(460.dp).clip(RoundedCornerShape(16.dp)).background(Color(0xFF202026)).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title.title, style = MaterialTheme.typography.titleMedium, color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text("Choose the seasons to ask for.", style = MaterialTheme.typography.bodySmall, color = Color.Gray)
            LazyColumn(Modifier.heightIn(max = 300.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                if (requestable.size > 1) {
                    item {
                        val everything = ticked.toSet() == requestable
                        ListItem(selected = false, onClick = { ticked.clear(); if (!everything) ticked.addAll(requestable) },
                            modifier = Modifier.focusRequester(first),
                            headlineContent = { Text("All Seasons") },
                            trailingContent = { Checkbox(checked = everything, onCheckedChange = null) })
                    }
                }
                items(shown, key = { it.number }) { season ->
                    val name = if (season.number == 0) "Specials" else "Season ${season.number}"
                    val episodes = if (season.episodes > 0) "${season.episodes} episode" + if (season.episodes == 1) "" else "s" else ""
                    ListItem(selected = false, enabled = season.requestable,
                        onClick = { if (season.number in ticked) ticked.remove(season.number) else ticked.add(season.number) },
                        modifier = (if (requestable.size <= 1 && season.requestable) Modifier.focusRequester(first) else Modifier)
                            .then(if (season.number == last) Modifier.focusProperties { down = send } else Modifier),
                        headlineContent = { Text(name) },
                        supportingContent = { Text(if (season.requestable) episodes else facts(episodes, "Asked for or in your library")) },
                        trailingContent = { Checkbox(checked = season.number in ticked || !season.requestable, onCheckedChange = null,
                            enabled = season.requestable) })
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp)) {
                Button(onClick = { if (ticked.isNotEmpty()) ask(ticked.sorted()) }, modifier = Modifier.focusRequester(send)) {
                    Text(seasonsName(ticked.toSet(), all))
                }
                OutlinedButton(onClick = dismiss) { Text("Cancel") }
            }
        }
        LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
    }
}

/** A person's picture, name and part. */
@Composable
fun PersonCard(picture: String?, name: String, part: String, onClick: () -> Unit) {
    PosterCard(picture, name, part, onClick = onClick)
}

/** Someone from a title's cast or a search: who they are, then what they were in and what they directed. */
@Composable
fun PersonPage(id: Int, name: String) {
    var person by remember { mutableStateOf<PersonDetails?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(id) {
        try {
            person = (FrontDoor.call("person", mapOf("id" to id), timeoutSeconds = 30) as? JSONObject)?.let { PersonDetails.from(it) }
        } catch (error: Failure) {
            failure = error.message
        }
    }
    val found = person ?: return Waiting(failure)
    CompositionLocalProvider(LocalBringIntoViewSpec provides ScrollWhenNeeded) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = 48.dp, bottom = 40.dp)) {
        item {
            Row(Modifier.padding(horizontal = TvLook.margin), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                Box(Modifier.width(150.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(12.dp)).background(Color(0xFF26262C))) {
                    AsyncImage(model = pictureUrl(found.picture), contentDescription = found.name, contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize())
                }
                Column(Modifier.width(560.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(found.name.ifEmpty { name }, style = MaterialTheme.typography.headlineMedium)
                    Text(facts(found.department, born(found.born), found.place), style = MaterialTheme.typography.bodySmall,
                        color = Color.LightGray)
                    Text(found.biography, style = MaterialTheme.typography.bodySmall, maxLines = 7, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        titles(if (found.department == "Directing" && found.directing.isNotEmpty()) "Directed" else "Known For",
            if (found.department == "Directing" && found.directing.isNotEmpty()) found.directing else found.cast)
        if (found.department == "Directing" && found.directing.isNotEmpty()) titles("Acting", found.cast)
        else titles("Directed", found.directing)
    }
    }
}

private fun born(date: String): String =
    runCatching { "Born " + LocalDate.parse(date).format(DateTimeFormatter.ofPattern("MMMM d, yyyy", Locale.US)) }.getOrNull() ?: ""

/**
 * A top list, in its order, or Explore's most popular movies or shows by genre or streaming service, a page at a time
 * as the remote nears the end. Movies or shows are a choice at the top, where both can be listed.
 */
@Composable
fun ListPage(listing: Listing) {
    val both = listing.chart == null && (listing.service != null || (listing.genre?.movie != null && listing.genre.tv != null))
    var type by remember { mutableStateOf(if (listing.genre != null && listing.genre.movie == null) "tv" else "movie") }
    val titles = remember(type) { mutableStateListOf<Found>() }
    var pageCount by remember(type) { mutableIntStateOf(1) }
    var read by remember(type) { mutableIntStateOf(0) }
    var failure by remember(type) { mutableStateOf<String?>(null) }
    val grid = rememberLazyGridState()
    val nearEnd by remember { derivedStateOf { (grid.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= grid.layoutInfo.totalItemsCount - 12 } }

    suspend fun more() {
        if (read >= pageCount) return
        val page = read + 1
        try {
            val reply = (if (listing.chart != null) FrontDoor.call("chart", mapOf("list" to listing.chart), timeoutSeconds = 60)
            else FrontDoor.call("explore", mapOf("type" to type, "sort" to "popular", "page" to page,
                "genre" to (if (type == "movie") listing.genre?.movie else listing.genre?.tv), "decade" to null, "rating" to null,
                "service" to listing.service?.id, "language" to null), timeoutSeconds = 60)) as? JSONObject ?: return
            val seen = titles.map { it.key }.toSet()
            titles.addAll(Found.list(reply.optJSONArray("results")).filter { it.key !in seen }.distinctBy { it.key })
            pageCount = if (listing.chart != null) 1 else reply.optInt("pages", 1).coerceAtMost(20)
            read = page
            failure = null
        } catch (error: Failure) {
            failure = error.message
        }
    }
    LaunchedEffect(type, nearEnd, read) { if (read == 0 || (nearEnd && read < pageCount)) more() }

    Column(Modifier.fillMaxSize().padding(top = 40.dp)) {
        Row(Modifier.padding(horizontal = TvLook.margin), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(listing.name, style = MaterialTheme.typography.headlineSmall)
            if (both) {
                for ((value, words) in listOf("movie" to "Movies", "tv" to "Shows")) {
                    FilterChip(selected = type == value, onClick = { type = value }) { Text(words) }
                }
            }
        }
        when {
            titles.isEmpty() && failure != null -> Waiting(failure)
            titles.isEmpty() -> Waiting(if (read > 0) "Nothing here yet." else null)
            else -> LazyVerticalGrid(
                columns = GridCells.Adaptive(TvLook.poster), state = grid, modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = TvLook.margin, end = TvLook.margin, top = 20.dp, bottom = 24.dp),
                horizontalArrangement = Arrangement.spacedBy(TvLook.gap), verticalArrangement = Arrangement.spacedBy(24.dp),
            ) {
                items(titles, key = { it.key }) { title ->
                    FoundCard(title, title.rank?.let { rank -> facts("#$rank", title.year) })
                }
            }
        }
    }
}
