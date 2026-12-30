@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import kotlinx.coroutines.delay
import org.json.JSONObject
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Text

/**
 * Movies or TV Shows, every poster in the library, newest first, under filters: the order (Recently Added, Title, Release
 * Year), a genre, a decade, the language it was made in and, for movies, watched or not, from what the library has.
 */
@Composable
fun LibraryGrid(shows: Boolean) {
    val library = Store.library ?: return Waiting(Store.failure)
    val choice = if (shows) LibraryChoice.shows else LibraryChoice.movies
    val all: List<Any> = if (shows) library.shows else library.movies
    val titles = choice.apply(all)
    val kind = if (shows) "show" else "movie"
    val count = if (all.isEmpty()) null else if (choice.isNarrowed) "${titles.size} of ${all.size} ${kind}s"
        else "${all.size} $kind" + if (all.size == 1) "" else "s"
    val grid = rememberLazyGridState()
    FollowTabScroll(grid)
    LazyVerticalGrid(
        columns = GridCells.Adaptive(TvLook.poster),
        modifier = Modifier.fillMaxSize(),
        state = grid,
        contentPadding = PaddingValues(start = TvLook.margin, end = TvLook.margin, top = TvLook.underTabs + 4.dp, bottom = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(TvLook.gap),
        verticalArrangement = Arrangement.spacedBy(24.dp),
    ) {
        if (all.isNotEmpty()) {
            // Its chips lined up with the posters.
            item(key = "filters", span = { GridItemSpan(maxLineSpan) }) {
                FilterBar(choice.filters(all, movies = !shows), if (choice.isNarrowed) choice::clear else null, count, inset = 0.dp)
            }
        }
        if (titles.isEmpty() && all.isNotEmpty()) {
            item(key = "nothing", span = { GridItemSpan(maxLineSpan) }) {
                Text("Nothing in ${Connection.serverName} matches these filters.", color = Color.Gray,
                    modifier = Modifier.padding(top = 40.dp))
            }
        }
        items(titles, key = { if (it is Movie) "m${it.tmdbId}" else "s${(it as Show).tvdbId}" }) { item ->
            when (item) {
                is Movie -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfMovie(item)) })
                is Show -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfShow(item)) })
            }
        }
    }
}

/** Under a library movie's poster: whether it can play yet, Watched, or its year. */
fun subtitle(movie: Movie) = when {
    !movie.canPlay -> "Not ready yet"
    movie.viewing?.played == true -> "Watched"
    else -> movie.year.takeIf { it > 0 }?.toString() ?: ""
}

fun subtitle(show: Show) = when {
    show.owned == 0 -> "No episodes yet"
    else -> "${show.seasons} season" + if (show.seasons == 1) "" else "s"
}

/**
 * Search: the library by title as you type with the TV's keyboard, and its audiobooks by title or author, then, once
 * typing stops, what the server finds to ask for (its `search`, Discover's) and the people of the same name. Each is a row.
 */
@Composable
fun SearchScreen() {
    var text by rememberSaveable { mutableStateOf(Preview.word("search") ?: "") }
    val library = Store.library ?: return Waiting(Store.failure)
    val words = text.trim().lowercase()
    val found: List<Any> = if (words.isEmpty()) emptyList() else
        (library.movies.filter { it.title.lowercase().contains(words) } + library.shows.filter { it.title.lowercase().contains(words) })
    val books = if (words.isEmpty()) emptyList() else
        Books.library.orEmpty().filter { it.title.lowercase().contains(words) || it.author.lowercase().contains(words) }
    var results by remember { mutableStateOf<List<Found>>(emptyList()) }
    var people by remember { mutableStateOf<List<Triple<Int, String, Pair<String, String?>>>>(emptyList()) }
    var searched by remember { mutableStateOf("") }
    var failure by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(words) {
        if (words.length < 2) {
            results = emptyList()
            people = emptyList()
            searched = ""
            return@LaunchedEffect
        }
        delay(700)     // Once typing stops.
        try {
            val reply = FrontDoor.call("search", mapOf("query" to words), timeoutSeconds = 30) as? JSONObject ?: return@LaunchedEffect
            val owned = library.movies.map { "movie:${it.tmdbId}" }.toSet() + library.shows.mapNotNull { it.tmdbId?.let { id -> "tv:$id" } }
            results = Found.list(reply.optJSONArray("results")).filter { it.key !in owned }.distinctBy { it.key }
            people = reply.optJSONArray("people").each { Triple(it.optInt("id"), it.optString("name"), it.optString("knownFor") to it.text("picture")) }
                .filter { it.first > 0 }.distinctBy { it.first }
            failure = null
        } catch (error: Failure) {
            failure = error.message
        }
        searched = words
    }
    // The keyboard's Search (or Enter) key, or Enter from a keyboard plugged into the TV: put the keyboard away and go
    // to the first thing found, top left. With nothing found yet, the field keeps focus, keyboard down; OK brings the
    // keyboard back.
    val keyboard = LocalSoftwareKeyboardController.current
    val firstFound = remember { FocusRequester() }
    val done = {
        keyboard?.hide()
        runCatching { firstFound.requestFocus(FocusDirection.Enter) }
        Unit
    }
    // The field brings the keyboard up as it takes focus, to type straight away from the tabs. Reached Up from what's
    // found, it's put away again before it shows: the field stays lit with the keyboard down, so Up again reaches the
    // tabs, and OK brings it up.
    var cameUp by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.padding(top = TvLook.underTabs + 8.dp)
            .focusProperties { onEnter = { cameUp = requestedFocusDirection == FocusDirection.Up } }.focusGroup()) {
        BasicTextField(
            value = text, onValueChange = { text = it }, singleLine = true,
            textStyle = TextStyle(color = Color.White, fontSize = 20.sp),
            cursorBrush = SolidColor(Color.White),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onAny = { done() }),
            modifier = Modifier.width(480.dp)
                .onFocusChanged { state ->
                    if (state.isFocused == editing) return@onFocusChanged
                    editing = state.isFocused
                    if (editing && cameUp) keyboard?.hide()     // Now, with the field's own start, so it never shows.
                }
                .onPreviewKeyEvent { event ->
                    (event.key == Key.Enter || event.key == Key.NumPadEnter).also { enter ->
                        if (enter && event.type == KeyEventType.KeyUp) done()
                    }
                }
                .clip(RoundedCornerShape(24.dp))
                .background(Color.White.copy(alpha = if (editing) 0.18f else 0.1f))
                .border(if (editing) 2.dp else 1.dp, Color.White.copy(alpha = if (editing) 0.9f else 0.25f), RoundedCornerShape(24.dp))
                .padding(horizontal = 20.dp, vertical = 12.dp),
            decorationBox = { field ->
                if (text.isEmpty()) Text(if (Books.has) "Movies, shows, people and audiobooks" else "Movies, shows and people",
                    color = Color.Gray, fontSize = 20.sp)
                field()
            },
        )
        }
        val nothing = found.isEmpty() && books.isEmpty() && results.isEmpty() && people.isEmpty()
        when {
            words.isEmpty() -> {}
            nothing && searched == words -> Text(failure ?: "Nothing found for “${text.trim()}”.", color = Color.Gray,
                modifier = Modifier.padding(top = 40.dp))
            else -> LazyColumn(Modifier.fillMaxSize().focusRequester(firstFound).focusGroup(), contentPadding = PaddingValues(top = 12.dp, bottom = 24.dp)) {
                if (found.isNotEmpty()) {
                    shelf("In ${Connection.serverName}") {
                        items(found, key = { if (it is Movie) "m${it.tmdbId}" else "s${(it as Show).tvdbId}" }) { item ->
                            when (item) {
                                is Movie -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfMovie(item)) })
                                is Show -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfShow(item)) })
                            }
                        }
                    }
                }
                if (books.isNotEmpty()) {
                    shelf("Audiobooks") {
                        items(books, key = { "b-${it.id}" }) { book -> BookCard(book, book.author, onClick = { pages.add(Page.OfBook(book)) }) }
                    }
                }
                titles("To Request", results)
                if (people.isNotEmpty()) {
                    shelf("People") {
                        items(people, key = { it.first }) { (id, name, about) ->
                            PersonCard(about.second, name, about.first) { pages.add(Page.OfPerson(id, name)) }
                        }
                    }
                }
            }
        }
    }
}
