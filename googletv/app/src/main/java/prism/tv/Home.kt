@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Button
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.focus.onFocusChanged

/** Home: what's newest at the top, with Play; then Continue Watching and Recently Added. */
@Composable
fun HomeScreen() {
    val library = Store.library
    if (library == null) {
        Waiting(Store.failure)
        return
    }
    var choices by remember { mutableStateOf<Choices?>(null) }
    // As the Apple TV: the newest title with a picture to show that can play now, a movie or a show.
    val hero = Store.added.firstOrNull { item ->
        when (item) {
            is Movie -> item.backdrop != null && item.canPlay
            is Show -> item.backdrop != null && item.owned > 0
            else -> false
        }
    }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    FollowTabScroll(list)
    // Back up at the picture, the whole of it shows again, from the top.
    // (After the scroll that brought the button into view, which this one then replaces.)
    val atHero = Modifier.onFocusChanged {
        if (it.hasFocus) scope.launch {
            delay(60)
            list.animateScrollToItem(0)
        }
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides HomeScroll) {
    LazyColumn(Modifier.fillMaxSize(), state = list,
        contentPadding = PaddingValues(top = if (hero == null) TvLook.underTabs else 0.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        when (hero) {
            is Movie -> item(key = "hero") { Box(atHero) { Hero(hero) } }
            is Show -> item(key = "hero") { Box(atHero) { Hero(hero) } }
        }
        if (Store.watching.isNotEmpty()) {
            shelf("Continue Watching") {
                items(Store.watching, key = { it.key }) { watching -> WatchingCard(watching) { choices = it } }
            }
        }
        val added = Store.added.take(20)
        if (added.isNotEmpty()) {
            shelf("Recently Added") {
                items(added, key = { if (it is Movie) "m${it.tmdbId}" else "s${(it as Show).tvdbId}" }) { item ->
                    when (item) {
                        is Movie -> PosterCard(item.picture, item.title, item.year.takeIf { it > 0 }?.toString() ?: "",
                            onClick = { pages.add(Page.OfMovie(item)) })
                        is Show -> PosterCard(item.picture, item.title, "${item.seasons} season" + if (item.seasons == 1) "" else "s",
                            onClick = { pages.add(Page.OfShow(item)) })
                    }
                }
            }
        }
        if (library.movies.isEmpty() && library.shows.isEmpty()) {
            item { Text("Nothing in ${Connection.serverName} yet. Request something from Prism on your Mac or iPhone.",
                color = Color.Gray, modifier = Modifier.padding(TvLook.margin)) }
        }
    }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
}

/** The newest title, large, from the top of the screen, under the tabs: Play and Details. */
@Composable
private fun HeroFrame(backdrop: String?, logo: String?, title: String, facts: String, overview: String,
                      play: FocusRequester, buttons: @Composable () -> Unit) {
    Box(Modifier.fillMaxWidth().height(380.dp)) {
        Backdrop(backdrop, Modifier.fillMaxSize())
        Column(Modifier.align(Alignment.BottomStart).padding(start = TvLook.margin, bottom = 12.dp).width(460.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("New in Your Library", style = MaterialTheme.typography.labelMedium, color = Color.LightGray)
            TitleMark(logo, title)
            Text(facts, style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
            Text(overview, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            // Down from the tabs lands on Play, wherever the tab above is.
            Row(Modifier.focusRestorer(play).focusGroup(), horizontalArrangement = Arrangement.spacedBy(12.dp)) { buttons() }
        }
    }
}

@Composable
private fun Hero(movie: Movie) {
    val play = remember { FocusRequester() }
    LaunchedEffect(movie.tmdbId) { Store.loadLogo(movie.tmdbId) }
    HeroFrame(movie.backdrop, Store.logos[movie.tmdbId], movie.title,
        facts(movie.year.takeIf { it > 0 }?.toString() ?: "", movie.certification, runtime(movie.runtime), movie.genres.take(2).joinToString(", ")),
        movie.overview, play) {
        Button(onClick = { Opener.last = play; Player.play("movie", movie.tmdbId.toString()) }, modifier = Modifier.focusRequester(play)) {
            Icon(Icons.Filled.PlayArrow, contentDescription = null)
            Text(if (movie.viewing?.resumeAt != null) "Resume" else "Play", modifier = Modifier.padding(start = 6.dp))
        }
        val details = remember { FocusRequester() }
        OutlinedButton(onClick = { Opener.last = details; pages.add(Page.OfMovie(movie)) }, modifier = Modifier.focusRequester(details)) {
            Text("Details")
        }
    }
}

@Composable
private fun Hero(show: Show) {
    val scope = rememberCoroutineScope()
    val play = remember { FocusRequester() }
    HeroFrame(show.backdrop, show.logo, show.title,
        facts(show.year.takeIf { it > 0 }?.toString() ?: "", show.genres.take(2).joinToString(", "),
            "${show.seasons} season" + if (show.seasons == 1) "" else "s"),
        show.overview, play) {
        Button(modifier = Modifier.focusRequester(play), onClick = {
            Opener.last = play
            scope.launch {
                if (Store.episodes[show.tvdbId] == null) Store.loadEpisodes(show)
                Store.nextEpisode(show)?.let { Player.play("episode", it.id) }
            }
        }) {
            Icon(Icons.Filled.PlayArrow, contentDescription = null)
            Text("Play", modifier = Modifier.padding(start = 6.dp))
        }
        val details = remember { FocusRequester() }
        OutlinedButton(onClick = { Opener.last = details; pages.add(Page.OfShow(show)) }, modifier = Modifier.focusRequester(details)) {
            Text("Details")
        }
    }
}

/** A movie or an episode part way through or up next. Press and hold for Mark as Watched or Remove. */
@Composable
private fun WatchingCard(watching: Watching, choose: (Choices) -> Unit) {
    when (watching) {
        is Watching.InMovie -> {
            val movie = watching.movie
            val position = movie.viewing?.position ?: 0.0
            val length = movie.runtime * 60.0
            WideCard(movie.backdrop?.let { "wide:$it" } ?: movie.picture, movie.title,
                if (length > 0) timeLeft(length - position) else "",
                progress = if (length > 0) position / length else null,
                onClick = { Player.play("movie", movie.tmdbId.toString()) },
                onLongClick = {
                    choose(Choices(movie.title, listOf(
                        Choice("Mark as Watched") { Store.markWatched("movie", movie.tmdbId.toString(), true) },
                        Choice("Remove from Continue Watching") { Store.leaveWatching("movie", movie.tmdbId) },
                    )))
                })
        }
        is Watching.InShow -> {
            val episode = watching.episode
            val length = episode.runtime * 60.0
            val started = episode.position > 0 && !episode.played
            WideCard(episode.still ?: watching.show.backdrop?.let { "wide:$it" }, watching.show.title,
                "S${episode.season}, E${episode.number} · " + if (started && length > 0) timeLeft(length - episode.position) else episode.title,
                progress = if (started && length > 0) episode.position / length else null,
                onClick = { Player.play("episode", episode.id) },
                onLongClick = {
                    choose(Choices("${watching.show.title} · S${episode.season}, E${episode.number}", listOf(
                        Choice("Mark S${episode.season}, E${episode.number} as Watched") { Store.markWatched("episode", episode.id, true, watching.show) },
                        Choice("Remove from Continue Watching") { Store.leaveWatching("show", watching.show.tvdbId) },
                    )))
                })
        }
    }
}

/** While the library loads, or why it didn't. */
@Composable
fun Waiting(failure: String?) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Text(failure ?: "Loading…", color = Color.Gray, style = MaterialTheme.typography.bodyLarge)
    }
}
