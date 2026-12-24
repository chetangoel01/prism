@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Text

/** Movies or TV Shows, every poster in the library, newest first. */
@Composable
fun LibraryGrid(shows: Boolean) {
    val library = Store.library ?: return Waiting(Store.failure)
    if (shows) TitleGrid(library.shows.sortedByDescending { it.added })
    else TitleGrid(library.movies.sortedByDescending { it.added })
}

@Composable
private fun TitleGrid(titles: List<Any>, modifier: Modifier = Modifier, top: Dp = TvLook.underTabs + 12.dp, tabs: Boolean = true) {
    val grid = rememberLazyGridState()
    if (tabs) FollowTabScroll(grid)
    LazyVerticalGrid(
        columns = GridCells.Adaptive(TvLook.poster),
        modifier = modifier.fillMaxSize(),
        state = grid,
        contentPadding = PaddingValues(start = TvLook.margin, end = TvLook.margin, top = top, bottom = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(TvLook.gap),
        verticalArrangement = Arrangement.spacedBy(24.dp),
    ) {
        items(titles, key = { if (it is Movie) "m${it.tmdbId}" else "s${(it as Show).tvdbId}" }) { item ->
            when (item) {
                is Movie -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfMovie(item)) })
                is Show -> PosterCard(item.picture, item.title, subtitle(item), onClick = { pages.add(Page.OfShow(item)) })
            }
        }
    }
}

private fun subtitle(movie: Movie) = when {
    !movie.canPlay -> "Not ready yet"
    movie.viewing?.played == true -> "Watched"
    else -> movie.year.takeIf { it > 0 }?.toString() ?: ""
}

private fun subtitle(show: Show) = when {
    show.owned == 0 -> "No episodes yet"
    else -> "${show.seasons} season" + if (show.seasons == 1) "" else "s"
}

/** Search the library by title, as you type with the TV's keyboard. */
@Composable
fun SearchScreen() {
    var text by rememberSaveable { mutableStateOf(Preview.word("search") ?: "") }
    val library = Store.library ?: return Waiting(Store.failure)
    val words = text.trim().lowercase()
    val found: List<Any> = if (words.isEmpty()) emptyList() else
        (library.movies.filter { it.title.lowercase().contains(words) } + library.shows.filter { it.title.lowercase().contains(words) })
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        BasicTextField(
            value = text, onValueChange = { text = it }, singleLine = true,
            textStyle = TextStyle(color = Color.White, fontSize = 20.sp),
            cursorBrush = SolidColor(Color.White),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            modifier = Modifier.padding(top = TvLook.underTabs + 8.dp).width(480.dp).clip(RoundedCornerShape(24.dp))
                .background(Color.White.copy(alpha = 0.1f)).border(1.dp, Color.White.copy(alpha = 0.25f), RoundedCornerShape(24.dp))
                .padding(horizontal = 20.dp, vertical = 12.dp),
            decorationBox = { field ->
                if (text.isEmpty()) Text("Movies and shows in ${Connection.serverName}", color = Color.Gray, fontSize = 20.sp)
                field()
            },
        )
        when {
            words.isEmpty() -> {}
            found.isEmpty() -> Text("Nothing called “${text.trim()}” in ${Connection.serverName}.", color = Color.Gray,
                modifier = Modifier.padding(top = 40.dp))
            else -> TitleGrid(found, top = 20.dp, tabs = false)     // The field stays at the top, under the tabs.
        }
    }
}
