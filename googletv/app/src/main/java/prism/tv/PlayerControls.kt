@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.os.SystemClock
import android.text.format.DateFormat
import android.view.KeyEvent
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Warning
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.LocalContentColor
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * What the player shows over the picture and how the remote moves it, as Google asks of a TV app's player: OK pauses
 * and brings up the controls, Left and Right go back and on ten seconds with a picture of the place (held, faster),
 * Up and Down bring the controls up while it plays on, and Back closes a panel, then the controls, then the player.
 */
object PlayerUi {
    private val scope = MainScope()
    var controls by mutableStateOf(false)
        private set
    /** "subtitles", "audio", "quality", "chapters" or "episodes", over the picture. */
    var panel by mutableStateOf<String?>(null)
    /** Where Left and Right have moved the place to, before it goes there. */
    var scrubTo by mutableStateOf<Double?>(null)
        private set
    private var scrubFrom = 0.0
    var timelineFocused by mutableStateOf(false)
    /** When the remote was last used, which keeps the controls up for five seconds more. */
    var touched by mutableLongStateOf(0L)
        private set
    /** What the controls should focus once they come up: "play" or "timeline". */
    var wantFocus by mutableStateOf<String?>(null)
    /** The pill that opened the panel, focused again when it closes. */
    var panelFrom: FocusRequester? = null
    private var going: Job? = null
    private var lastStep = 0L

    fun touch() {
        touched = SystemClock.uptimeMillis()
    }

    fun show(focus: String = "play") {
        controls = true
        wantFocus = focus
        touch()
    }

    fun hide() {
        controls = false
        panel = null
        if (timelineFocused) cancelScrub()
    }

    fun open(panel: String, from: FocusRequester?) {
        panelFrom = from
        this.panel = panel
        touch()
    }

    fun closePanel() {
        panel = null
        touch()
    }

    /** Left or Right: ten seconds a press; held, 30 seconds, then a minute, then two, four times a second. */
    fun nudge(forward: Boolean, event: KeyEvent) {
        val length = maxOf(Player.length, 1.0)
        if (scrubTo == null) scrubFrom = Player.time
        if (event.repeatCount > 0 && event.eventTime - lastStep < 250) return
        lastStep = event.eventTime
        val held = event.eventTime - event.downTime
        val step = when {
            event.repeatCount == 0 -> 10.0
            held < 2500 -> 30.0
            held < 5000 -> 60.0
            else -> 120.0
        }
        scrubTo = ((scrubTo ?: Player.time) + if (forward) step else -step).coerceIn(0.0, maxOf(length - 1, 0.0))
        going?.cancel()
        touch()
    }

    /** Let go with the controls hidden: it goes there a moment later, so presses in a row add up. */
    fun letGo() {
        going?.cancel()
        going = scope.launch {
            delay(600)
            go()
        }
    }

    fun go() {
        going?.cancel()
        scrubTo?.let { Player.seekTo(it) }
        scrubTo = null
    }

    fun cancelScrub() {
        going?.cancel()
        scrubTo = null
    }

    val scrubbedFrom: Double get() = scrubFrom

    fun reset() {
        controls = false
        panel = null
        scrubTo = null
        going?.cancel()
        wantFocus = null
    }
}

/** What the starting screen and Up Next show of a title before the server answers: from the library this TV read. */
data class Shown(val kicker: String, val title: String, val backdrop: String?, val still: String?, val resume: Double?, val length: Double?)

object PlayerLibrary {
    fun episode(id: String): Pair<Show?, Episode>? {
        for ((tvdb, episodes) in Store.episodes) {
            episodes.episodes.firstOrNull { it.id == id }?.let { episode ->
                return Store.library?.shows?.firstOrNull { it.tvdbId == tvdb } to episode
            }
        }
        return null
    }

    /** The show an episode is in, by any of its episodes, and its episodes. */
    fun episodes(id: String): Pair<Show?, List<Episode>>? {
        for ((tvdb, episodes) in Store.episodes) {
            if (episodes.episodes.any { it.id == id }) {
                return Store.library?.shows?.firstOrNull { it.tvdbId == tvdb } to episodes.episodes
            }
        }
        return null
    }

    fun shown(what: String?, id: String?, playback: Playback?): Shown? {
        if (id == null) return null
        if (what == "movie") {
            val movie = Store.library?.movies?.firstOrNull { it.tmdbId.toString() == id }
            return Shown(playback?.subtitle ?: movie?.year?.takeIf { it > 0 }?.toString().orEmpty(), playback?.title ?: movie?.title.orEmpty(),
                movie?.backdrop?.let { "wide:$it" }, null, movie?.viewing?.resumeAt, movie?.runtime?.takeIf { it > 0 }?.times(60.0))
        }
        val (show, episode) = episode(id) ?: (null to null)
        val kicker = playback?.subtitle ?: show?.let { "${it.title} · S${episode?.season} E${episode?.number}" }.orEmpty()
        return Shown(kicker, playback?.title ?: episode?.title.orEmpty(), show?.backdrop?.let { "wide:$it" } ?: episode?.still,
            episode?.still, episode?.takeIf { !it.played && it.position > 0 }?.position, episode?.runtime?.takeIf { it > 0 }?.times(60.0))
    }
}

/** Shapes Material's icons have that material-icons-core leaves out (Material icons, Apache 2.0). */
object PlayerIcons {
    private fun icon(name: String, vararg paths: String) = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f).apply {
        paths.forEach { addPath(addPathNodes(it), fill = SolidColor(Color.White)) }
    }.build()

    val subtitles = icon("ClosedCaption", "M19 4H5a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h14c1.1 0 2-.9 2-2V6c0-1.1-.9-2-2-2zm-8 7H9.5v-.5h-2v3h2V13H11v1c0 .55-.45 1-1 1H7c-.55 0-1-.45-1-1v-4c0-.55.45-1 1-1h3c.55 0 1 .45 1 1v1zm7 0h-1.5v-.5h-2v3h2V13H18v1c0 .55-.45 1-1 1h-3c-.55 0-1-.45-1-1v-4c0-.55.45-1 1-1h3c.55 0 1 .45 1 1v1z")
    val audio = icon("Audiotrack", "M12 3v9.28a4.39 4.39 0 0 0-1.5-.28C8.01 12 6 14.01 6 16.5S8.01 21 10.5 21c2.31 0 4.2-1.75 4.45-4H15V6h4V3h-7z")
    val quality = icon("Tune", "M3 17v2h6v-2H3zM3 5v2h10V5H3zm10 16v-2h8v-2h-8v-2h-2v6h2zM7 9v2H3v2h4v2h2V9H7zm14 4v-2H11v2h10zm-6-4h2V7h4V5h-4V3h-2v6z")
    val episodes = icon("VideoLibrary", "M4 6H2v14c0 1.1.9 2 2 2h14v-2H4V6zm16-4H8c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zm-8 12.5v-9l6 4.5-6 4.5z")
    val chapters = icon("List", "M3 13h2v-2H3v2zm0 4h2v-2H3v2zm0-8h2V7H3v2zm4 4h14v-2H7v2zm0 4h14v-2H7v2zM7 7v2h14V7H7z")
    val back10 = icon("Replay10", "M11.99 5V1l-5 5 5 5V7c3.31 0 6 2.69 6 6s-2.69 6-6 6-6-2.69-6-6h-2c0 4.42 3.58 8 8 8s8-3.58 8-8-3.58-8-8-8z",
        "M10.89 16h-.85v-3.26l-1.01.31v-.69l1.77-.63h.09V16zm4.28-1.76c0 .32-.03.6-.1.82s-.17.42-.29.57-.28.26-.45.33-.37.1-.59.1-.41-.03-.59-.1-.33-.18-.46-.33-.23-.34-.3-.57-.11-.5-.11-.82v-.74c0-.32.03-.6.1-.82s.17-.42.29-.57.28-.26.45-.33.37-.1.59-.1.41.03.59.1.33.18.46.33.23.34.3.57.11.5.11.82v.74zm-.85-.86c0-.19-.01-.35-.04-.48s-.07-.23-.12-.31-.11-.14-.19-.17-.16-.05-.25-.05-.18.02-.25.05-.14.09-.19.17-.09.18-.12.31-.04.29-.04.48v.97c0 .19.01.35.04.48s.07.24.12.32.11.14.19.17.16.05.25.05.18-.02.25-.05.14-.09.19-.17.09-.19.11-.32.04-.29.04-.48v-.97z")
    val forward10 = icon("Forward10", "M18 13c0 3.31-2.69 6-6 6s-6-2.69-6-6 2.69-6 6-6v4l5-5-5-5v4c-4.42 0-8 3.58-8 8s3.58 8 8 8 8-3.58 8-8h-2z",
        "M10.86 15.94v-4.27h-.09L9 12.3v.69l1.01-.31v3.26zm1.39-2.5v.74c0 1.9 1.31 1.82 1.44 1.82.14 0 1.44.09 1.44-1.82v-.74c0-1.9-1.31-1.82-1.44-1.82-.14 0-1.44-.09-1.44 1.82zm2.04-.12v.97c0 .77-.21 1.03-.59 1.03s-.6-.26-.6-1.03v-.97c0-.75.22-1.01.59-1.01.38-.01.6.26.6 1.01z")
    val skip = icon("SkipNext", "m6 18 8.5-6L6 6v12zM16 6v12h2V6h-2z")
}

private val Ink = Color(0xFF111114)
private val Paper = Color(0xFFE8E8ED)

/** A spinner, drawn: Compose for TV has none. */
@Composable
fun Spinner(size: Dp = 26.dp, modifier: Modifier = Modifier) {
    val turn by rememberInfiniteTransition(label = "spinner").animateFloat(0f, 360f,
        infiniteRepeatable(tween(900, easing = LinearEasing), RepeatMode.Restart), label = "turn")
    Canvas(modifier.size(size).rotate(turn)) {
        val stroke = 3.dp.toPx()
        drawCircle(Color.White.copy(alpha = 0.25f), radius = this.size.minDimension / 2 - stroke / 2, style = Stroke(stroke))
        drawArc(Color.White, -90f, 90f, false, topLeft = Offset(stroke / 2, stroke / 2),
            size = Size(this.size.width - stroke, this.size.height - stroke), style = Stroke(stroke, cap = StrokeCap.Round))
    }
}

/** The title's own picture with its name, where it starts and a spinner, until the first frame of it comes. */
@Composable
fun StartingScreen(shown: Shown?) {
    Box(Modifier.fillMaxSize().background(Color(0xFF0C0C0F))) {
        shown?.backdrop?.let {
            AsyncImage(model = pictureUrl(it), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.35f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.92f))))
        Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(0f to Color.Black.copy(alpha = 0.55f), 0.7f to Color.Transparent)))
        Column(Modifier.align(Alignment.BottomStart).padding(start = 64.dp, bottom = 72.dp).width(640.dp)) {
            if (!shown?.kicker.isNullOrEmpty()) Text(shown!!.kicker, fontSize = 16.sp, fontWeight = FontWeight.Medium, color = Color(0xFFD8D8DE))
            Text(shown?.title.orEmpty(), fontSize = 44.sp, lineHeight = 50.sp, fontWeight = FontWeight.Bold, color = Color.White,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
            val at = Player.startsAt.takeIf { it > 1 } ?: shown?.resume?.takeIf { Player.playback == null && !Player.fromStart && it > 1 }
            val length = Player.playback?.duration?.takeIf { it > 0 } ?: shown?.length
            Row(Modifier.padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Spinner()
                Text(when {
                    at != null && length != null -> "Resuming at ${clock(at)} · ${timeLeft(length - at)}"
                    at != null -> "Resuming at ${clock(at)}"
                    else -> "From the start"
                }, fontSize = 16.sp, color = Color(0xFFD0D0D6), modifier = Modifier.padding(start = 12.dp))
            }
            if (at != null && length != null && length > 0) {
                Box(Modifier.padding(top = 16.dp).width(320.dp).height(4.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.22f))) {
                    Box(Modifier.fillMaxWidth((at / length).toFloat().coerceIn(0.02f, 1f)).fillMaxHeight().background(Color.White))
                }
            }
        }
        Row(Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = 40.dp), verticalAlignment = Alignment.CenterVertically) {
            KeyCap("BACK")
            Text("Cancel", fontSize = 13.sp, color = Color(0xFFA8A8B0), modifier = Modifier.padding(start = 8.dp))
        }
    }
}

@Composable
private fun KeyCap(name: String) {
    Box(Modifier.height(22.dp).clip(RoundedCornerShape(6.dp)).background(Color.White.copy(alpha = 0.08f)).padding(horizontal = 7.dp),
        contentAlignment = Alignment.Center) {
        Text(name, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = Color(0xFFD8D8DE))
    }
}

/** The time of day, as this TV shows it ("9:12" or "21:12"), moving on each minute. */
@Composable
private fun rememberNow(): Long {
    val now by produceState(System.currentTimeMillis()) {
        while (true) {
            value = System.currentTimeMillis()
            delay(60_000L - value % 60_000L)
        }
    }
    return now
}

/** The controls: the title and the time at the top, the timeline, the buttons and the choices at the bottom. With
 *  `scrubOnly`, only the timeline, while Left and Right move the place with the controls hidden. */
@Composable
fun Controls(playback: Playback, scrubOnly: Boolean, playFocus: FocusRequester, timelineFocus: FocusRequester) {
    val context = LocalContext.current
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(260.dp).background(Brush.verticalGradient(
            0f to Color.Transparent, 0.4f to Color.Black.copy(alpha = 0.55f), 1f to Color.Black.copy(alpha = 0.88f))))
        if (!scrubOnly) {
            Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().height(170.dp).background(Brush.verticalGradient(
                0f to Color.Black.copy(alpha = 0.72f), 1f to Color.Transparent)))
            Column(Modifier.align(Alignment.TopStart).padding(start = 48.dp, top = 30.dp).width(560.dp)) {
                if (playback.subtitle.isNotEmpty()) Text(playback.subtitle, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = Color(0xFFD8D8DE))
                Text(playback.title, fontSize = 28.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold, color = Color.White, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
            }
            val now = rememberNow()
            val format = DateFormat.getTimeFormat(context)
            Column(Modifier.align(Alignment.TopEnd).padding(end = 48.dp, top = 30.dp), horizontalAlignment = Alignment.End) {
                Text(format.format(java.util.Date(now)), fontSize = 22.sp, fontWeight = FontWeight.Medium, color = Color.White)
                val left = maxOf(Player.length - Player.time, 0.0)
                Text("Ends at ${format.format(java.util.Date(now + (left * 1000).toLong()))}", fontSize = 13.sp, color = Color(0xFFD0D0D6),
                    modifier = Modifier.padding(top = 4.dp))
                val stream = listOfNotNull(playback.stream, when (playback.network) {
                    "home" -> "Home network"
                    "away" -> "Away"
                    else -> null
                }).joinToString(" · ")
                if (stream.isNotEmpty()) Text(stream, fontSize = 12.sp, color = Color(0xFFA8A8B0), modifier = Modifier.padding(top = 3.dp))
            }
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(start = 48.dp, end = 48.dp, bottom = if (scrubOnly) 60.dp else 30.dp)) {
            Timeline(playback, timelineFocus, playFocus, enabled = !scrubOnly)
            if (!scrubOnly) Buttons(playback, playFocus)
        }
    }
}

/** Where it is: played, loaded, the chapters, and the place Left and Right moved to, with its picture over it. */
@Composable
private fun Timeline(playback: Playback, focus: FocusRequester, playFocus: FocusRequester, enabled: Boolean) {
    val length = maxOf(Player.length, 1.0)
    val scrub = PlayerUi.scrubTo
    val shownAt = (scrub ?: Player.time).coerceIn(0.0, length)
    val focused = PlayerUi.timelineFocused && enabled
    Column(Modifier.fillMaxWidth()) {
        BoxWithConstraints(Modifier.fillMaxWidth().height(22.dp)
            .focusRequester(focus)
            // Down always goes to Play, wherever the place is along the timeline.
            .focusProperties { down = playFocus }
            .onFocusChanged {
                PlayerUi.timelineFocused = it.isFocused
                if (!it.isFocused && PlayerUi.scrubTo != null && PlayerUi.controls) PlayerUi.cancelScrub()
            }
            .focusable(enabled), contentAlignment = Alignment.CenterStart) {
            val width = maxWidth
            Canvas(Modifier.fillMaxWidth().height(if (focused || scrub != null) 8.dp else 5.dp)) {
                val radius = CornerRadius(size.height / 2, size.height / 2)
                drawRoundRect(Color.White.copy(alpha = 0.22f), cornerRadius = radius)
                val loaded = (Player.loaded / length).toFloat().coerceIn(0f, 1f)
                drawRoundRect(Color.White.copy(alpha = 0.38f), size = Size(size.width * loaded, size.height), cornerRadius = radius)
                val played = (shownAt / length).toFloat().coerceIn(0f, 1f)
                drawRoundRect(Color.White, size = Size(size.width * played, size.height), cornerRadius = radius)
                // The chapters' starts, as gaps in the bar.
                if (playback.chapters.size > 1) {
                    for (chapter in playback.chapters.drop(1)) {
                        val x = (chapter.start / length).toFloat() * size.width
                        drawRect(Color.Black.copy(alpha = 0.75f), topLeft = Offset(x - 1.5f, -1f), size = Size(3f, size.height + 2f))
                    }
                }
                // Where it plays now, while the place moves.
                if (scrub != null) {
                    val x = (Player.time / length).toFloat() * size.width
                    drawRoundRect(Color.White.copy(alpha = 0.75f), topLeft = Offset(x - 2f, size.height / 2 - 9.dp.toPx()),
                        size = Size(4f, 18.dp.toPx()), cornerRadius = CornerRadius(2f, 2f))
                }
            }
            if (focused || scrub != null) {
                Box(Modifier.offset(x = width * (shownAt / length).toFloat() - 11.dp).size(22.dp).clip(CircleShape).background(Color.White))
            }
            if (scrub != null) ScrubPicture(playback, scrub, width * (scrub / length).toFloat(), width)
        }
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(clock(shownAt), fontSize = 13.sp, color = Color(0xFFD4D4DA), modifier = Modifier.width(90.dp))
            val chapter = playback.chapters.getOrNull(playback.chapterAt(shownAt))?.title.orEmpty().takeIf { playback.chapters.size > 1 }
            Text(chapter.orEmpty(), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = Paper, maxLines = 1, overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center, modifier = Modifier.weight(1f))
            Text("-" + clock(length - shownAt), fontSize = 13.sp, color = Color(0xFFD4D4DA), textAlign = TextAlign.End, modifier = Modifier.width(90.dp))
        }
    }
}

/** The picture at the place Left and Right moved to, over the timeline, with its time and how far that is. */
@Composable
private fun ScrubPicture(playback: Playback, at: Double, x: Dp, width: Dp) {
    @Suppress("UNUSED_VARIABLE") val sheets = Thumbs.version
    val picture = Thumbs.at(playback, at)
    val pictureWidth = 224.dp
    val left = (x - pictureWidth / 2).coerceIn(0.dp, maxOf(width - pictureWidth, 0.dp))
    // Drawn above the timeline, so it may reach past the timeline's own 22 dp.
    Column(Modifier.offset(x = left, y = (-30).dp).wrapContentHeight(Alignment.Bottom, unbounded = true).width(pictureWidth),
        horizontalAlignment = Alignment.CenterHorizontally) {
        if (picture != null) {
            Image(picture, contentDescription = null, contentScale = ContentScale.Crop,
                modifier = Modifier.width(pictureWidth).height(126.dp).clip(RoundedCornerShape(10.dp))
                    .background(Color.Black).border(1.5.dp, Color.White.copy(alpha = 0.6f), RoundedCornerShape(10.dp)))
        }
        val moved = at - PlayerUi.scrubbedFrom
        Row(Modifier.padding(top = 8.dp).clip(RoundedCornerShape(8.dp)).background(Color(0xE618181D)).padding(horizontal = 10.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text(clock(at), fontSize = 16.sp, fontWeight = FontWeight.Bold, color = Color.White)
            Text((if (moved < 0) "−" else "+") + distance(kotlin.math.abs(moved)), fontSize = 12.sp, color = Color(0xFFD0D0D6),
                modifier = Modifier.padding(start = 8.dp))
        }
    }
}

private fun distance(seconds: Double): String = when {
    seconds < 60 -> "${seconds.toInt()} s"
    seconds < 3600 -> "${(seconds / 60).toInt()} min"
    else -> "%d hr %d min".format((seconds / 3600).toInt(), (seconds / 60 % 60).toInt())
}

/** Play or Pause, back and on ten seconds, then the choices: Subtitles, Audio, Quality, and Episodes or Chapters. */
@Composable
private fun Buttons(playback: Playback, playFocus: FocusRequester) {
    Row(Modifier.fillMaxWidth().padding(top = 18.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Round(if (Player.isPlaying) BookIcons.pause else Icons.Filled.PlayArrow, if (Player.isPlaying) "Pause" else "Play", 52.dp,
            Modifier.focusRequester(playFocus)) { Player.togglePlay() }
        Round(PlayerIcons.back10, "Back 10 Seconds", 44.dp) { Player.skipBy(-10) }
        Round(PlayerIcons.forward10, "Forward 10 Seconds", 44.dp) { Player.skipBy(10) }
        Spacer(Modifier.weight(1f))
        val subtitles = remember { FocusRequester() }
        val audio = remember { FocusRequester() }
        val quality = remember { FocusRequester() }
        val more = remember { FocusRequester() }
        if (playback.subtitles.isNotEmpty()) {
            Pill(PlayerIcons.subtitles, "Subtitles", Player.subtitles?.let { TrackRules.languageName(it.language).ifEmpty { it.title } } ?: "Off",
                subtitles) { PlayerUi.open("subtitles", subtitles) }
        }
        if (playback.audio.size > 1) {
            Pill(PlayerIcons.audio, "Audio", playback.playingAudio?.let { TrackRules.audioName(it, playback) }, audio) { PlayerUi.open("audio", audio) }
        }
        Pill(PlayerIcons.quality, "Quality", Preferences.qualities.firstOrNull { it.first == Player.cap }?.second, quality) {
            PlayerUi.open("quality", quality)
        }
        if (playback.what == "episode" && PlayerLibrary.episodes(playback.id) != null) {
            Pill(PlayerIcons.episodes, "Episodes", null, more) { PlayerUi.open("episodes", more) }
        } else if (playback.chapters.size > 1) {
            Pill(PlayerIcons.chapters, "Chapters", null, more) { PlayerUi.open("chapters", more) }
        }
    }
}

@Composable
private fun Round(icon: ImageVector, name: String, size: Dp, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Surface(onClick = onClick, modifier = modifier.size(size),
        shape = ClickableSurfaceDefaults.shape(CircleShape),
        colors = ClickableSurfaceDefaults.colors(containerColor = Color.White.copy(alpha = 0.14f), contentColor = Color.White,
            focusedContainerColor = Paper, focusedContentColor = Ink),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.1f)) {
        Icon(icon, contentDescription = name, modifier = Modifier.align(Alignment.Center).size(size * 0.56f))
    }
}

@Composable
private fun Pill(icon: ImageVector, name: String, value: String?, focus: FocusRequester, onClick: () -> Unit) {
    Surface(onClick = { PlayerUi.touch(); onClick() }, modifier = Modifier.height(40.dp).focusRequester(focus),
        shape = ClickableSurfaceDefaults.shape(RoundedCornerShape(20.dp)),
        colors = ClickableSurfaceDefaults.colors(containerColor = Color.Transparent, contentColor = Color(0xFFECECF0),
            focusedContainerColor = Paper, focusedContentColor = Ink),
        border = ClickableSurfaceDefaults.border(border = Border(BorderStroke(1.5.dp, Color.White.copy(alpha = 0.35f))),
            focusedBorder = Border(BorderStroke(1.5.dp, Paper))),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.1f)) {
        Row(Modifier.fillMaxHeight().padding(start = 13.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
            Text(name, fontSize = 14.sp, fontWeight = FontWeight.Medium, modifier = Modifier.padding(start = 8.dp))
            if (value != null) {
                Text(value, fontSize = 14.sp, color = LocalContentColor.current.copy(alpha = 0.7f), maxLines = 1, softWrap = false,
                    modifier = Modifier.padding(start = 6.dp))
            }
        }
    }
}

/** Room for a pill's value, so a long track name doesn't push the others off the screen. */
/** Skip Intro, Skip Recap, or a slower stream: over the picture, bottom right, pressed with OK while the controls are
 *  hidden. A bar drains while Skip Intro stays up. */
@Composable
fun ActionPill(icon: ImageVector, words: String, left: Float?, modifier: Modifier = Modifier) {
    Box(modifier.height(44.dp).clip(RoundedCornerShape(22.dp)).background(Paper)) {
        Row(Modifier.fillMaxHeight().padding(horizontal = 22.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, contentDescription = null, tint = Ink, modifier = Modifier.size(20.dp))
            Text(words, fontSize = 16.sp, fontWeight = FontWeight.Medium, color = Ink, modifier = Modifier.padding(start = 8.dp))
        }
        if (left != null) {
            // matchParentSize, so the draining bar doesn't widen the pill.
            Box(Modifier.matchParentSize()) {
                Box(Modifier.align(Alignment.BottomStart).fillMaxWidth(left.coerceIn(0f, 1f)).height(4.dp).background(Ink.copy(alpha = 0.35f)))
            }
        }
    }
}

/** A word over the picture, top right: "Skipped the intro". */
@Composable
fun NoticeChip(words: String, modifier: Modifier = Modifier) {
    Row(modifier.clip(RoundedCornerShape(12.dp)).background(Color(0xE618181D)).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(words, fontSize = 14.sp, color = Paper)
    }
}

/** The next episode, once the credits start: its picture and name, Play with the seconds left filling it, and Watch
 *  Credits. Play has the remote. */
@Composable
fun UpNextCard(next: Playback.Next, left: Double, modifier: Modifier = Modifier) {
    val play = remember { FocusRequester() }
    val found = PlayerLibrary.episode(next.id)
    val still = found?.second?.still ?: found?.first?.backdrop?.let { "wide:$it" }
    Column(modifier.width(360.dp).clip(RoundedCornerShape(16.dp)).background(Color(0xF018181D))) {
        Box(Modifier.fillMaxWidth().height(190.dp).background(Color(0xFF26262C))) {
            AsyncImage(model = pictureUrl(still), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            found?.second?.runtime?.takeIf { it > 0 }?.let {
                Text("$it min", fontSize = 12.sp, fontWeight = FontWeight.Medium, color = Color.White,
                    modifier = Modifier.align(Alignment.BottomStart).padding(12.dp).clip(RoundedCornerShape(6.dp))
                        .background(Color.Black.copy(alpha = 0.6f)).padding(horizontal = 8.dp, vertical = 3.dp))
            }
        }
        Column(Modifier.padding(start = 18.dp, end = 18.dp, top = 14.dp, bottom = 18.dp)) {
            Text("UP NEXT · ${next.subtitle}", fontSize = 12.sp, fontWeight = FontWeight.Medium, color = Color(0xFFA8A8B0), letterSpacing = 0.6.sp)
            Text(next.title, fontSize = 20.sp, fontWeight = FontWeight.Bold, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 3.dp))
            Row(Modifier.padding(top = 14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val counting = Preferences.playNextEpisode && left > 0
                CardButton(if (counting) "Play in ${left.toInt()}" else "Play", Icons.Filled.PlayArrow, primary = true,
                    filled = if (counting) (1 - left / 15.0).toFloat() else null, modifier = Modifier.focusRequester(play)) { Player.playNext() }
                CardButton("Watch Credits", null, primary = false) { Player.watchCredits() }
            }
        }
    }
    LaunchedEffect(next.id) { runCatching { play.requestFocus() } }
}

@Composable
fun CardButton(words: String, icon: ImageVector?, primary: Boolean, modifier: Modifier = Modifier, filled: Float? = null, height: Dp = 40.dp,
               onClick: () -> Unit) {
    Surface(onClick = onClick, modifier = modifier.height(height),
        shape = ClickableSurfaceDefaults.shape(RoundedCornerShape(height / 2)),
        colors = ClickableSurfaceDefaults.colors(containerColor = if (primary) Paper.copy(alpha = 0.9f) else Color.Transparent,
            contentColor = if (primary) Ink else Color(0xFFECECF0), focusedContainerColor = Paper, focusedContentColor = Ink),
        border = ClickableSurfaceDefaults.border(border = if (primary) Border.None else Border(BorderStroke(1.5.dp, Color.White.copy(alpha = 0.35f))),
            focusedBorder = Border.None),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.08f)) {
        if (filled != null) Box(Modifier.matchParentSize()) {
            Box(Modifier.fillMaxHeight().fillMaxWidth(filled.coerceIn(0f, 1f)).background(Ink.copy(alpha = 0.13f)))
        }
        Row(Modifier.fillMaxHeight().padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
            if (icon != null) Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp).padding(end = 2.dp))
            Text(words, fontSize = 15.sp, fontWeight = FontWeight.Medium, modifier = Modifier.padding(start = if (icon != null) 6.dp else 0.dp))
        }
    }
}

/** The season's episodes along the bottom, the one playing marked; choosing one plays it. Other seasons above them. */
@Composable
fun EpisodesShelf(playback: Playback, close: () -> Unit, modifier: Modifier = Modifier) {
    val (show, episodes) = PlayerLibrary.episodes(playback.id) ?: return
    val playing = episodes.firstOrNull { it.id == playback.id }
    var season by remember { mutableStateOf(playing?.season ?: episodes.firstOrNull()?.season ?: 1) }
    val seasons = episodes.map { it.season }.distinct().sorted()
    val inSeason = episodes.filter { it.season == season }
    var rowFocused by remember { mutableStateOf(false) }
    val first = remember { FocusRequester() }
    val start = inSeason.indexOfFirst { it.id == playback.id }.coerceAtLeast(0)
    Box(modifier.fillMaxWidth().height(262.dp).background(Brush.verticalGradient(
        0f to Color(0x000C0C0F), 0.22f to Color(0xEB0C0C0F), 1f to Color(0xFF0C0C0F)))) {
        Column(Modifier.padding(top = 36.dp)) {
            LazyRow(contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 44.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(seasons.size) { index ->
                    val number = seasons[index]
                    CardButton(if (number == 0) "Specials" else "Season $number", null, primary = number == season, height = 30.dp) { season = number }
                }
            }
            LazyRow(Modifier.padding(top = 14.dp).onFocusChanged { rowFocused = it.hasFocus }, state = rememberLazyListState(start),
                contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 48.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                items(inSeason.size, key = { inSeason[it].id }) { index ->
                    val episode = inSeason[index]
                    EpisodeCard(episode, show, episode.id == playback.id,
                        if (index == start) Modifier.focusRequester(first) else Modifier) {
                        close()
                        if (episode.id != playback.id) Player.play("episode", episode.id)
                    }
                }
            }
        }
    }
    LaunchedEffect(season) { first.focusWhenPlaced { rowFocused } }
}

/** Asks for focus until it lands: an item of a lazy list or row may not be placed yet on the first frame. */
suspend fun FocusRequester.focusWhenPlaced(landed: () -> Boolean) {
    repeat(20) {
        runCatching { requestFocus() }
        delay(50)
        if (landed()) return
    }
}

@Composable
private fun EpisodeCard(episode: Episode, show: Show?, playing: Boolean, modifier: Modifier, onClick: () -> Unit) {
    Column(Modifier.width(228.dp)) {
        Surface(onClick = onClick, modifier = modifier.fillMaxWidth().height(128.dp),
            shape = ClickableSurfaceDefaults.shape(RoundedCornerShape(10.dp)),
            colors = ClickableSurfaceDefaults.colors(containerColor = Color(0xFF26262C), focusedContainerColor = Color(0xFF26262C)),
            border = ClickableSurfaceDefaults.border(focusedBorder = Border(BorderStroke(3.dp, Color.White))),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f)) {
            AsyncImage(model = pictureUrl(episode.still ?: show?.backdrop?.let { "wide:$it" }), contentDescription = episode.title,
                contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            val part = when {
                playing -> Player.time / maxOf(Player.length, 1.0)
                episode.played -> 1.0
                episode.position > 0 && episode.runtime > 0 -> episode.position / (episode.runtime * 60.0)
                else -> null
            }
            if (part != null) {
                Box(Modifier.align(Alignment.BottomStart).padding(horizontal = 10.dp, vertical = 8.dp).fillMaxWidth().height(4.dp)
                    .clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.35f))) {
                    Box(Modifier.fillMaxWidth(part.toFloat().coerceIn(0.02f, 1f)).fillMaxHeight().background(Color.White))
                }
            }
            if (playing) {
                Text("Playing", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Ink, modifier = Modifier.align(Alignment.TopStart)
                    .padding(8.dp).clip(RoundedCornerShape(5.dp)).background(Paper).padding(horizontal = 7.dp, vertical = 3.dp))
            }
        }
        Text(episode.title.ifEmpty { "Episode ${episode.number}" }, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = Color.White,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
        val note = when {
            playing -> timeLeft(Player.length - Player.time)
            episode.position > 0 && !episode.played && episode.runtime > 0 -> timeLeft(episode.runtime * 60.0 - episode.position)
            episode.runtime > 0 -> "${episode.runtime} min"
            else -> ""
        }
        Text("E${episode.number}" + (if (note.isNotEmpty()) " · $note" else ""), fontSize = 12.sp, color = Color(0xFFA8A8B0))
    }
}

/** Why it isn't playing, over the title's picture: plain words, the cause in small ones, and what can be done. */
@Composable
fun TroubleScreen(trouble: Player.Trouble, shown: Shown?, playback: Playback?) {
    val again = remember { FocusRequester() }
    Box(Modifier.fillMaxSize().background(Color(0xFF0C0C0F))) {
        shown?.backdrop?.let {
            AsyncImage(model = pictureUrl(it), contentDescription = null, contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().blur(14.dp))
        }
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.6f)))
        Column(Modifier.align(Alignment.CenterStart).padding(start = 64.dp).width(640.dp)) {
            // What it was: the film's name, or the show's with the episode ("Show · S1 E3").
            val name = if (Player.what == "episode") shown?.kicker?.ifEmpty { null } ?: playback?.subtitle?.ifEmpty { null }
                else shown?.title?.ifEmpty { null } ?: playback?.title?.ifEmpty { null }
            val kicker = listOfNotNull(name, if (trouble.at > 1) "stopped at ${clock(trouble.at)}" else null).joinToString(" · ")
            if (kicker.isNotEmpty()) Text(kicker, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = Color(0xFFD8D8DE))
            Row(Modifier.padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Warning, contentDescription = null, tint = Color(0xFFFFB340), modifier = Modifier.size(34.dp))
                Text("This didn’t play", fontSize = 32.sp, fontWeight = FontWeight.Bold, color = Color.White, modifier = Modifier.padding(start = 12.dp))
            }
            Text(trouble.words, fontSize = 16.sp, lineHeight = 23.sp, color = Color(0xFFD0D0D6), modifier = Modifier.padding(top = 12.dp))
            trouble.detail?.let { Text(it, fontSize = 12.sp, color = Color(0xFF8E8E98), modifier = Modifier.padding(top = 8.dp)) }
            Row(Modifier.padding(top = 26.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                CardButton("Try Again", Icons.Filled.Refresh, primary = true, height = 44.dp, modifier = Modifier.focusRequester(again)) {
                    Player.tryAgain()
                }
                Player.lowerQuality()?.let { lower ->
                    CardButton("Play at ${lower / 1_000_000} Mbps", null, primary = false, height = 44.dp) { Player.tryAgain(lower) }
                }
                CardButton("Back", null, primary = false, height = 44.dp) { Player.close() }
            }
        }
    }
    LaunchedEffect(trouble) { runCatching { again.requestFocus() } }
}

/** "Loading…", in the middle of the picture, while the stream catches up. */
@Composable
fun Loading(words: String, modifier: Modifier = Modifier) {
    // On a dark chip, so it reads over a bright picture too.
    Column(modifier.clip(RoundedCornerShape(16.dp)).background(Color(0xCC111114)).padding(horizontal = 24.dp, vertical = 18.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Spinner(40.dp)
        Text(words, fontSize = 14.sp, color = Color(0xFFE8E8ED), modifier = Modifier.padding(top = 12.dp))
    }
}

/** Seconds since the player began to wait for the stream, ticking while it waits. */
@Composable
fun rememberWaiting(): Double {
    val since = Player.waitingSince
    val waited by produceState(0.0, since) {
        value = 0.0
        if (since == 0L) return@produceState
        while (true) {
            value = (SystemClock.uptimeMillis() - since) / 1000.0
            delay(250)
        }
    }
    return if (since == 0L) 0.0 else waited
}
