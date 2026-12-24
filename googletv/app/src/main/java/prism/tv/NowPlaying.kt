@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.view.KeyEvent as AndroidKeyEvent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.List
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.nativeKeyCode
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.key
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.IconButton
import androidx.tv.material3.IconButtonDefaults
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text

/**
 * The audiobook playing, as the iPhone's Now Playing: its cover, the chapter, the timeline, and under the controls the
 * speed, the sleep timer and the chapters. The remote's Left and Right on the timeline go back and on, as on Google TV's
 * own players; Back leaves the book playing under the tabs, where Audiobooks' Continue Listening has it first.
 */
@Composable
fun NowPlayingScreen() {
    val playback = Player.playback
    val book = Player.playing?.let { Books.withItem(it) }
    val title = playback?.title ?: book?.title ?: ""
    val author = playback?.subtitle ?: book?.author ?: ""
    val cover = Player.picture ?: book?.picture ?: playback?.picture
    val play = remember { FocusRequester() }
    var asking by remember { mutableStateOf(Preview.word("ask").takeIf { it in setOf("speed", "sleep", "chapters") }) }
    BackHandler { Player.hideNowPlaying() }
    // Over everything; the remote stays here until Back.
    Box(Modifier.fillMaxSize().background(Color.Black).focusProperties { onExit = { cancelFocusChange() } }.focusGroup()) {
        // The cover, blurred to its colors, as Books does behind its player.
        BookCover(cover, title, Modifier.fillMaxSize().blur(80.dp), words = false)
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)))
        Row(Modifier.align(Alignment.Center).padding(horizontal = 72.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(320.dp), contentAlignment = Alignment.Center) {
                BookCover(cover, title, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
            }
            Column(Modifier.padding(start = 56.dp).width(460.dp)) {
                val chapters = playback?.chapters.orEmpty()
                val index = playback?.chapterAt(Player.time) ?: 0
                if (chapters.size > 1) {
                    Text("Chapter ${index + 1} of ${chapters.size}", style = MaterialTheme.typography.labelLarge, color = Color.LightGray)
                }
                Text(title, fontSize = 30.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold, maxLines = 2,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 6.dp))
                Text(author, style = MaterialTheme.typography.bodyLarge, color = Color.LightGray, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
                Timeline(chapters.getOrNull(index)?.title.orEmpty(), Modifier.padding(top = 20.dp))
                if (playback == null) {
                    Text("Starting…", style = MaterialTheme.typography.bodySmall, color = Color.LightGray, modifier = Modifier.padding(top = 8.dp))
                }
                Row(Modifier.fillMaxWidth().padding(top = 24.dp), horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically) {
                    Control(BookIcons.previous, "Previous Chapter", enabled = chapters.size > 1) { Player.previousChapter() }
                    Skip(back = true) { Player.skipBy(-Preferences.skipBack) }
                    Control(if (Player.isPlaying) BookIcons.pause else Icons.Filled.PlayArrow, if (Player.isPlaying) "Pause" else "Play",
                        size = 72.dp, modifier = Modifier.focusRequester(play)) { Player.togglePlay() }
                    Skip(back = false) { Player.skipBy(Preferences.skipForward) }
                    Control(BookIcons.next, "Next Chapter", enabled = index + 1 < chapters.size) { Player.nextChapter() }
                }
                Row(Modifier.fillMaxWidth().padding(top = 20.dp), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally)) {
                    OutlinedButton(onClick = { asking = "speed" }) { Text(speedName(Player.speed)) }
                    OutlinedButton(onClick = { asking = "sleep" }) {
                        Icon(BookIcons.sleep, contentDescription = null, modifier = Modifier.size(18.dp))
                        Text(when (val sleep = Player.sleep) {
                            null -> "Sleep Timer"
                            Player.Sleep.ChapterEnd -> "End of Chapter"
                            is Player.Sleep.Minutes -> "${maxOf(kotlin.math.ceil(Player.sleepLeft / 60).toInt(), 1)} min"
                        }, modifier = Modifier.padding(start = 6.dp))
                    }
                    if (chapters.size > 1) {
                        OutlinedButton(onClick = { asking = "chapters" }) {
                            Icon(Icons.Filled.List, contentDescription = null, modifier = Modifier.size(18.dp))
                            Text("Chapters", modifier = Modifier.padding(start = 6.dp))
                        }
                    }
                }
                Player.failure?.let { Text(it, color = Color(0xFFFFB340), style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 12.dp)) }
            }
        }
    }
    LaunchedEffect(Unit) { runCatching { play.requestFocus() } }
    when (asking) {
        "speed" -> Picking("Speed", Preferences.speeds.map { speedName(it) to it }, Player.speed, { asking = null }) { Player.changeSpeed(it) }
        "sleep" -> Picking("Sleep Timer",
            listOf<Pair<String, Player.Sleep?>>("Off" to null) + listOf(5, 10, 15, 30, 45, 60).map { "$it Minutes" to Player.Sleep.Minutes(it) } +
                (if ((playback?.chapters?.size ?: 0) > 1) listOf("End of Chapter" to Player.Sleep.ChapterEnd) else emptyList()),
            Player.sleep, { asking = null }) { Player.setSleepTimer(it) }
        "chapters" -> playback?.let { ChaptersDialog(it) { asking = null } }
    }
}

/** Where the person is in the book: the time gone, the chapter and the time left. Focused, Left and Right go back and on. */
@Composable
private fun Timeline(chapter: String, modifier: Modifier = Modifier) {
    var focused by remember { mutableStateOf(false) }
    val length = maxOf(Player.length, 1.0)
    val at = Player.time.coerceIn(0.0, length)
    Column(modifier.fillMaxWidth()
        .onFocusChanged { focused = it.isFocused }
        .onKeyEvent { event ->
            if (event.type != KeyEventType.KeyDown) return@onKeyEvent false
            when (event.key.nativeKeyCode) {
                AndroidKeyEvent.KEYCODE_DPAD_LEFT -> { Player.skipBy(-Preferences.skipBack); true }
                AndroidKeyEvent.KEYCODE_DPAD_RIGHT -> { Player.skipBy(Preferences.skipForward); true }
                else -> false
            }
        }
        .focusable()) {
        val part = (at / length).toFloat().coerceIn(0f, 1f)
        BoxWithConstraints(Modifier.fillMaxWidth().height(22.dp), contentAlignment = Alignment.CenterStart) {
            Box(Modifier.fillMaxWidth().height(if (focused) 8.dp else 5.dp).clip(RoundedCornerShape(4.dp))
                .background(Color.White.copy(alpha = 0.3f))) {
                Box(Modifier.fillMaxWidth(part).fillMaxHeight()
                    .background(if (focused) Color.White else Color.White.copy(alpha = 0.85f)))
            }
            // Focused, a knob where the person is, as Google TV's own players show it: seen from across the room.
            if (focused) Box(Modifier.offset(x = maxWidth * part - 11.dp).size(22.dp).clip(CircleShape).background(Color.White))
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(clock(at), style = MaterialTheme.typography.labelMedium, color = Color.LightGray, modifier = Modifier.width(80.dp))
            Text(chapter, style = MaterialTheme.typography.labelMedium, color = Color.LightGray, maxLines = 1,
                overflow = TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.weight(1f))
            Text("-" + clock(length - at), style = MaterialTheme.typography.labelMedium, color = Color.LightGray,
                textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(80.dp))
        }
    }
}

/** One of Now Playing's round buttons. */
@Composable
private fun Control(icon: ImageVector, name: String, modifier: Modifier = Modifier, size: Dp = 56.dp, enabled: Boolean = true,
                    onClick: () -> Unit) {
    IconButton(onClick = onClick, enabled = enabled, modifier = modifier.padding(horizontal = 6.dp).size(size),
        colors = IconButtonDefaults.colors(containerColor = Color.White.copy(alpha = 0.08f))) {
        Icon(icon, contentDescription = name, modifier = Modifier.size(size * 0.5f))
    }
}

/** Back or Forward by the person's seconds, the number in its arrow. */
@Composable
private fun Skip(back: Boolean, onClick: () -> Unit) {
    val seconds = if (back) Preferences.skipBack else Preferences.skipForward
    IconButton(onClick = onClick, modifier = Modifier.padding(horizontal = 6.dp).size(56.dp),
        colors = IconButtonDefaults.colors(containerColor = Color.White.copy(alpha = 0.08f))) {
        Box(contentAlignment = Alignment.Center) {
            Icon(if (back) BookIcons.back else BookIcons.forward, contentDescription = (if (back) "Back $seconds Seconds" else "Forward $seconds Seconds"),
                modifier = Modifier.size(34.dp))
            Text("$seconds", fontSize = 9.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 3.dp))
        }
    }
}

private fun speedName(speed: Float): String = (if (speed == speed.toInt().toFloat()) speed.toInt().toString() else speed.toString()) + "×"

/** A choice of a few, the current one ticked and focused first: Speed or Sleep Timer. */
@Composable
private fun <T> Picking(title: String, options: List<Pair<String, T>>, current: T, dismiss: () -> Unit, choose: (T) -> Unit) {
    val first = remember { FocusRequester() }
    Dialog(onDismissRequest = dismiss) {
        Column(Modifier.width(360.dp).clip(RoundedCornerShape(16.dp)).background(Color(0xFF202026)).padding(20.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = Color.White, modifier = Modifier.padding(start = 4.dp, bottom = 10.dp))
            val picked = options.indexOfFirst { it.second == current }.coerceAtLeast(0)
            LazyColumn(Modifier.heightIn(max = 400.dp), state = rememberLazyListState(picked)) {
                items(options.size) { index ->
                    val (name, value) = options[index]
                    ListItem(selected = false, onClick = { choose(value); dismiss() },
                        modifier = if (index == picked) Modifier.focusRequester(first) else Modifier,
                        headlineContent = { Text(name) },
                        trailingContent = { if (value == current) Icon(Icons.Filled.Check, contentDescription = "Chosen") })
                }
            }
        }
        LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
    }
}

/** The book's chapters, the one playing focused; choosing one plays from its start. */
@Composable
private fun ChaptersDialog(playback: Playback, dismiss: () -> Unit) {
    val playing = playback.chapterAt(Player.time)
    val first = remember { FocusRequester() }
    Dialog(onDismissRequest = dismiss) {
        Column(Modifier.width(520.dp).clip(RoundedCornerShape(16.dp)).background(Color(0xFF202026)).padding(20.dp)) {
            Text("Chapters", style = MaterialTheme.typography.titleMedium, color = Color.White, modifier = Modifier.padding(start = 4.dp, bottom = 10.dp))
            LazyColumn(Modifier.heightIn(max = 420.dp), state = rememberLazyListState((playing - 2).coerceAtLeast(0))) {
                items(playback.chapters.size) { index ->
                    val chapter = playback.chapters[index]
                    val end = playback.chapterEnd(index, maxOf(Player.length, playback.duration))
                    ListItem(selected = index == playing, onClick = { Player.seekTo(chapter.start); dismiss() },
                        modifier = if (index == playing) Modifier.focusRequester(first) else Modifier,
                        leadingContent = { Text("${index + 1}", color = Color.Gray, modifier = Modifier.width(28.dp)) },
                        headlineContent = { Text(chapter.title.ifEmpty { "Chapter ${index + 1}" }, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        trailingContent = { Text(clock(end - chapter.start), color = Color.Gray) })
                }
            }
        }
        LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
    }
}

/** The few shapes Material's icons have that material-icons-core leaves out (Material icons, Apache 2.0). */
object BookIcons {
    private fun icon(name: String, path: String) = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
        .addPath(addPathNodes(path), fill = SolidColor(Color.White)).build()

    val pause = icon("Pause", "M6,19h4V5H6v14zM14,5v14h4V5h-4z")
    val next = icon("SkipNext", "M6,18l8.5,-6L6,6v12zM16,6v12h2V6h-2z")
    val previous = icon("SkipPrevious", "M6,6h2v12H6zM9.5,12l8.5,6V6z")
    val back = icon("Replay", "M12,5V1L7,6l5,5V7c3.31,0 6,2.69 6,6s-2.69,6 -6,6 -6,-2.69 -6,-6H4c0,4.42 3.58,8 8,8s8,-3.58 8,-8 -3.58,-8 -8,-8z")
    val forward = icon("Forward", "M12,5V1l5,5 -5,5V7c-3.31,0 -6,2.69 -6,6s2.69,6 6,6 6,-2.69 6,-6h2c0,4.42 -3.58,8 -8,8s-8,-3.58 -8,-8 3.58,-8 8,-8z")
    val sleep = icon("Bedtime", "M12.34,2.02C6.59,1.82 2,6.42 2,12c0,5.52 4.48,10 10,10 3.71,0 6.93,-2.02 8.66,-5.02 -7.51,-0.25 -12.09,-8.43 -8.32,-14.96z")
}

/** The remote's media keys while a book is loaded, from anywhere in the app: play, pause, rewind and fast-forward by
 *  the person's seconds, and next and previous by chapter. */
object BookKeys {
    fun dispatch(event: AndroidKeyEvent): Boolean {
        if (!Player.isBook || !Player.isOpen) return false
        val act: (() -> Unit)? = when (event.keyCode) {
            AndroidKeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, AndroidKeyEvent.KEYCODE_HEADSETHOOK -> { { Player.togglePlay() } }
            AndroidKeyEvent.KEYCODE_MEDIA_PLAY -> { { Player.resume() } }
            AndroidKeyEvent.KEYCODE_MEDIA_PAUSE -> { { Player.pause() } }
            AndroidKeyEvent.KEYCODE_MEDIA_REWIND -> { { Player.skipBy(-Preferences.skipBack) } }
            AndroidKeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { { Player.skipBy(Preferences.skipForward) } }
            AndroidKeyEvent.KEYCODE_MEDIA_NEXT -> { { Player.nextChapter() } }
            AndroidKeyEvent.KEYCODE_MEDIA_PREVIOUS -> { { Player.previousChapter() } }
            else -> null
        }
        if (act != null && event.action == AndroidKeyEvent.ACTION_DOWN && event.repeatCount == 0) act()
        return act != null
    }
}
