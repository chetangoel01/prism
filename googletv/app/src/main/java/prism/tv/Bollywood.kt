@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Text
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Bollywood: Hindi films in a tab of their own. The most popular large at the top, then those the library has, then
 * rows of films to ask for (Popular, New Releases, Top Rated and the best of each decade back to the ’70s), each ending
 * in See All, which lists it with every filter, then genres to browse. A film the library has opens its own page, where
 * it plays; any other opens Discover's page for it, where it is asked for, and pressing and holding it asks from the row.
 */
@Composable
fun BollywoodScreen() {
    LaunchedEffect(Connection.pairing) { Bollywood.load() }
    LaunchedEffect(Connection.pairing) { Discover.loadGenres() }
    // The films the library has show at once, without waiting for (or on) Seerr's rows.
    val rows = Bollywood.rows
    val owned = Store.library?.let { Bollywood.owned(it) }.orEmpty()
    if (rows == null && owned.isEmpty()) {
        Waiting(Bollywood.failure)
        return
    }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var choices by remember { mutableStateOf<Choices?>(null) }
    FollowTabScroll(list)
    // Back up at the big pictures, the whole of them shows again, as on Discover.
    val atTop = Modifier.onFocusChanged {
        if (it.hasFocus) scope.launch {
            delay(60)
            list.animateScrollToItem(0)
        }
    }
    val featured = rows?.get(Bollywood.ROWS.first().name).orEmpty().filter { it.backdrop != null }.distinctBy { it.key }.take(6)
    val genres = Bollywood.GENRES.mapNotNull { name -> Discover.genres.firstOrNull { it.name == name && it.movie != null } }
    val nothing = rows != null && owned.isEmpty() && rows.values.all { it.isEmpty() }
    CompositionLocalProvider(LocalBringIntoViewSpec provides HomeScroll) {
        LazyColumn(Modifier.fillMaxSize(), state = list,
            contentPadding = PaddingValues(top = if (featured.isEmpty()) TvLook.underTabs else 0.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            // Always the first item, so the big pictures arriving after In Your Library show above it, not off the top.
            item(key = "featured") { if (featured.isNotEmpty()) Box(atTop) { Featured(featured, "Popular in Bollywood") } }
            if (nothing) {
                item(key = "nothing") {
                    Text("${Connection.serverName} found no Hindi films.", color = Color.Gray,
                        modifier = Modifier.padding(start = TvLook.margin, top = 24.dp))
                }
            }
            if (owned.isNotEmpty()) {
                shelf("In Your Library") {
                    items(owned, key = { "m${it.tmdbId}" }) { movie ->
                        PosterCard(movie.picture, movie.title, subtitle(movie), onClick = { pages.add(Page.OfMovie(movie)) })
                    }
                }
            }
            if (rows == null) {
                item(key = "waiting") {
                    Text(Bollywood.failure ?: "Loading…", color = Color.Gray,
                        modifier = Modifier.padding(start = TvLook.margin, top = 24.dp))
                }
            }
            for (row in Bollywood.ROWS) {
                val found = rows?.get(row.name).orEmpty().distinctBy { it.key }
                if (found.isEmpty()) continue
                shelf(row.name) {
                    items(found, key = { it.key }) { title -> FoundCard(title, choose = { choices = it }) }
                    item(key = "see-all") {
                        SeeAllCard { pages.add(Page.OfList(Listing("Bollywood", choice = row.choice, bollywood = true))) }
                    }
                }
            }
            if (genres.isNotEmpty()) {
                shelf("Genres") {
                    items(genres, key = { it.name }) { genre ->
                        GenreCard(genre.name) { pages.add(Page.OfList(Listing("Bollywood", genre = genre, bollywood = true))) }
                    }
                }
            }
        }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
}
