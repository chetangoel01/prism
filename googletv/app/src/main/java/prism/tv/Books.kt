@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Button
import androidx.tv.material3.Card
import androidx.tv.material3.CardDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

// Audiobooks from Audiobookshelf, as the iPhone's Books has them: what the person is listening to, what came last, and
// every audiobook, each with its page. A TV plays audiobooks; ebooks stay on the person's other devices.

/** An audiobook: Audiobookshelf's item it plays, how long it is, who reads it, and where the person is in it. */
data class Audiobook(val item: String, val duration: Double, val narrators: List<String>, val place: Double,
                     val finished: Boolean, val heard: Double) {
    /** Where Listen picks up: nowhere for one not started or finished. */
    val resumeAt: Double? get() = if (place > 0 && !finished) place else null
    val left: String get() = timeLeft(duration - (resumeAt ?: 0.0))

    companion object {
        fun from(o: JSONObject?) = o?.text("item")?.let { item ->
            Audiobook(item, o.optDouble("duration", 0.0), o.texts("narrators"), o.optDouble("place", 0.0),
                o.optBoolean("finished"), o.optDouble("heard", 0.0))
        }
    }
}

/** A book in the library, as the helper's `bookLibrary` lists it. */
data class Book(val id: String, val title: String, val subtitle: String, val authors: List<String>, val year: String,
                val series: String, val volume: String, val audiobook: Audiobook?, val added: Double, val picture: String?) {
    val author: String get() = authors.joinToString(", ")
    val listening: Boolean get() = audiobook?.resumeAt != null

    companion object {
        fun from(o: JSONObject) = Book(o.optString("id"), o.optString("title"), o.optString("subtitle"), o.texts("authors"),
            o.optString("year"), o.optString("series"), o.optString("volume"), Audiobook.from(o.optJSONObject("audiobook")),
            o.optDouble("added", 0.0), o.text("picture"))
    }
}

/** A book's description and the rest, from the helper's `bookAbout`. */
data class BookAbout(val description: String, val genres: List<String>, val publisher: String, val published: String,
                     val chapters: List<Playback.Chapter>) {
    companion object {
        fun from(o: JSONObject) = BookAbout(o.optString("description"), o.texts("genres"), o.optString("publisher"),
            o.optString("published"), o.optJSONArray("chapters").each { Playback.Chapter(it.optString("title"), it.optDouble("start", 0.0)) })
    }
}

/** The audiobooks on the server, each one's description as its page reads it, and the covers the server keeps. */
object Books {
    var library by mutableStateOf<List<Book>?>(null)
        private set
    val about = mutableStateMapOf<String, BookAbout>()
    /** Audiobookshelf's own covers ("library:<id>"), by item, once read; none where it has no cover. */
    val covers = mutableStateMapOf<String, ImageBitmap?>()
    private val coverBytes = mutableMapOf<String, ByteArray>()
    private val reading = mutableSetOf<String>()

    private lateinit var kept: android.content.SharedPreferences
    /** What the server had last time, so the tab shows from the start. */
    private var had by mutableStateOf(false)

    /** Whether the server has audiobooks, for the Audiobooks tab: none where it has no Audiobookshelf. */
    val has: Boolean get() = library?.isNotEmpty() ?: had

    fun start(context: android.content.Context) {
        kept = context.getSharedPreferences("books", android.content.Context.MODE_PRIVATE)
        had = kept.getBoolean("has", false)
    }

    fun clear() {
        library = null
        had = false
        if (::kept.isInitialized) kept.edit().remove("has").apply()
        about.clear()
        covers.clear()
        coverBytes.clear()
        reading.clear()
    }

    /** The audiobooks. A server that refuses, as one without Audiobookshelf does, has none until it answers; one not
     *  answering keeps what was read. */
    suspend fun load() {
        val reply = try {
            FrontDoor.call("bookLibrary", timeoutSeconds = 40) as? JSONObject
        } catch (refused: Failure.Refused) {
            if (library == null) {
                library = emptyList()
                if (::kept.isInitialized) kept.edit().putBoolean("has", false).apply()
            }
            null
        } catch (error: Failure) {
            null
        } ?: return
        library = reply.optJSONArray("books").each(Book::from).filter { it.audiobook != null }
        if (::kept.isInitialized) kept.edit().putBoolean("has", has).apply()
    }

    suspend fun loadAbout(id: String) {
        val reply = runCatching { FrontDoor.call("bookAbout", mapOf("id" to id), timeoutSeconds = 60) as? JSONObject }.getOrNull()
        if (reply != null) about[id] = BookAbout.from(reply)
    }

    /** One of Audiobookshelf's covers, read once. */
    suspend fun loadCover(id: String) {
        if (id in covers || !reading.add(id)) return
        try {
            val reply = runCatching { FrontDoor.call("bookLibraryCover", mapOf("id" to id), timeoutSeconds = 30) as? JSONObject }.getOrNull() ?: return
            val bytes = reply.text("image")?.let { runCatching { Base64.decode(it, Base64.DEFAULT) }.getOrNull() }
            val image = bytes?.let { withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() } }
            if (image != null) coverBytes[id] = bytes
            covers[id] = image
        } finally {
            reading.remove(id)
        }
    }

    /** A cover's bytes, for what Google TV shows of the book playing. */
    fun coverData(picture: String?): ByteArray? = picture?.takeIf { it.startsWith("library:") }?.let { coverBytes[it.removePrefix("library:")] }

    fun withItem(item: String): Book? = library?.firstOrNull { it.audiobook?.item == item }

    /** Started and not finished, the last listened to first. */
    val listening: List<Book> get() = library.orEmpty().filter { it.listening }.sortedByDescending { it.audiobook?.heard ?: 0.0 }
    val added: List<Book> get() = library.orEmpty().sortedByDescending { it.added }
    val byTitle: List<Book> get() = library.orEmpty().sortedBy { it.title.lowercase().removePrefix("the ").removePrefix("a ") }

    /** "42%", or "Finished"; nothing for one not started. */
    fun progress(audio: Audiobook): String = when {
        audio.finished -> "Finished"
        audio.resumeAt != null && audio.duration > 0 -> "${(minOf(audio.place / audio.duration, 0.99) * 100).toInt()}%"
        else -> ""
    }
}

/** A book's cover: Open Library's or Hardcover's from their sites, Audiobookshelf's from the server, its title until then. */
@Composable
fun BookCover(picture: String?, title: String, modifier: Modifier = Modifier, contentScale: ContentScale = ContentScale.Crop,
              words: Boolean = true) {
    Box(modifier, contentAlignment = Alignment.Center) {
        if (words) {
            Text(title, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 3, modifier = Modifier.padding(8.dp))
        }
        val kept = picture?.takeIf { it.startsWith("library:") }?.removePrefix("library:")
        if (kept != null) {
            LaunchedEffect(kept) { Books.loadCover(kept) }
            Books.covers[kept]?.let { Image(it, contentDescription = title, contentScale = contentScale, modifier = Modifier.fillMaxSize()) }
        } else {
            AsyncImage(model = pictureUrl(picture), contentDescription = title, contentScale = contentScale, modifier = Modifier.fillMaxSize())
        }
    }
}

/** A book's cover that grows when focused, with its title and a line under it; a bar for how far the person is. */
@Composable
fun BookCard(book: Book, subtitle: String, onClick: () -> Unit, modifier: Modifier = Modifier, width: Dp = TvLook.poster,
             square: Boolean = false, progress: Double? = null, onLongClick: (() -> Unit)? = null) {
    Column(modifier.width(width)) {
        val me = remember { FocusRequester() }
        Card(
            onClick = { Opener.last = me; onClick() },
            onLongClick = onLongClick?.let { hold -> { Opener.last = me; hold() } },
            modifier = Modifier.focusRequester(me).fillMaxWidth().aspectRatio(if (square) 1f else 2f / 3f),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)),
            scale = CardDefaults.scale(focusedScale = 1.08f),
        ) {
            Box(Modifier.fillMaxSize().background(Color(0xFF26262C))) {
                BookCover(book.picture, book.title, Modifier.fillMaxSize())
                if (progress != null) {
                    Box(Modifier.align(Alignment.BottomStart).padding(10.dp).fillMaxWidth().height(4.dp)
                        .clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.35f))) {
                        Box(Modifier.fillMaxWidth(progress.toFloat().coerceIn(0.02f, 1f)).height(4.dp).background(Color.White))
                    }
                }
            }
        }
        Text(book.title, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 8.dp))
        if (subtitle.isNotEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** Plays a book where the person left it, or from `at`, or from its start; Now Playing shows it. */
fun listen(book: Book, fromStart: Boolean = false, at: Double? = null) {
    val audio = book.audiobook ?: return
    val loaded = Player.isBook && Player.playing == audio.item && Player.playback != null
    when {
        loaded && !fromStart -> {
            // The book playing: a chapter of it plays from there, in the same listening session.
            if (at != null) {
                Player.seekTo(at)
                Player.resume()
            }
            Player.showNowPlaying()
        }
        else -> Player.play("book", audio.item, fromStart = fromStart, at = at, picture = book.picture)
    }
}

/**
 * Audiobooks: the one playing and those part way through (Continue Listening), the newest (Recently Added), then every
 * audiobook by title. A card plays its book, or opens its page; pressing and holding a book being listened to offers
 * its page and Start Over.
 */
@Composable
fun BooksScreen() {
    val library = Books.library ?: return Waiting(null)
    var choices by remember { mutableStateOf<Choices?>(null) }
    val list = rememberLazyListState()
    FollowTabScroll(list)
    val playing = Player.playing.takeIf { Player.isBook }
    // The book playing first, then the rest being listened to.
    val listening = (listOfNotNull(playing?.let { Books.withItem(it) }) + Books.listening).distinctBy { it.id }
    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(top = TvLook.underTabs, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (listening.isNotEmpty()) {
            shelf("Continue Listening") {
                items(listening, key = { "l-${it.id}" }) { book ->
                    val audio = book.audiobook!!
                    val now = audio.item == playing
                    BookCard(book, if (now) (if (Player.isPlaying) "Now Playing" else "Paused") else audio.left,
                        width = 150.dp, square = true,
                        progress = if (now) Player.time / maxOf(Player.length, 1.0) else audio.resumeAt?.let { it / maxOf(audio.duration, 1.0) },
                        onClick = { listen(book) },
                        onLongClick = {
                            choices = Choices(book.title, listOf(
                                Choice("Go to Book") { pages.add(Page.OfBook(book)); null },
                                Choice("Start Over") { listen(book, fromStart = true); null },
                            ))
                        })
                }
            }
        }
        val added = Books.added.take(20)
        shelf("Recently Added") {
            items(added, key = { "a-${it.id}" }) { book ->
                BookCard(book, book.author, onClick = { pages.add(Page.OfBook(book)) })
            }
        }
        item(key = "all-title") {
            Text("All Audiobooks", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = TvLook.margin, top = 8.dp))
        }
        // Six to a row: 6 posters and their gaps fit the 864 dp between the margins.
        items(Books.byTitle.chunked(6), key = { "all-${it.first().id}" }) { row ->
            Row(Modifier.padding(horizontal = TvLook.margin, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(TvLook.gap)) {
                row.forEach { book ->
                    val audio = book.audiobook!!
                    BookCard(book, Books.progress(audio).ifEmpty { book.author }, onClick = { pages.add(Page.OfBook(book)) })
                }
            }
        }
        if (library.isEmpty()) {
            item { Text("No audiobooks on ${Connection.serverName} yet.", color = Color.Gray, modifier = Modifier.padding(TvLook.margin)) }
        }
    }
    choices?.let { ChoicesDialog(it) { choices = null } }
}

/**
 * A book's page: its cover, who wrote and reads it, Listen or Resume and Start Over, its description, its chapters (each
 * plays the book from there) and the rest of what the library knows.
 */
@Composable
fun BookPage(book: Book) {
    val listen = remember { FocusRequester() }
    // The library is read again once a book stops, so the page shows where the person got to.
    val now = Books.library?.firstOrNull { it.id == book.id } ?: book
    val audio = now.audiobook ?: return
    val about = Books.about[book.id]
    val playing = Player.isBook && Player.playing == audio.item
    LaunchedEffect(book.id) {
        runCatching { listen.requestFocus() }
        Books.loadAbout(book.id)
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides ScrollWhenNeeded) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 40.dp)) {
        item(key = "top") {
            Box(Modifier.fillMaxWidth()) {
                // The cover's colors behind the page's top, faded into the page.
                BookCover(now.picture, now.title, Modifier.fillMaxWidth().height(420.dp).blur(48.dp), words = false)
                Box(Modifier.fillMaxWidth().height(420.dp).background(androidx.compose.ui.graphics.Brush.verticalGradient(
                    0f to Color.Black.copy(alpha = 0.82f), 1f to MaterialTheme.colorScheme.background)))
                Row(Modifier.padding(start = TvLook.margin, top = 56.dp, end = TvLook.margin, bottom = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(40.dp)) {
                    BookCover(now.picture, now.title, Modifier.width(220.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(12.dp))
                        .background(Color(0xFF26262C)))
                    Column(Modifier.width(560.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (now.series.isNotEmpty()) {
                            Text(now.series + if (now.volume.isNotEmpty()) " · Book ${now.volume}" else "",
                                style = MaterialTheme.typography.labelMedium, color = Color.LightGray)
                        }
                        Text(now.title, fontSize = 34.sp, lineHeight = 38.sp, fontWeight = FontWeight.Bold, maxLines = 2,
                            overflow = TextOverflow.Ellipsis)
                        if (now.subtitle.isNotEmpty()) Text(now.subtitle, style = MaterialTheme.typography.bodyMedium, color = Color.LightGray)
                        Text(facts(now.author.takeIf { it.isNotEmpty() }?.let { "By $it" } ?: "",
                            audio.narrators.joinToString(", ").takeIf { it.isNotEmpty() }?.let { "Read by $it" } ?: ""),
                            style = MaterialTheme.typography.bodyMedium, color = Color.LightGray)
                        Text(facts(now.year, runtime((audio.duration / 60).toInt()), Books.progress(audio)),
                            style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
                        about?.description?.takeIf { it.isNotEmpty() }?.let {
                            Text(it, style = MaterialTheme.typography.bodySmall, maxLines = 4, overflow = TextOverflow.Ellipsis)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 6.dp)) {
                            Button(onClick = { Opener.last = listen; listen(now) }, modifier = Modifier.focusRequester(listen)) {
                                Icon(Icons.Filled.PlayArrow, contentDescription = null)
                                Text(when {
                                    playing -> "Now Playing"
                                    audio.resumeAt != null -> "Resume · ${audio.left}"
                                    else -> "Listen"
                                }, softWrap = false, modifier = Modifier.padding(start = 6.dp))
                            }
                            if (audio.resumeAt != null || audio.finished || playing) {
                                val over = remember { FocusRequester() }
                                OutlinedButton(onClick = { Opener.last = over; listen(now, fromStart = true) }, modifier = Modifier.focusRequester(over)) {
                                    Icon(Icons.Filled.Refresh, contentDescription = null)
                                    Text("Start Over", softWrap = false, modifier = Modifier.padding(start = 6.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
        val chapters = about?.chapters.orEmpty()
        if (chapters.size > 1) {
            item(key = "chapters-title") {
                Text("Chapters", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = TvLook.margin, top = 8.dp, bottom = 8.dp))
            }
            val at = if (playing) Player.time else audio.resumeAt ?: -1.0
            val current = if (at >= 0) chapters.indexOfLast { it.start <= at + 0.5 } else -1
            items(chapters.size, key = { "chapter-$it" }) { index ->
                val chapter = chapters[index]
                val end = chapters.getOrNull(index + 1)?.start ?: audio.duration
                val me = remember { FocusRequester() }
                ListItem(selected = index == current, onClick = { Opener.last = me; listen(now, at = chapter.start) },
                    modifier = Modifier.focusRequester(me).padding(horizontal = TvLook.margin - 12.dp).width(720.dp),
                    leadingContent = { Text("${index + 1}", color = Color.Gray, modifier = Modifier.width(28.dp)) },
                    headlineContent = { Text(chapter.title.ifEmpty { "Chapter ${index + 1}" }, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    trailingContent = { Text(clock(end - chapter.start), color = Color.Gray) })
            }
        }
        item(key = "information") {
            Information(listOf(
                "Written by" to now.author,
                "Read by" to audio.narrators.joinToString(", "),
                "Series" to (now.series + if (now.volume.isNotEmpty() && now.series.isNotEmpty()) ", book ${now.volume}" else ""),
                "Published" to (about?.published?.takeIf { it.isNotEmpty() } ?: now.year),
                "Publisher" to (about?.publisher ?: ""),
                "Genres" to (about?.genres?.joinToString(", ") ?: ""),
                "Length" to runtime((audio.duration / 60).toInt()),
            ))
        }
    }
    }
}

/** "1:02:03", or "4:05" under an hour. */
fun clock(seconds: Double): String {
    val whole = maxOf(seconds, 0.0).toLong()
    val hours = whole / 3600
    val minutes = whole / 60 % 60
    val rest = whole % 60
    return if (hours > 0) "%d:%02d:%02d".format(hours, minutes, rest) else "%d:%02d".format(minutes, rest)
}
