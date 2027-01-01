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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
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
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import androidx.tv.material3.rememberCarouselState
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Discover, as the iPhone's: what's trending in big pictures at the top, then Your Requests, Trending, Because You
 * Watched, Coming Soon, Popular Movies and Popular Shows, then the top lists, streaming services and genres to browse,
 * Bollywood (titles made in Hindi) among them.
 * A title opens its page, where it is asked for; pressing and holding a movie asks for it from the row.
 */
@Composable
fun DiscoverScreen() {
    LaunchedEffect(Connection.pairing) { if (Discover.rows == null) Discover.load() else Discover.loadRequests() }
    val rows = Discover.rows ?: return Waiting(Discover.failure)
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var choices by remember { mutableStateOf<Choices?>(null) }
    FollowTabScroll(list)
    // Back up at the big pictures, the whole of them shows again, as on Home.
    val atTop = Modifier.onFocusChanged {
        if (it.hasFocus) scope.launch {
            delay(60)
            list.animateScrollToItem(0)
        }
    }
    val featured = rows.featured.distinctBy { it.key }
    CompositionLocalProvider(LocalBringIntoViewSpec provides HomeScroll) {
        LazyColumn(Modifier.fillMaxSize(), state = list,
            contentPadding = PaddingValues(top = if (featured.isEmpty()) TvLook.underTabs else 0.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (featured.isNotEmpty()) item(key = "featured") { Box(atTop) { Featured(featured) } }
            val asked = Discover.asked.filter { it.found != null }.distinctBy { it.found?.key }
            if (asked.isNotEmpty()) {
                shelf("Your Requests") {
                    items(asked, key = { it.found?.key ?: it.title }) { item ->
                        PosterCard(item.picture, item.title, item.note, onClick = { item.found?.let { pages.add(Page.OfTitle(it)) } })
                    }
                }
            }
            titles("Trending", rows.trending) { choices = it }
            for ((name, found) in rows.because) titles("Because You Watched $name", found) { choices = it }
            val coming = rows.coming.distinctBy { it.key }
            if (coming.isNotEmpty()) {
                shelf("Coming Soon") {
                    items(coming, key = { it.key }) { title ->
                        WideCard(title.backdrop?.let { "wide:$it" } ?: title.picture, title.title, title.coming.ifEmpty { title.year },
                            progress = null, onClick = { pages.add(Page.OfTitle(title)) },
                            onLongClick = quickRequest(title) { choices = it })
                    }
                }
            }
            titles("Popular Movies", rows.movies) { choices = it }
            titles("Popular Shows", rows.shows) { choices = it }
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
            // Every movie or show, to narrow with the list's filters, then Bollywood's (made in Hindi) and each genre's.
            shelf("Browse") {
                item(key = "all-movies") { GenreCard("All Movies") { pages.add(Page.OfList(Listing("Movies"))) } }
                item(key = "all-shows") { GenreCard("All Shows") { pages.add(Page.OfList(Listing("Shows", choice = ExploreChoice(type = "tv")))) } }
                item(key = "bollywood") { GenreCard("Bollywood") { pages.add(Page.OfList(Listing("Bollywood", bollywood = true))) } }
                items(Discover.genres, key = { it.name }) { genre ->
                    GenreCard(genre.name) { pages.add(Page.OfList(Listing(genre.name, genre = genre))) }
                }
            }
        }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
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

/** What's trending, large, one after another: its picture, name, ratings and a Details button, under `label`. Left
 *  and right move between them while Details has focus; they move on by themselves while the remote is elsewhere. */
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
