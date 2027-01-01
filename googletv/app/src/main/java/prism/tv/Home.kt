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
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material.icons.filled.Warning
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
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
    val library = Store.library ?: return LibraryWaiting()
    if (library.movies.isEmpty() && library.shows.isEmpty()) return NoTitles(library)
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

/** While the library loads; once it couldn't be read, why, with Try Again. */
@Composable
fun LibraryWaiting() {
    val failure = Store.failure ?: return Waiting(null)
    NothingHere(Icons.Filled.Warning, "Couldn’t Load Your Library", failure, tryAgain())
}

/**
 * Home with no movie and no show, said rather than a screen that looks as if it broke, as the other apps do: that
 * Radarr or Sonarr didn't answer, with Try Again, or that nothing has come yet, with the way to Discover.
 */
@Composable
private fun NoTitles(library: Library) {
    val silent = listOf("radarr" to "Radarr", "sonarr" to "Sonarr").filter { it.first in library.errors }.map { it.second }
    if (silent.isNotEmpty()) {
        NothingHere(Icons.Filled.Warning, "Couldn’t Read Your Library",
            if (silent.size == 1) "${silent[0]} isn’t answering." else "Radarr and Sonarr aren’t answering.", tryAgain())
    } else {
        NothingHere(TvIcons.movie, "No Movies or Shows Yet", "Find something to watch in Discover. It shows here once it has downloaded.",
            goToDiscover())
    }
}

/**
 * Movies or TV Shows with none to show: that Radarr or Sonarr didn't answer, with Try Again, or that none has come yet,
 * with the way to Discover.
 */
@Composable
fun NoLibraryTitles(shows: Boolean, library: Library) {
    val service = if (shows) "Sonarr" else "Radarr"
    if (service.lowercase() in library.errors) {
        NothingHere(Icons.Filled.Warning, "$service Isn’t Answering",
            "Your ${if (shows) "TV shows" else "movies"} appear here once it answers again.", tryAgain())
    } else {
        NothingHere(if (shows) TvIcons.tv else TvIcons.movie, if (shows) "No TV Shows Yet" else "No Movies Yet",
            "Request one in Discover, and it shows here once it has downloaded.", goToDiscover())
    }
}

/** Try Again: the library read from the server again, which its words say while it is. */
private fun tryAgain(): Pair<String, () -> Unit> {
    val act: () -> Unit = { if (!TabContent.trying) TabContent.asked = TabContent.AGAIN }
    return (if (TabContent.trying) "Trying Again…" else "Try Again") to act
}

private fun goToDiscover(): Pair<String, () -> Unit> {
    val act: () -> Unit = { TabContent.asked = "discover" }
    return "Go to Discover" to act
}

/**
 * What a tab with nothing to show says, as the Apple TV's and the iPhone's do: a picture, why, and the way on, in the
 * middle of the screen under the tabs. Down from the tabs lands on its button.
 */
@Composable
fun NothingHere(icon: ImageVector, title: String, message: String, action: Pair<String, () -> Unit>? = null) {
    Column(Modifier.fillMaxSize().padding(start = TvLook.margin, end = TvLook.margin, top = TvLook.underTabs, bottom = 40.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(icon, contentDescription = null, tint = Color.Gray, modifier = Modifier.size(56.dp))
        Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 16.dp))
        Text(message, style = MaterialTheme.typography.bodyMedium, color = Color.Gray, textAlign = TextAlign.Center,
            modifier = Modifier.widthIn(max = 600.dp).padding(top = 8.dp))
        if (action != null) {
            Button(onClick = action.second, modifier = Modifier.padding(top = 24.dp).onFocusChanged { TabContent.onButton = it.isFocused }) {
                Text(action.first)
            }
            DisposableEffect(Unit) { onDispose { TabContent.onButton = false } }
        }
    }
}

/**
 * Which NothingHere a tab shows with the library as it is, or null for none: while it stays the same, so does its
 * button, and the focus on it.
 */
fun nothingShown(tab: String): String? {
    val library = Store.library ?: return "unloaded"
    fun said(empty: Boolean, vararg services: String) =
        if (!empty) null else if (services.any { it in library.errors }) "$tab:silent" else "$tab:none"
    return when (tab) {
        "home" -> said(library.movies.isEmpty() && library.shows.isEmpty(), "radarr", "sonarr")
        "movies" -> said(library.movies.isEmpty(), "radarr")
        "shows" -> said(library.shows.isEmpty(), "sonarr")
        else -> null
    }
}

/** Shapes material-icons-core leaves out, for NothingHere (Material icons, Apache 2.0). */
object TvIcons {
    private fun icon(name: String, path: String) = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
        .addPath(addPathNodes(path), fill = SolidColor(Color.White)).build()

    val movie = icon("Movie", "M18,4l2,4h-3l-2,-4h-2l2,4h-3l-2,-4H8l2,4H7L5,4H4c-1.1,0 -1.99,0.9 -1.99,2L2,18c0,1.1 0.9,2 2,2h16c1.1,0 2,-0.9 2,-2V4h-4z")
    val tv = icon("Tv", "M21,3H3c-1.1,0 -2,0.9 -2,2v12c0,1.1 0.9,2 2,2h5v2h8v-2h5c1.1,0 1.99,-0.9 1.99,-2L23,5c0,-1.1 -0.9,-2 -2,-2zM21,17H3V5h18v12z")
}
