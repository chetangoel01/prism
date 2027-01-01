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
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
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
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The preview words (tests, the TV simulators) only in a build made for testing: in the real app another app
        // could otherwise start Prism with "connect:<its server> join:1".
        if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) Preview.read(intent.getStringExtra("state"))
        Player.start(this)
        if (intent.getBooleanExtra(NOW_PLAYING, false)) Player.showNowPlaying()
        setContent {
            PrismTheme {
                Surface(Modifier.fillMaxSize(), colors = SurfaceDefaults.colors(containerColor = MaterialTheme.colorScheme.background)) {
                    PrismScreens()
                }
            }
        }
    }

    /** While a movie or an episode plays, each key goes to the player first (PlayerKeys): with its controls hidden, OK
     *  pauses and Left and Right move the place, whatever Compose's focus is on. Back still closes it (PlayerScreen).
     *  While a book plays, the remote's play, pause, rewind and fast-forward are the book's, wherever the person is. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        PlayerKeys.dispatch(event) || BookKeys.dispatch(event) || super.dispatchKeyEvent(event)

    /** Google TV's card for the book playing opens Now Playing. */
    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra(NOW_PLAYING, false)) Player.showNowPlaying()
    }

    override fun onStart() {
        super.onStart()
        Player.keepGoing()
    }

    override fun onStop() {
        super.onStop()
        // Leaving the app ends a movie or an episode, as the TV's own apps do, and a book that isn't playing; the server
        // hears where the person stopped. A book playing goes on (BookService).
        Player.leftApp()
    }

    companion object {
        const val NOW_PLAYING = "nowPlaying"
    }
}

/** Connect until the TV has a key, then the tabs; the player over everything while something plays. */
@Composable
fun PrismScreens() {
    val pairing = Connection.pairing
    Box(Modifier.fillMaxSize()) {
        if (pairing == null) ConnectFlow() else TvTabs()
        if (Player.onScreen) {
            if (Player.isBook) NowPlayingScreen() else PlayerScreen()
        }
        Player.failure?.let { failure ->
            if (!Player.isOpen) Notice(failure, Player.failureDetail) { Player.failure = null; Player.failureDetail = null }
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
    data class OfBook(val book: Book) : Page()
    data object Quality : Page()
    data object Disconnect : Page()
}

/** Pages opened from any tab, newest last; Back closes the newest. */
val pages = mutableStateListOf<Page>()

/** How many of the newest pages stay as they were under a newer one; an older one starts again when Back reaches it. */
private const val KEPT_PAGES = 4

/** Whether a page is the newest, the one on screen; one under it shows nothing of its own, such as a dialog. */
val LocalOnTop = compositionLocalOf { true }

private val allTabs = listOf("home" to "Home", "movies" to "Movies", "shows" to "TV Shows", "books" to "Audiobooks", "discover" to "Discover", "downloads" to "Downloads", "search" to "Search", "settings" to "Settings")

/**
 * Google TV's own way along the top: Home, Movies, TV Shows, Audiobooks (where the server has them),
 * Discover, Downloads, Search and Settings, as text tabs. Each tab keeps its place
 * while another shows. A movie's or a show's page opens over the tabs, and Back closes it, putting focus back on what
 * opened it. Back from a tab's content goes up to the tabs, from another tab to Home, and from Home it leaves the app,
 * as Google asks.
 */
@Composable
fun TvTabs() {
    // The tab by its name, so Audiobooks coming in once the server's books are read moves no other.
    val tabs = if (Books.has) allTabs else allTabs.filter { it.first != "books" }
    var chosen by rememberSaveable { mutableStateOf(Preview.word("tab")?.takeIf { word -> allTabs.any { it.first == word } } ?: "home") }
    val selected = tabs.indexOfFirst { it.first == chosen }.coerceAtLeast(0)
    // Audiobooks, asked for before the server's books are read: no other tab taking the focus meanwhile changes it.
    var waiting by remember { mutableStateOf(chosen == "books" && !Books.has) }
    val scope = rememberCoroutineScope()
    val tabFocus = remember { allTabs.associate { it.first to FocusRequester() } }
    val contentFocus = remember { FocusRequester() }
    val pageFocus = remember { FocusRequester() }
    // The page that holds focus, as itself: a page opened since, even one equal to it, isn't it.
    var focusedPage by remember { mutableStateOf<Page?>(null) }
    var tabsHaveFocus by remember { mutableStateOf(false) }
    var contentHasFocus by remember { mutableStateOf(false) }
    val kept = rememberSaveableStateHolder()

    // Focus on a tab's name, which shows that tab, as moving along the tabs does. Twice: coming into the tabs, focus
    // first lands on the name they last had (their focusRestorer), then moves.
    fun toTabName(name: String) = repeat(2) { runCatching { tabFocus.getValue(name).requestFocus() } }
    // Everything read again, `read` once the library is. NothingHere's button goes with the focus when what the tab says
    // changes, leaving focus where the tabs start, which shows Home: as soon as the library is read, before the screen
    // changes with it, the tab's name takes the focus instead. While the tab says the same (the library still not read,
    // the same service silent), the button stays and keeps it.
    suspend fun refresh(read: () -> Unit = {}) {
        val tab = chosen
        val said = nothingShown(tab)
        Store.refreshEverything {
            read()
            if (TabContent.onButton && chosen == tab && nothingShown(tab) != said) toTabName(tab)
        }
    }

    LaunchedEffect(Connection.pairing) {
        refresh()
        openPreview()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { refresh() } }
    // What a tab's content asks for with NothingHere's button: Go to Discover shows that tab, its name taking the focus
    // first; Try Again reads everything again, on its own, so another button isn't held up.
    LaunchedEffect(Unit) {
        snapshotFlow { TabContent.asked }.filterNotNull().collect { asked ->
            TabContent.asked = null
            if (asked != TabContent.AGAIN) {
                toTabName(asked)
                chosen = asked
                return@collect
            }
            scope.launch {
                TabContent.trying = true
                try {
                    refresh { TabContent.trying = false }
                } finally {
                    TabContent.trying = false
                }
            }
        }
    }
    LaunchedEffect(Unit) {
        // A preview's Audiobooks waits for the server's books, which come after the tabs show.
        if (waiting) withTimeoutOrNull(15_000) { snapshotFlow { Books.has }.first { it } }
        if (chosen == "books" && !Books.has) chosen = "home"
        waiting = false
        repeat(20) {
            if (runCatching { tabFocus.getValue(chosen).requestFocus(FocusDirection.Enter) }.getOrDefault(false)) return@LaunchedEffect
            delay(100)
        }
    }

    val page = pages.lastOrNull()
    Box(Modifier.fillMaxSize()) {
        // Each tab's content fills the screen, starting under the tabs (TvLook.underTabs), so Home's picture runs to
        // the top as Google TV's own does; the tabs sit over a shade that keeps them readable.
        // Nothing under an open page takes focus: only the newest page has the remote. (A group of its own around the
        // content, as focusRestorer sets the content's own way in.)
        Box(Modifier.fillMaxSize().focusProperties { onEnter = { if (pages.isNotEmpty()) cancelFocusChange() } }.focusGroup()) {
        Box(Modifier.fillMaxSize().onFocusChanged { contentHasFocus = it.hasFocus }.focusRequester(contentFocus).focusRestorer().focusGroup()) {
            kept.SaveableStateProvider(tabs[selected].first) {
                when (tabs[selected].first) {
                    "home" -> HomeScreen()
                    "movies" -> LibraryGrid(shows = false)
                    "shows" -> LibraryGrid(shows = true)
                    "books" -> BooksScreen()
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
            modifier = Modifier.onFocusChanged { tabsHaveFocus = it.hasFocus }.focusRestorer(tabFocus.getValue(tabs[selected].first)),
        ) {
            tabs.forEachIndexed { index, (name, words) ->
                // Each its own, so Audiobooks coming in leaves the focus on the tab that had it.
                key(name) {
                    // Down goes into the tab's content by asking it, as its area starts under the tabs, at the top.
                    Tab(selected = index == selected, onFocus = { if (!waiting) chosen = name },
                        modifier = Modifier.focusRequester(tabFocus.getValue(name)).focusProperties { down = contentFocus }) {
                        Text(words, style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                    }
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
                        is Page.OfBook -> BookPage(each.book)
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
        runCatching { tabFocus.getValue(tabs[selected].first).requestFocus() }
        TabContent.toTop++
    }
    // From another tab's name, Back goes to Home first, the app's start, and from Home it leaves, as Google asks.
    BackHandler(enabled = page == null && tabsHaveFocus && selected != 0) {
        chosen = "home"
        runCatching { tabFocus.getValue("home").requestFocus() }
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
    // The player or Now Playing closed: focus goes back to what played it.
    var playedFrom by remember { mutableStateOf<FocusRequester?>(null) }
    var hadPlayer by remember { mutableStateOf(false) }
    LaunchedEffect(Player.onScreen) {
        if (Player.onScreen) playedFrom = Opener.last
        else if (hadPlayer && !Opener.focus(playedFrom)) {
            runCatching { if (pages.isNotEmpty()) pageFocus.requestFocus() else contentFocus.requestFocus() }
        }
        hadPlayer = Player.onScreen
    }
}

/** A preview's "open:movie", "open:show", "open:discover-movie", "open:discover-show", "open:person", "open:list",
 *  "open:explore" (a service's titles), "open:bollywood" (Bollywood's titles), "open:book", "ask:seasons", "play:movie",
 *  "play:episode" and "play:book", and the library's filters, once the library is read. */
private suspend fun openPreview() {
    val library = Store.library ?: return
    Preview.word("at")?.toDoubleOrNull()?.let { Player.startPreviewAt(it) }
    // "genre:Comedy", "decade:1920" and "sort:title" set Movies' and TV Shows' filters.
    for (choice in listOf(LibraryChoice.movies, LibraryChoice.shows)) {
        Preview.word("genre")?.let { choice.genre = it }
        Preview.word("decade")?.toIntOrNull()?.let { choice.decade = it }
        Preview.word("sort")?.let { if (it in listOf("added", "title", "year")) choice.order = it }
    }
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
        "explore" -> {
            if (Discover.rows == null) Discover.load()
            Discover.rows?.services?.firstOrNull()?.let { pages.add(Page.OfList(Listing("On ${it.name}", service = it))) }
        }
        "bollywood" -> pages.add(Page.OfList(Listing("Bollywood", bollywood = true)))
    }
    if (Preview.word("open") == "book" || Preview.word("play") == "book") {
        if (Books.library == null) Books.load()
        val book = Books.listening.firstOrNull() ?: Books.library?.firstOrNull()
        if (book != null && Preview.word("open") == "book") pages.add(Page.OfBook(book))
        if (book != null && Preview.word("play") == "book") listen(book)
    }
    when (Preview.word("play")) {
        "movie" -> library.movies.firstOrNull { it.viewing?.resumeAt != null }?.let { Player.play("movie", it.tmdbId.toString()) }
        "episode" -> {
            delay(1500)
            (Store.watching.firstOrNull { it is Watching.InShow } as? Watching.InShow)?.let { Player.play("episode", it.episode.id) }
        }
    }
}

/** A message over everything, gone with OK or Back; `detail` under it, smaller. */
@Composable
fun Notice(message: String, detail: String? = null, dismiss: () -> Unit) {
    val focus = remember { FocusRequester() }
    BackHandler { dismiss() }
    Box(Modifier.fillMaxSize().background(androidx.compose.ui.graphics.Color.Black.copy(alpha = 0.7f)), contentAlignment = Alignment.Center) {
        Surface(shape = androidx.compose.foundation.shape.RoundedCornerShape(16.dp)) {
            Column(Modifier.padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(message, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(bottom = if (detail == null) 20.dp else 8.dp))
                detail?.let { Text(it, color = Color.Gray, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(bottom = 20.dp)) }
                androidx.tv.material3.Button(onClick = dismiss, modifier = Modifier.focusRequester(focus)) { Text("OK") }
            }
        }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
}
