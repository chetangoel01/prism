@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Button
import androidx.tv.material3.Card
import androidx.tv.material3.CardDefaults
import androidx.tv.material3.Carousel
import androidx.tv.material3.CarouselDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.FilterChip
import androidx.tv.material3.Icon
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import androidx.tv.material3.rememberCarouselState
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Discover, as the iPhone's: what's trending in big pictures at the top, then a switch between everything and only
 * Bollywood's titles, then Your Requests, Trending, Because You Watched, Coming Soon, Popular Movies and Popular Shows,
 * then the top lists, streaming services and genres to browse. A title opens its page, where it is asked for; pressing
 * and holding a movie asks for it from the row.
 */
@Composable
fun DiscoverScreen() {
    LaunchedEffect(Connection.pairing) { if (Discover.rows == null) Discover.load() else Discover.loadRequests() }
    LaunchedEffect(Connection.pairing, Bollywood.on) {
        if (Bollywood.on) {
            Discover.loadGenres()
            Bollywood.load()
        }
    }
    // The switch is there before Discover's own rows, and while Bollywood's are read: Bollywood doesn't wait on them,
    // and the library's Hindi titles show even where Seerr doesn't answer.
    val rows = Discover.rows
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var choices by remember { mutableStateOf<Choices?>(null) }
    FollowTabScroll(list)
    // Back up at the big pictures or the switch under them, the whole of the pictures shows again, as on Home.
    val atTop = Modifier.onFocusChanged {
        if (it.hasFocus) scope.launch {
            delay(60)
            list.animateScrollToItem(0)
        }
    }
    val featured = if (Bollywood.on) Bollywood.featured() else rows?.featured.orEmpty().distinctBy { it.key }
    val choose: (Choices) -> Unit = { choices = it }
    CompositionLocalProvider(LocalBringIntoViewSpec provides HomeScroll) {
        LazyColumn(Modifier.fillMaxSize(), state = list,
            contentPadding = PaddingValues(top = if (featured.isEmpty()) TvLook.underTabs else 0.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            // Always the first item and the switch the second, so the big pictures coming or going keep the switch,
            // and focus on it, in its place.
            item(key = "featured") {
                if (featured.isNotEmpty()) Box(atTop) {
                    key(Bollywood.on) { Featured(featured, if (Bollywood.on) "Popular in Bollywood" else "Trending") }
                }
            }
            item(key = "switch") { BollywoodSwitch(atTop) }
            if (Bollywood.on) bollywood(rows?.services.orEmpty(), Store.library?.let { Bollywood.owned(it) }.orEmpty(), choose)
            else if (rows != null) everything(rows, choose)
            else item(key = "waiting") {
                Text(Discover.failure ?: "Loading…", color = Color.Gray, modifier = Modifier.padding(start = TvLook.margin, top = 24.dp))
            }
        }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
}

/** Under the big pictures: everything, or only Bollywood's titles (made in Hindi), movies and shows alike, the one
 *  chosen ticked, as a chip's own fill hardly shows without focus. Focus stays on it while the screen under it changes. */
@Composable
private fun BollywoodSwitch(modifier: Modifier) {
    Row(modifier.fillMaxWidth().padding(horizontal = TvLook.margin, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        for ((words, on) in listOf("Everything" to false, "Bollywood" to true)) {
            FilterChip(selected = Bollywood.on == on, onClick = { Bollywood.on = on },
                leadingIcon = if (Bollywood.on != on) null else {
                    { Icon(Icons.Filled.Check, contentDescription = null, modifier = Modifier.size(18.dp)) }
                }) {
                Text(words, maxLines = 1)
            }
        }
    }
}

/** Discover's own rows, for everything. */
private fun LazyListScope.everything(rows: Discovery, choose: (Choices) -> Unit) {
    val asked = Discover.asked.filter { it.found != null }.distinctBy { it.found?.key }
    if (asked.isNotEmpty()) {
        shelf("Your Requests") {
            items(asked, key = { it.found?.key ?: it.title }) { item ->
                PosterCard(item.picture, item.title, item.note, onClick = { item.found?.let { pages.add(Page.OfTitle(it)) } })
            }
        }
    }
    titles("Trending", rows.trending, choose)
    for ((name, found) in rows.because) titles("Because You Watched $name", found, choose)
    val coming = rows.coming.distinctBy { it.key }
    if (coming.isNotEmpty()) {
        shelf("Coming Soon") {
            items(coming, key = { it.key }) { title ->
                WideCard(title.backdrop?.let { "wide:$it" } ?: title.picture, title.title, title.coming.ifEmpty { title.year },
                    progress = null, onClick = { pages.add(Page.OfTitle(title)) },
                    onLongClick = quickRequest(title, choose))
            }
        }
    }
    titles("Popular Movies", rows.movies, choose)
    titles("Popular Shows", rows.shows, choose)
    if (rows.charts.isNotEmpty()) {
        shelf("Top Lists") {
            items(rows.charts, key = { it.id }) { chart ->
                ListCard(chart.pictures, chart.name, "${chart.count} movies") { pages.add(Page.OfList(Listing(chart.name, chart = chart.id))) }
            }
        }
    }
    if (rows.services.isNotEmpty()) {
        shelf("Streaming Services") {
            items(rows.services, key = { it.id }) { service ->
                ServiceCard(service) { pages.add(Page.OfList(Listing("On ${service.name}", service = service))) }
            }
        }
    }
    // Every movie or show, to narrow with the list's filters, then each genre's.
    shelf("Browse") {
        item(key = "all-movies") { GenreCard("All Movies") { pages.add(Page.OfList(Listing("Movies"))) } }
        item(key = "all-shows") { GenreCard("All Shows") { pages.add(Page.OfList(Listing("Shows", choice = ExploreChoice(type = "tv")))) } }
        items(Discover.genres, key = { it.name }) { genre ->
            GenreCard(genre.name) { pages.add(Page.OfList(Listing(genre.name, genre = genre))) }
        }
    }
}

/**
 * Discover under its Bollywood switch: the movies and shows the library has that were made in Hindi, at once, without
 * waiting for (or on) Seerr; then rows of Hindi movies and shows to ask for (popular, new, top rated and the best of
 * each decade back to the ’70s), each ending in See All, which lists it with every filter; the streaming services' and
 * the genres' Hindi titles. The top lists and Your Requests aren't narrowed by language, so they stay under Everything.
 */
private fun LazyListScope.bollywood(services: List<Service>, owned: List<Any>, choose: (Choices) -> Unit) {
    val rows = Bollywood.rows
    if (owned.isNotEmpty()) {
        shelf("In Your Library") {
            items(owned, key = { if (it is Movie) "m${it.tmdbId}" else "s${(it as Show).tvdbId}" }) { item ->
                when (item) {
                    is Movie -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfMovie(item)) })
                    is Show -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfShow(item)) })
                }
            }
        }
    }
    if (rows == null) {
        item(key = "waiting") {
            Text(Bollywood.failure ?: "Loading…", color = Color.Gray, modifier = Modifier.padding(start = TvLook.margin, top = 24.dp))
        }
        return
    }
    if (owned.isEmpty() && rows.values.all { it.isEmpty() }) {
        item(key = "nothing") {
            Text("${Connection.serverName} found no Hindi movies or shows.", color = Color.Gray,
                modifier = Modifier.padding(start = TvLook.margin, top = 24.dp))
        }
        return
    }
    for (row in Bollywood.ROWS) {
        val found = rows[row.name].orEmpty().distinctBy { it.key }
        if (found.isEmpty()) continue
        shelf(row.name) {
            items(found, key = { it.key }) { title -> FoundCard(title, choose = choose) }
            item(key = "see-all") {
                SeeAllCard { pages.add(Page.OfList(Listing("Bollywood", choice = row.choice, bollywood = true))) }
            }
        }
    }
    if (services.isNotEmpty()) {
        shelf("Streaming Services") {
            items(services, key = { it.id }) { service ->
                ServiceCard(service) { pages.add(Page.OfList(Listing("Bollywood on ${service.name}", service = service, bollywood = true))) }
            }
        }
    }
    val genres = Bollywood.GENRES.mapNotNull { name -> Discover.genres.firstOrNull { it.name == name } }
    shelf("Browse") {
        item(key = "all-movies") { GenreCard("All Movies") { pages.add(Page.OfList(Listing("Bollywood", bollywood = true))) } }
        item(key = "all-shows") {
            GenreCard("All Shows") {
                pages.add(Page.OfList(Listing("Bollywood", choice = ExploreChoice(type = "tv", language = BOLLYWOOD), bollywood = true)))
            }
        }
        items(genres, key = { it.name }) { genre ->
            GenreCard(genre.name) { pages.add(Page.OfList(Listing("Bollywood", genre = genre, bollywood = true))) }
        }
    }
}

/** A row of titles, each opening its page; a movie not yet asked for can be asked for by pressing and holding it. */
fun LazyListScope.titles(name: String, found: List<Found>, choose: ((Choices) -> Unit)? = null) {
    val distinct = found.distinctBy { it.key }
    if (distinct.isEmpty()) return
    shelf(name) {
        items(distinct, key = { it.key }) { title -> FoundCard(title, choose = choose) }
    }
}

/** A title's poster with its year, or what Seerr says of it: "Requested", "In your library". */
@Composable
fun FoundCard(title: Found, subtitle: String? = null, choose: ((Choices) -> Unit)? = null) {
    PosterCard(title.picture, title.title, subtitle ?: Found.noteOf(Discover.status(title)).ifEmpty { title.coming.ifEmpty { title.year } },
        onClick = { pages.add(Page.OfTitle(title)) }, onLongClick = choose?.let { quickRequest(title, it) })
}

/** Press and hold: Request, for a movie nobody asked for; a show's seasons are chosen on its page. */
fun quickRequest(title: Found, choose: (Choices) -> Unit): (() -> Unit)? {
    if (Discover.status(title) !in 0..1) return null
    return {
        choose(Choices(title.title, listOf(
            if (title.isMovie) Choice("Request") {
                val (took, words) = Discover.request(title, null)
                if (took) null else words.ifEmpty { "${Connection.serverName} couldn’t ask for it." }
            } else Choice("Choose Seasons…") {
                pages.add(Page.OfTitle(title, askSeasons = true))
                null
            },
            Choice("Details") {
                pages.add(Page.OfTitle(title))
                null
            },
        )))
    }
}

/** What's trending (or what's most popular in Bollywood), large, one after another: its picture, name, ratings and a Details
 *  button, under `label`. Left and right move between them while Details has focus; they move on by themselves while
 *  the remote is elsewhere. */
@Composable
fun Featured(featured: List<Found>, label: String = "Trending") {
    val state = rememberCarouselState()
    Carousel(
        itemCount = featured.size,
        modifier = Modifier.fillMaxWidth().height(380.dp),
        carouselState = state,
        autoScrollDurationMillis = 8000,
        carouselIndicator = {
            CarouselDefaults.IndicatorRow(itemCount = featured.size, activeItemIndex = state.activeItemIndex,
                modifier = Modifier.align(Alignment.BottomEnd).padding(end = TvLook.margin, bottom = 20.dp))
        },
    ) { index ->
        val title = featured[index]
        val about = Discover.abouts[title.key]
        LaunchedEffect(title.key) { Discover.loadAbout(title) }
        // Left and right change the slide, as the carousel means them to, rather than leaving it for the tabs above,
        // which its own guard lets happen.
        Box(Modifier.fillMaxSize().focusProperties {
            onExit = { if (requestedFocusDirection == FocusDirection.Left || requestedFocusDirection == FocusDirection.Right) cancelFocusChange() }
        }.focusGroup()) {
            Backdrop(title.backdrop ?: about?.backdrop, Modifier.fillMaxSize())
            Column(Modifier.align(Alignment.BottomStart).padding(start = TvLook.margin, bottom = 12.dp).width(480.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(label, style = MaterialTheme.typography.labelMedium, color = Color.LightGray)
                TitleMark(null, title.title)
                Text(facts(title.year, if (title.isMovie) "Movie" else "Show", about?.genres?.take(2)?.joinToString(", ") ?: "",
                    Found.noteOf(Discover.status(title))), style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
                about?.ratings?.takeIf { it.isNotEmpty() }?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
                }
                Text(title.summary, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val me = remember { FocusRequester() }
                Button(onClick = { Opener.last = me; pages.add(Page.OfTitle(title)) }, modifier = Modifier.focusRequester(me)) {
                    Text("Details")
                }
            }
        }
    }
}

/** A top list: its first posters side by side, its name and how many it has. */
@Composable
fun ListCard(pictures: List<String>, name: String, subtitle: String, onClick: () -> Unit) {
    Column(Modifier.width(TvLook.wide)) {
        val me = remember { FocusRequester() }
        Card(onClick = { Opener.last = me; onClick() }, modifier = Modifier.focusRequester(me).fillMaxWidth().aspectRatio(16f / 9f),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)), scale = CardDefaults.scale(focusedScale = 1.06f)) {
            Row(Modifier.fillMaxSize().background(Color(0xFF26262C)).padding(10.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                for (picture in pictures.take(3)) {
                    AsyncImage(model = pictureUrl(picture), contentDescription = null, contentScale = ContentScale.Crop,
                        modifier = Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(6.dp)))
                }
            }
        }
        Text(name, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 8.dp))
        Text(subtitle, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 1)
    }
}

/** A streaming service's own mark, with its name. */
@Composable
private fun ServiceCard(service: Service, onClick: () -> Unit) {
    Column(Modifier.width(96.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        val me = remember { FocusRequester() }
        Card(onClick = { Opener.last = me; onClick() }, modifier = Modifier.focusRequester(me).size(96.dp),
            shape = CardDefaults.shape(RoundedCornerShape(18.dp)), scale = CardDefaults.scale(focusedScale = 1.08f)) {
            Box(Modifier.fillMaxSize().background(Color(0xFF26262C)), contentAlignment = Alignment.Center) {
                Text(service.name, style = MaterialTheme.typography.labelSmall, color = Color.Gray, textAlign = TextAlign.Center,
                    modifier = Modifier.padding(6.dp))
                AsyncImage(model = pictureUrl(service.picture), contentDescription = service.name, contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize())
            }
        }
        Text(service.name, style = MaterialTheme.typography.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 8.dp))
    }
}

private val genreColors = listOf(Color(0xFF3D2A5C), Color(0xFF1F4A4F), Color(0xFF5A3324), Color(0xFF2A3D66), Color(0xFF4F4420),
    Color(0xFF283F2E))

/** A genre's name on a tile of its own colour. */
@Composable
fun GenreCard(name: String, onClick: () -> Unit) {
    val me = remember { FocusRequester() }
    Card(onClick = { Opener.last = me; onClick() }, modifier = Modifier.focusRequester(me).width(168.dp).height(72.dp),
        shape = CardDefaults.shape(RoundedCornerShape(12.dp)), scale = CardDefaults.scale(focusedScale = 1.08f)) {
        Box(Modifier.fillMaxSize().background(genreColors[Math.floorMod(name.hashCode(), genreColors.size)]),
            contentAlignment = Alignment.Center) {
            Text(name, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White, textAlign = TextAlign.Center,
                maxLines = 2, modifier = Modifier.padding(horizontal = 10.dp))
        }
    }
}
