@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.FilterChip
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import kotlinx.coroutines.delay

// The filters over a list: Movies and TV Shows (the library), Explore's titles by genre or streaming service, the top
// lists and Bollywood's. Each is a chip that says what it is set to; OK on it opens its choices at the side of the
// screen, as Google TV's own filters do, and the list changes under it, with focus staying on the chip.

/** One filter: what its chip says, whether it narrows the list (its chip filled in), and its choices, by value; "" is
 *  its "Any". A toggle has no choices: OK turns it on or off. */
class Filter(
    val name: String,
    val shown: String,
    val isSet: Boolean,
    val chosen: String = "",
    val options: List<Pair<String, String>> = emptyList(),
    val choose: (String) -> Unit,
)

/**
 * A list's filters in a row that scrolls sideways when they don't fit, then Clear while any narrows it, then how many
 * there are ("24 movies"). The row is the first thing Down reaches from the tabs.
 */
@Composable
fun FilterBar(filters: List<Filter>, clear: (() -> Unit)?, count: String?, modifier: Modifier = Modifier, inset: Dp = TvLook.margin) {
    var open by remember { mutableStateOf<Filter?>(null) }
    val first = remember { FocusRequester() }
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = inset, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        filters.forEachIndexed { index, filter ->
            FilterChip(selected = filter.isSet, onClick = { if (filter.options.isEmpty()) filter.choose("") else open = filter },
                modifier = if (index == 0) Modifier.focusRequester(first) else Modifier,
                trailingIcon = if (filter.options.isEmpty()) null else {
                    { Icon(Icons.Filled.ArrowDropDown, contentDescription = null, modifier = Modifier.size(18.dp)) }
                }) {
                Text(filter.shown, maxLines = 1)
            }
        }
        if (clear != null) {
            // Clear goes with what it cleared: focus stays on the row, on its first chip, not up on the tabs.
            FilterChip(selected = false, onClick = { runCatching { first.requestFocus() }; clear() }) { Text("Clear") }
        }
        if (count != null) {
            Text(count, style = MaterialTheme.typography.labelMedium, color = Color.Gray, maxLines = 1,
                modifier = Modifier.padding(start = 6.dp))
        }
    }
    open?.let { filter -> FilterPicker(filter) { open = null } }
}

/** A filter's choices at the right of the screen, the one chosen ticked and focused first; OK picks one, Back closes it.
 *  A window of its own, so the chip under it keeps its focus. */
@Composable
private fun FilterPicker(filter: Filter, dismiss: () -> Unit) {
    val chosen = remember { FocusRequester() }
    val list = rememberLazyListState(initialFirstVisibleItemIndex = filter.options.indexOfFirst { it.first == filter.chosen }.coerceAtLeast(0))
    Dialog(onDismissRequest = dismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.CenterEnd) {
            Column(Modifier.fillMaxHeight().width(340.dp).background(Color(0xFF1C1C22)).padding(vertical = 28.dp)) {
                Text(filter.name, style = MaterialTheme.typography.titleLarge, color = Color.White,
                    modifier = Modifier.padding(start = 28.dp, bottom = 12.dp))
                LazyColumn(state = list, contentPadding = PaddingValues(horizontal = 16.dp, vertical = 4.dp)) {
                    itemsIndexed(filter.options, key = { _, option -> option.first }) { _, (value, words) ->
                        val isChosen = value == filter.chosen
                        ListItem(selected = isChosen, onClick = { filter.choose(value); dismiss() },
                            modifier = if (isChosen) Modifier.focusRequester(chosen) else Modifier,
                            headlineContent = { Text(words, maxLines = 1) },
                            trailingContent = { if (isChosen) Icon(Icons.Filled.Check, contentDescription = "Chosen") })
                    }
                }
            }
        }
        // Once the list has laid out the one chosen.
        LaunchedEffect(Unit) {
            repeat(20) {
                if (runCatching { chosen.requestFocus() }.isSuccess) return@LaunchedEffect
                delay(50)
            }
        }
    }
}

/** The decades to narrow by, newest first, as the phone's Explore has them. */
val DECADES = (2020 downTo 1930 step 10).toList()

/** "1990s", or "Any Decade". */
fun decadeName(decade: Int?): String = decade?.let { "${it}s" } ?: "Any Decade"

/** The original languages Explore narrows by, as the helper allows them (its LANGUAGES), by TMDB's code. */
val EXPLORE_LANGUAGES = listOf("en", "hi", "ko", "ja", "fr", "es", "it", "de", "zh", "ta", "te", "ml", "pt", "sv", "da", "tr")

/** "hi" as Hindi. */
fun exploreLanguageName(code: String): String =
    if (code == "zh") "Chinese" else java.util.Locale.forLanguageTag(code).getDisplayLanguage(java.util.Locale.US).ifEmpty { code.uppercase() }

/** Explore's orders, as the helper takes them, with their names. */
val ORDERS = listOf("popular" to "Popular", "top" to "Top Rated", "new" to "Newest")

/** How Movies or TV Shows is ordered and narrowed: kept while the app runs, one for each, and forgotten with the server. */
class LibraryChoice {
    /** "added" (newest first), "title" or "year" (newest first). */
    var order by mutableStateOf("added")
    var genre by mutableStateOf<String?>(null)
    var decade by mutableStateOf<Int?>(null)
    /** The language it was made in, as the library names it ("Hindi"). */
    var language by mutableStateOf<String?>(null)
    /** Movies only: true for those watched, false for the rest, null for all. */
    var watched by mutableStateOf<Boolean?>(null)

    val isNarrowed: Boolean get() = genre != null || decade != null || language != null || watched != null

    fun clear() {
        genre = null
        decade = null
        language = null
        watched = null
    }

    fun reset() {
        clear()
        order = "added"
    }

    companion object {
        val movies = LibraryChoice()
        val shows = LibraryChoice()
    }
}

/** A library title's facts the filters read. */
private fun traits(item: Any): Triple<List<String>, Int, String> = when (item) {
    is Movie -> Triple(item.genres, item.year, item.language)
    is Show -> Triple(item.genres, item.year, item.language)
    else -> Triple(emptyList(), 0, "")
}

/** The titles as `choice` has them: narrowed, then in its order. */
fun LibraryChoice.apply(titles: List<Any>): List<Any> {
    val genre = genre
    val decade = decade
    val language = language
    val watched = watched
    val kept = titles.filter { item ->
        val (genres, year, made) = traits(item)
        (genre == null || genre in genres) && (decade == null || year in decade..decade + 9) &&
            (language == null || made == language) &&
            (watched == null || (item is Movie && (item.viewing?.played == true) == watched))
    }
    return when (order) {
        "title" -> kept.sortedBy { titleKey(if (it is Movie) it.title else (it as Show).title) }
        "year" -> kept.sortedWith(compareByDescending<Any> { traits(it).second }.thenByDescending { added(it) })
        else -> kept.sortedByDescending { added(it) }
    }
}

private fun added(item: Any): Double = if (item is Movie) item.added else (item as Show).added

/** A title as it sorts: without a leading "The", "A" or "An", as a library lists them. */
fun titleKey(title: String): String = title.lowercase().replace(Regex("^(the|a|an) "), "")

/** The chips for Movies (`movies`) or TV Shows: their choices come from what the library has. */
fun LibraryChoice.filters(titles: List<Any>, movies: Boolean): List<Filter> {
    val all = titles.map { traits(it) }
    val genres = all.flatMap { it.first }.distinct().sorted()
    val decades = all.map { it.second }.filter { it > 0 }.map { it / 10 * 10 }.distinct().sortedDescending()
    val languages = all.map { it.third }.filter { it.isNotEmpty() }.groupingBy { it }.eachCount().entries
        .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).map { it.key }
    val choice = this
    return listOfNotNull(
        Filter("Sort By", listOf("added" to "Recently Added", "title" to "Title", "year" to "Release Year").first { it.first == order }.second,
            isSet = false, chosen = order, options = listOf("added" to "Recently Added", "title" to "Title", "year" to "Release Year")) {
            choice.order = it
        },
        Filter("Genre", genre ?: "Any Genre", genre != null, genre.orEmpty(), listOf("" to "Any Genre") + genres.map { it to it }) {
            choice.genre = it.ifEmpty { null }
        },
        Filter("Decade", decadeName(decade), decade != null, decade?.toString().orEmpty(),
            listOf("" to "Any Decade") + decades.map { it.toString() to decadeName(it) }) { choice.decade = it.toIntOrNull() },
        // Only where the server says which language each was made in (an older one doesn't), and they differ.
        if (languages.size < 2 && language == null) null else
            Filter("Language", language ?: "Any Language", language != null, language.orEmpty(),
                listOf("" to "Any Language") + languages.map { it to it }) { choice.language = it.ifEmpty { null } },
        if (!movies) null else
            Filter("Watched", when (watched) { true -> "Watched"; false -> "Unwatched"; null -> "Watched or Not" }, watched != null,
                watched?.toString().orEmpty(), listOf("" to "Watched or Not", "false" to "Unwatched", "true" to "Watched")) {
                choice.watched = it.toBooleanStrictOrNull()
            },
    )
}
