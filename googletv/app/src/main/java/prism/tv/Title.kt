@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Button
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.FilterChip
import androidx.tv.material3.Icon
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text

/** The top of a title's page: its backdrop, logo or name, facts, ratings, overview and buttons. */
@Composable
fun TitleTop(backdrop: String?, logo: String?, title: String, facts: String, overview: String, ratings: String = "",
             note: String? = null, buttons: @Composable () -> Unit) {
    // At least 400 dp, and taller when the words need it, so nothing runs under what follows.
    Box(Modifier.fillMaxWidth().heightIn(min = 400.dp)) {
        Backdrop(backdrop, Modifier.matchParentSize())
        // The words keep to 500 dp; the buttons may run wider, each on one line.
        Column(Modifier.padding(start = TvLook.margin, top = 110.dp, end = TvLook.margin, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.width(500.dp)) { TitleMark(logo, title) }
            Text(facts, style = MaterialTheme.typography.bodySmall, color = Color.LightGray, modifier = Modifier.width(500.dp))
            if (ratings.isNotEmpty()) {
                Text(ratings, style = MaterialTheme.typography.bodySmall, color = Color.LightGray, modifier = Modifier.width(500.dp))
            }
            Text(overview, style = MaterialTheme.typography.bodySmall, maxLines = if (ratings.isEmpty()) 4 else 3,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.width(500.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 4.dp)) { buttons() }
            // What became of a request, or why one can't be made, right under the buttons.
            note?.let {
                Text(it, color = Color.LightGray, style = MaterialTheme.typography.bodySmall, modifier = Modifier.width(560.dp))
            }
        }
    }
}

@Composable
fun MoviePage(movie: Movie) {
    val play = remember { FocusRequester() }
    // The library may have changed since the page opened (a Resume after watching), so read the movie again.
    val now = Store.library?.movies?.firstOrNull { it.tmdbId == movie.tmdbId } ?: movie
    val scope = rememberCoroutineScope()
    var failure by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(movie.tmdbId) {
        Store.loadLogo(movie.tmdbId)
        runCatching { play.requestFocus() }
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides ScrollWhenNeeded) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 40.dp)) {
        item {
            TitleTop(now.backdrop, Store.logos[now.tmdbId], now.title,
                facts(now.year.takeIf { it > 0 }?.toString() ?: "", now.certification, runtime(now.runtime), now.genres.take(3).joinToString(", ")),
                now.overview) {
                val resumeAt = now.viewing?.resumeAt
                if (!now.canPlay) {
                    Text("Not ready to play yet. It’s still being prepared on ${Connection.serverName}.", color = Color.Gray)
                } else {
                    Button(onClick = { Opener.last = play; Player.play("movie", now.tmdbId.toString()) }, modifier = Modifier.focusRequester(play)) {
                        Icon(Icons.Filled.PlayArrow, contentDescription = null)
                        Text(if (resumeAt != null) "Resume · ${timeLeft(now.runtime * 60.0 - resumeAt)}" else "Play",
                            softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                    if (resumeAt != null) {
                        val over = remember { FocusRequester() }
                        OutlinedButton(onClick = { Opener.last = over; Player.play("movie", now.tmdbId.toString(), fromStart = true) },
                            modifier = Modifier.focusRequester(over)) {
                            Icon(Icons.Filled.Refresh, contentDescription = null)
                            Text("Start Over", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                        }
                    }
                    val played = now.viewing?.played == true
                    OutlinedButton(onClick = { scope.launch { failure = Store.markWatched("movie", now.tmdbId.toString(), !played) } }) {
                        Icon(if (played) Icons.Filled.Close else Icons.Filled.Check, contentDescription = null)
                        Text(if (played) "Mark as Unwatched" else "Mark as Watched", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                    }
                }
            }
        }
        failure?.let { item { Text(it, color = Color(0xFFFFB340), modifier = Modifier.padding(horizontal = TvLook.margin)) } }
        item {
            Information(listOf(
                "Released" to (now.year.takeIf { it > 0 }?.toString() ?: ""),
                "Runtime" to (now.runtime.takeIf { it > 0 }?.let { runtime(it) } ?: ""),
                "Rated" to now.certification,
                "Genres" to now.genres.joinToString(", "),
                "Video" to now.video.joinToString(" · "),
                "Audio" to now.audio.joinToString(" · "),
                "Languages" to languageNames(now.audioLanguages),
                "Subtitles" to languageNames(now.subtitles),
                "File" to (now.size.takeIf { it > 0 }?.let { fileSize(it) } ?: ""),
            ))
        }
    }
    }
}

@Composable
fun ShowPage(show: Show) {
    val play = remember { FocusRequester() }
    val list = Store.episodes[show.tvdbId]
    val next = Store.nextEpisode(show)
    val seasons = list?.episodes?.map { it.season }?.distinct()?.sortedWith(compareBy { if (it == 0) Int.MAX_VALUE else it }) ?: emptyList()
    var season by remember(show.tvdbId) { mutableIntStateOf(-1) }
    val shown = if (season in seasons) season else next?.season ?: seasons.firstOrNull() ?: 1
    var choices by remember { mutableStateOf<Choices?>(null) }
    LaunchedEffect(show.tvdbId) { Store.loadEpisodes(show) }
    LaunchedEffect(list != null) { if (list != null) runCatching { play.requestFocus() } }

    CompositionLocalProvider(LocalBringIntoViewSpec provides ScrollWhenNeeded) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 40.dp)) {
        item {
            TitleTop(show.backdrop, show.logo, show.title,
                facts(show.year.takeIf { it > 0 }?.toString() ?: "", "${show.seasons} season" + if (show.seasons == 1) "" else "s",
                    show.status.replaceFirstChar { it.uppercase() }, show.genres.take(2).joinToString(", ")),
                show.overview) {
                when {
                    list == null -> Text("Loading episodes…", color = Color.Gray)
                    next == null -> Text("No episodes on ${Connection.serverName} yet.", color = Color.Gray)
                    else -> {
                        val started = next.position > 0 && !next.played
                        Button(onClick = { Opener.last = play; Player.play("episode", next.id) }, modifier = Modifier.focusRequester(play)) {
                            Icon(Icons.Filled.PlayArrow, contentDescription = null)
                            Text((if (started) "Resume" else "Play") + " S${next.season}, E${next.number}", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                        }
                    }
                }
            }
        }
        if (seasons.size > 1) {
            item {
                LazyRow(contentPadding = PaddingValues(horizontal = TvLook.margin, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    items(seasons) { number ->
                        FilterChip(selected = number == shown, onClick = { season = number }) {
                            Text(if (number == 0) "Specials" else "Season $number")
                        }
                    }
                }
            }
        }
        val episodes = list?.episodes?.filter { it.season == shown } ?: emptyList()
        if (episodes.isNotEmpty()) {
            shelf(if (shown == 0) "Specials" else "Season $shown") {
                items(episodes, key = { it.id }) { episode ->
                    val length = episode.runtime * 60.0
                    val started = episode.position > 0 && !episode.played
                    WideCard(episode.still ?: show.backdrop?.let { "wide:$it" }, "${episode.number}. ${episode.title}",
                        when {
                            episode.played -> "Watched"
                            started && length > 0 -> timeLeft(length - episode.position)
                            episode.runtime > 0 -> runtime(episode.runtime)
                            else -> ""
                        },
                        progress = if (started && length > 0) episode.position / length else null,
                        onClick = { Player.play("episode", episode.id) },
                        onLongClick = {
                            choices = Choices("${show.title} · S${episode.season}, E${episode.number}", listOf(
                                Choice(if (episode.played) "Mark as Unwatched" else "Mark as Watched") {
                                    Store.markWatched("episode", episode.id, !episode.played, show)
                                },
                            ))
                        })
                }
            }
        }
        item {
            Information(listOf(
                "First aired" to (show.year.takeIf { it > 0 }?.toString() ?: ""),
                "Status" to show.status.replaceFirstChar { it.uppercase() },
                "Genres" to show.genres.joinToString(", "),
                "Episodes" to if (show.total > 0) "${show.owned} of ${show.total} on ${Connection.serverName}" else "",
            ))
        }
    }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
}
