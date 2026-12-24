@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.content.pm.ApplicationInfo
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Surface
import androidx.tv.material3.SurfaceDefaults
import androidx.tv.material3.Tab
import androidx.tv.material3.TabRow
import androidx.tv.material3.Text
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The preview words (tests, the TV simulators) only in a build made for testing: in the real app another app
        // could otherwise start Prism with "connect:<its server> join:1".
        if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) Preview.read(intent.getStringExtra("state"))
        Player.start(this)
        setContent {
            PrismTheme {
                Surface(Modifier.fillMaxSize(), colors = SurfaceDefaults.colors(containerColor = MaterialTheme.colorScheme.background)) {
                    PrismScreens()
                }
            }
        }
    }

    /** While something plays, each key goes to the player first, as Media3 asks of a TV app: its controls come up for
     *  any key and take it, whatever Compose's focus is on once they hide. Back still closes it (PlayerScreen). */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean = PlayerKeys.dispatch(event) || super.dispatchKeyEvent(event)

    override fun onStop() {
        super.onStop()
        // Leaving the app ends what plays, as the TV's own apps do; the server hears where the person stopped.
        if (Player.isOpen) Player.close()
    }
}

/** Connect until the TV has a key, then the tabs; the player over everything while something plays. */
@Composable
fun PrismScreens() {
    val pairing = Connection.pairing
    Box(Modifier.fillMaxSize()) {
        if (pairing == null) ConnectFlow() else TvTabs()
        if (Player.isOpen) PlayerScreen()
        Player.failure?.let { failure ->
            if (!Player.isOpen) Notice(failure) { Player.failure = null }
        }
    }
}

/** A page pushed over the tabs: a movie's or a show's, a title's from Discover, a person's, a list's, or one of
 *  Settings' choices. */
sealed class Page {
    data class OfMovie(val movie: Movie) : Page()
    data class OfShow(val show: Show) : Page()
    /** A title from Discover; `askSeasons` opens its list of seasons to ask for at once. */
    data class OfTitle(val title: Found, val askSeasons: Boolean = false) : Page()
    data class OfPerson(val id: Int, val name: String) : Page()
    data class OfList(val listing: Listing) : Page()
    data object Quality : Page()
    data object Disconnect : Page()
}

/** Pages opened from any tab, newest last; Back closes the newest. */
val pages = mutableStateListOf<Page>()

/** How many of the newest pages stay as they were under a newer one; an older one starts again when Back reaches it. */
private const val KEPT_PAGES = 4

/** Whether a page is the newest, the one on screen; one under it shows nothing of its own, such as a dialog. */
val LocalOnTop = compositionLocalOf { true }

private val tabs = listOf("home" to "Home", "movies" to "Movies", "shows" to "TV Shows", "discover" to "Discover",
    "downloads" to "Downloads", "search" to "Search", "settings" to "Settings")

/**
 * Google TV's own way along the top: Home, Movies, TV Shows, Discover, Downloads, Search and Settings, as text tabs.
 * Each tab keeps its place
 * while another shows. A movie's or a show's page opens over the tabs, and Back closes it, putting focus back on what
 * opened it. Back from a tab's content goes up to the tabs, from another tab to Home, and from Home it leaves the app,
 * as Google asks.
 */
@Composable
fun TvTabs() {
    var selected by rememberSaveable { mutableIntStateOf(tabs.indexOfFirst { it.first == Preview.word("tab") }.coerceAtLeast(0)) }
    val scope = rememberCoroutineScope()
    val tabFocus = remember { List(tabs.size) { FocusRequester() } }
    val contentFocus = remember { FocusRequester() }
    val pageFocus = remember { FocusRequester() }
    // The page that holds focus, as itself: a page opened since, even one equal to it, isn't it.
    var focusedPage by remember { mutableStateOf<Page?>(null) }
    var tabsHaveFocus by remember { mutableStateOf(false) }
    val kept = rememberSaveableStateHolder()

    LaunchedEffect(Connection.pairing) {
        Store.refreshEverything()
        openPreview()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { Store.refreshEverything() } }
    LaunchedEffect(Unit) { runCatching { tabFocus[selected].requestFocus() } }

    val page = pages.lastOrNull()
    Box(Modifier.fillMaxSize()) {
        // Each tab's content fills the screen, starting under the tabs (TvLook.underTabs), so Home's picture runs to
        // the top as Google TV's own does; the tabs sit over a shade that keeps them readable.
        // Nothing under an open page takes focus: only the newest page has the remote. (A group of its own around the
        // content, as focusRestorer sets the content's own way in.)
        Box(Modifier.fillMaxSize().focusProperties { onEnter = { if (pages.isNotEmpty()) cancelFocusChange() } }.focusGroup()) {
        Box(Modifier.fillMaxSize().focusRequester(contentFocus).focusRestorer().focusGroup()) {
            kept.SaveableStateProvider(tabs[selected].first) {
                when (tabs[selected].first) {
                    "home" -> HomeScreen()
                    "movies" -> LibraryGrid(shows = false)
                    "shows" -> LibraryGrid(shows = true)
                    "discover" -> DiscoverScreen()
                    "downloads" -> DownloadsScreen()
                    "search" -> SearchScreen()
                    else -> SettingsScreen()
                }
            }
        }
        }
        // Scrolled down into a tab, its content takes the whole screen; the tabs come back with focus, as on Google TV.
        val shown by animateFloatAsState(if (tabsHaveFocus || !TabContent.scrolled) 1f else 0f, label = "tabs")
        val away = Modifier.graphicsLayer { alpha = shown; translationY = (shown - 1) * 40.dp.toPx() }
        Box(away.fillMaxWidth().height(TvLook.underTabs + 24.dp).background(Brush.verticalGradient(
            0f to MaterialTheme.colorScheme.background.copy(alpha = 0.92f), 0.6f to MaterialTheme.colorScheme.background.copy(alpha = 0.6f),
            1f to Color.Transparent)))
        Box(away.align(Alignment.TopCenter).padding(top = 24.dp).focusProperties { onEnter = { if (pages.isNotEmpty()) cancelFocusChange() } }
            .focusGroup()) {
        TabRow(
            selectedTabIndex = selected,
            modifier = Modifier.onFocusChanged { tabsHaveFocus = it.hasFocus }.focusRestorer(tabFocus[selected]),
        ) {
            tabs.forEachIndexed { index, (_, name) ->
                // Down goes into the tab's content by asking it, as its area starts under the tabs, at the top.
                Tab(selected = index == selected, onFocus = { selected = index },
                    modifier = Modifier.focusRequester(tabFocus[index]).focusProperties { down = contentFocus }) {
                    Text(name, style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                }
            }
        }
        }
        // Over the tabs, which stay as they were; the remote can't move out of the newest page to them. Each page is its
        // own and the last few stay as they were under a newer one, neither drawn nor reachable: a title opened from
        // another's More Like This starts at its top, and Back finds the first where it was left, with focus on the card
        // that opened the second.
        pages.forEachIndexed { index, each ->
            if (index < pages.size - KEPT_PAGES) return@forEachIndexed
            key(index, each) {
                val top = index == pages.lastIndex
                // The newest keeps the remote in; one under it lets nothing in. The page's own group, inside, puts focus
                // back where it was.
                val reach = if (top) {
                    Modifier.onFocusChanged { if (it.hasFocus) focusedPage = each else if (focusedPage === each) focusedPage = null }
                        .focusProperties { onExit = { cancelFocusChange() } }
                }
                    else Modifier.drawWithContent {}.focusProperties { onEnter = { cancelFocusChange() } }
                Box(Modifier.fillMaxSize().then(reach).background(MaterialTheme.colorScheme.background).focusGroup()) {
                    Box(Modifier.fillMaxSize().then(if (top) Modifier.focusRequester(pageFocus) else Modifier).focusRestorer().focusGroup()) {
                    CompositionLocalProvider(LocalOnTop provides top) {
                    when (each) {
                        is Page.OfMovie -> MoviePage(each.movie)
                        is Page.OfShow -> ShowPage(each.show)
                        is Page.OfTitle -> DiscoverPage(each.title, each.askSeasons)
                        is Page.OfPerson -> PersonPage(each.id, each.name)
                        is Page.OfList -> ListPage(each.listing)
                        Page.Quality -> QualityPage()
                        Page.Disconnect -> DisconnectPage()
                    }
                    }
                    }
                }
            }
        }
    }
    BackHandler(enabled = page != null) { pages.removeAt(pages.lastIndex) }
    BackHandler(enabled = page == null && !tabsHaveFocus) {
        runCatching { tabFocus[selected].requestFocus() }
        TabContent.toTop++
    }
    // From another tab's name, Back goes to Home first, the app's start, and from Home it leaves, as Google asks.
    BackHandler(enabled = page == null && tabsHaveFocus && selected != 0) {
        selected = 0
        runCatching { tabFocus[0].requestFocus() }
    }
    // A page closed: focus goes back to the card or button that opened it (else to where the page was opened from).
    val openers = remember { mutableMapOf<Page, FocusRequester?>() }
    var shownPage by remember { mutableStateOf<Page?>(null) }
    val focusManager = LocalFocusManager.current
    LaunchedEffect(page) {
        if (page != null && page !in openers) openers[page] = Opener.last
        val closed = shownPage
        shownPage = page
        val back = closed != null && closed !in pages
        if (back && focusedPage === closed) focusedPage = null
        if (back && Opener.focus(closed?.let { openers.remove(it) })) return@LaunchedEffect
        if (page == null) {
            if (back) runCatching { contentFocus.requestFocus() }
            return@LaunchedEffect
        }
        // A new page, or one Back found without the card that opened the closed one: focus goes into it as soon as it
        // has something to take it (its own first button, where it asks for one), however long it takes to load, and
        // meanwhile stays on nothing under it.
        fun into() = focusedPage === page || runCatching { pageFocus.requestFocus(FocusDirection.Enter) }.getOrDefault(false)
        if (!into()) {
            // First not forced, so what had focus underneath is remembered there (focusRestorer keeps it as focus
            // leaves); then forced, should something there have refused.
            focusManager.clearFocus()
            focusManager.clearFocus(force = true)
            while (!into()) delay(250)
        }
    }
    // The player closed: focus goes back to what played it.
    var playedFrom by remember { mutableStateOf<FocusRequester?>(null) }
    var hadPlayer by remember { mutableStateOf(false) }
    LaunchedEffect(Player.isOpen) {
        if (Player.isOpen) playedFrom = Opener.last
        else if (hadPlayer && !Opener.focus(playedFrom)) {
            runCatching { if (pages.isNotEmpty()) pageFocus.requestFocus() else contentFocus.requestFocus() }
        }
        hadPlayer = Player.isOpen
    }
}

/** A preview's "open:movie", "open:show", "open:discover-movie", "open:discover-show", "open:person", "open:list",
 *  "ask:seasons", "play:movie" and "play:episode", once the library is read. */
private suspend fun openPreview() {
    val library = Store.library ?: return
    Preview.word("at")?.toDoubleOrNull()?.let { Player.startPreviewAt(it) }
    when (Preview.word("open")) {
        "movie" -> library.movies.firstOrNull { it.backdrop != null }?.let { pages.add(Page.OfMovie(it)) }
        "show" -> library.shows.firstOrNull { it.owned > 0 }?.let { pages.add(Page.OfShow(it)) }
        "discover-movie", "discover-show" -> {
            if (Discover.rows == null) Discover.load()
            val movie = Preview.word("open") == "discover-movie"
            Discover.rows?.trending?.firstOrNull { it.isMovie == movie && it.status <= 1 }
                ?.let { pages.add(Page.OfTitle(it, askSeasons = Preview.word("ask") == "seasons")) }
        }
        "person" -> pages.add(Page.OfPerson(31, ""))
        "list" -> {
            if (Discover.rows == null) Discover.load()
            Discover.rows?.charts?.firstOrNull()?.let { pages.add(Page.OfList(Listing(it.name, chart = it.id))) }
        }
    }
    when (Preview.word("play")) {
        "movie" -> library.movies.firstOrNull { it.viewing?.resumeAt != null }?.let { Player.play("movie", it.tmdbId.toString()) }
        "episode" -> {
            delay(1500)
            (Store.watching.firstOrNull { it is Watching.InShow } as? Watching.InShow)?.let { Player.play("episode", it.episode.id) }
        }
    }
}

/** A message over everything, gone with OK or Back. */
@Composable
fun Notice(message: String, dismiss: () -> Unit) {
    val focus = remember { FocusRequester() }
    BackHandler { dismiss() }
    Box(Modifier.fillMaxSize().background(androidx.compose.ui.graphics.Color.Black.copy(alpha = 0.7f)), contentAlignment = Alignment.Center) {
        Surface(shape = androidx.compose.foundation.shape.RoundedCornerShape(16.dp)) {
            Column(Modifier.padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(message, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(bottom = 20.dp))
                androidx.tv.material3.Button(onClick = dismiss, modifier = Modifier.focusRequester(focus)) { Text("OK") }
            }
        }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
}
