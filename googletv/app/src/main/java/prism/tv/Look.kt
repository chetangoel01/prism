@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.mutableIntStateOf
import kotlinx.coroutines.launch
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Button
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Card
import androidx.tv.material3.CardDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import androidx.tv.material3.darkColorScheme
import coil3.compose.AsyncImage

/**
 * Sizes on Google's TV grid: a 1080p TV is 960 by 540 dp, with 48 dp at the sides, and 12 columns of 52 dp with 20 dp
 * between them. A poster spans two columns and a wide card three.
 */
object TvLook {
    val margin = 48.dp
    val poster = 124.dp
    val wide = 196.dp
    val gap = 20.dp
    /** Where a tab's content starts, below the tabs over it. */
    val underTabs = 76.dp
}

@Composable
fun PrismTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = darkColorScheme(
            primary = Color(0xFFE8E8ED),
            onPrimary = Color(0xFF111114),
            surface = Color(0xFF16161A),
            background = Color(0xFF0C0C0F),
        ),
        content = content,
    )
}

/** A row of cards under its heading, scrolled sideways by the remote. */
fun LazyListScope.shelf(title: String, content: LazyListScope.() -> Unit) {
    item(key = "title-$title") {
        Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = TvLook.margin, top = 8.dp))
    }
    item(key = "row-$title") {
        LazyRow(
            contentPadding = PaddingValues(horizontal = TvLook.margin, vertical = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(TvLook.gap),
            content = content,
        )
    }
}

/** A poster that grows when focused, with its title under it. */
@Composable
fun PosterCard(picture: String?, title: String, subtitle: String, onClick: () -> Unit, modifier: Modifier = Modifier,
               width: Dp = TvLook.poster, onLongClick: (() -> Unit)? = null) {
    Column(modifier.width(width)) {
        val me = remember { FocusRequester() }
        Card(
            onClick = { Opener.last = me; onClick() },
            onLongClick = onLongClick?.let { hold -> { Opener.last = me; hold() } },
            modifier = Modifier.focusRequester(me).fillMaxWidth().aspectRatio(2f / 3f),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)),
            scale = CardDefaults.scale(focusedScale = 1.08f),
        ) {
            Box(Modifier.fillMaxSize().background(Color(0xFF26262C)), contentAlignment = Alignment.Center) {
                Text(title, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 3,
                    modifier = Modifier.padding(8.dp))
                AsyncImage(model = pictureUrl(picture), contentDescription = title, contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize())
            }
        }
        Text(title, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 8.dp))
        if (subtitle.isNotEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** At the end of a row: the whole list behind it, with its filters. A poster's size, so the row keeps its line. */
@Composable
fun SeeAllCard(onClick: () -> Unit) {
    Column(Modifier.width(TvLook.poster)) {
        val me = remember { FocusRequester() }
        Card(
            onClick = { Opener.last = me; onClick() },
            modifier = Modifier.focusRequester(me).fillMaxWidth().aspectRatio(2f / 3f),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)),
            scale = CardDefaults.scale(focusedScale = 1.08f),
        ) {
            Box(Modifier.fillMaxSize().background(Color(0xFF26262C)), contentAlignment = Alignment.Center) {
                Text("See All", style = MaterialTheme.typography.titleMedium)
            }
        }
    }
}

/** A 16:9 picture with its title under it and how far the person is, for Continue Watching and episodes. */
@Composable
fun WideCard(picture: String?, title: String, subtitle: String, progress: Double?, onClick: () -> Unit,
             modifier: Modifier = Modifier, onLongClick: (() -> Unit)? = null) {
    Column(modifier.width(TvLook.wide)) {
        val me = remember { FocusRequester() }
        Card(
            onClick = { Opener.last = me; onClick() },
            onLongClick = onLongClick?.let { hold -> { Opener.last = me; hold() } },
            modifier = Modifier.focusRequester(me).fillMaxWidth().aspectRatio(16f / 9f),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)),
            scale = CardDefaults.scale(focusedScale = 1.06f),
        ) {
            Box(Modifier.fillMaxSize().background(Color(0xFF26262C))) {
                AsyncImage(model = pictureUrl(picture), contentDescription = title, contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize())
                if (progress != null) {
                    Box(Modifier.align(Alignment.BottomStart).padding(10.dp).fillMaxWidth().height(4.dp)
                        .clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.35f))) {
                        Box(Modifier.fillMaxWidth(progress.toFloat().coerceIn(0.02f, 1f)).height(4.dp).background(Color.White))
                    }
                }
            }
        }
        Text(title, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 8.dp))
        if (subtitle.isNotEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.labelSmall, color = Color.Gray, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** A backdrop from edge to edge behind the top of a page, darker to the left for the words over it, fading below. */
@Composable
fun Backdrop(backdrop: String?, modifier: Modifier = Modifier) {
    Box(modifier) {
        AsyncImage(model = backdrop?.let { pictureUrl("wide:$it") }, contentDescription = null, contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxSize())
        Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(
            0f to Color.Black.copy(alpha = 0.85f), 0.55f to Color.Black.copy(alpha = 0.35f), 1f to Color.Transparent)))
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(
            0.5f to Color.Transparent, 1f to MaterialTheme.colorScheme.background)))
    }
}

/** A title's logo where it has one, else its name, large. */
@Composable
fun TitleMark(logo: String?, title: String) {
    if (logo != null) {
        AsyncImage(model = pictureUrl(logo), contentDescription = title, contentScale = ContentScale.Fit,
            alignment = Alignment.BottomStart, modifier = Modifier.widthIn(max = 320.dp).heightIn(max = 110.dp))
    } else {
        Text(title, fontSize = 38.sp, lineHeight = 42.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.widthIn(max = 560.dp))
    }
}

/** A title's details in two columns, leaving out what the library doesn't know. The remote can move down to it, so the
 *  page scrolls to show it. */
@Composable
fun Information(rows: List<Pair<String, String>>) {
    var isFocused by remember { mutableStateOf(false) }
    Column(
        Modifier.padding(horizontal = TvLook.margin - 14.dp).clip(RoundedCornerShape(14.dp))
            .background(Color.White.copy(alpha = if (isFocused) 0.08f else 0f))
            .onFocusChanged { isFocused = it.isFocused }.focusable().padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text("Information", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(bottom = 4.dp))
        for ((name, value) in rows.filter { it.second.isNotEmpty() }) {
            androidx.compose.foundation.layout.Row {
                Text(name, style = MaterialTheme.typography.bodySmall, color = Color.Gray, modifier = Modifier.width(110.dp))
                Text(value, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

/** One of a card's choices: its name, and what it does, which says why not when it couldn't. */
class Choice(val name: String, val act: suspend () -> String?)

/** What pressing and holding OK on a card offers: a title, then its choices, and Cancel; Back closes it too. A question
 *  has a message under its title. */
class Choices(val title: String, val choices: List<Choice>, val message: String? = null)

/** The card's choices over the screen, as Google TV shows more options for a long press. */
@Composable
fun ChoicesDialog(choices: Choices, dismiss: () -> Unit) {
    val first = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    var failure by remember { mutableStateOf<String?>(null) }
    // A window of its own, so the card under it keeps its focus and has it again when Back or Cancel closes this.
    Dialog(onDismissRequest = dismiss) {
        Column(Modifier.width(380.dp).clip(RoundedCornerShape(16.dp)).background(Color(0xFF202026)).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(choices.title, style = MaterialTheme.typography.titleMedium, color = Color.White, maxLines = 2,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(bottom = 6.dp))
            choices.message?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = Color.LightGray, modifier = Modifier.padding(bottom = 6.dp))
            }
            choices.choices.forEachIndexed { index, choice ->
                Button(onClick = { scope.launch { failure = choice.act(); if (failure == null) dismiss() } },
                    modifier = Modifier.fillMaxWidth().let { if (index == 0) it.focusRequester(first) else it }) { Text(choice.name) }
            }
            OutlinedButton(onClick = dismiss, modifier = Modifier.fillMaxWidth()) { Text("Cancel") }
            failure?.let { Text(it, color = Color(0xFFFFB340), style = MaterialTheme.typography.bodySmall) }
        }
        LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
    }
}

/**
 * The card or button the remote last pressed to open a page or the player, so that closing it puts focus straight
 * back there, as Google asks, rather than on the first thing on the screen.
 */
object Opener {
    var last: FocusRequester? = null

    /** Focus on `requester`, if it is still on the screen. */
    fun focus(requester: FocusRequester?): Boolean =
        requester != null && runCatching { requester.requestFocus(FocusDirection.Enter) }.getOrDefault(false)
}

/**
 * Whether the tab showing has scrolled from its top, so the tabs make way for it, as Google TV's own do; a count
 * that Back going up to the tabs moves on, which takes the tab's content back to its top; and what its content asks of
 * the tabs.
 */
object TabContent {
    var scrolled by mutableStateOf(false)
    var toTop by mutableIntStateOf(0)
    /** A way on that a tab's own content asks for (NothingHere's button): another tab by its name, or AGAIN. */
    var asked by mutableStateOf<String?>(null)
    /** The library being read again for Try Again. */
    var trying by mutableStateOf(false)
    /** Whether NothingHere's button has focus, which it takes with it should it go. */
    var onButton by mutableStateOf(false)
    const val AGAIN = "again"
}

@Composable
fun FollowTabScroll(state: LazyListState) =
    FollowTabScroll({ state.firstVisibleItemIndex == 0 && state.firstVisibleItemScrollOffset < 48 }) { state.animateScrollToItem(0) }

@Composable
fun FollowTabScroll(state: LazyGridState) =
    FollowTabScroll({ state.firstVisibleItemIndex == 0 && state.firstVisibleItemScrollOffset < 48 }) { state.animateScrollToItem(0) }

@Composable
private fun FollowTabScroll(atTop: () -> Boolean, toTop: suspend () -> Unit) {
    val scrolled by remember { derivedStateOf { !atTop() } }
    LaunchedEffect(scrolled) { TabContent.scrolled = scrolled }
    DisposableEffect(Unit) { onDispose { TabContent.scrolled = false } }
    var seen by remember { mutableIntStateOf(TabContent.toTop) }
    LaunchedEffect(TabContent.toTop) {
        if (TabContent.toTop != seen) {
            seen = TabContent.toTop
            toTop()
        }
    }
}

/**
 * Home's way of following the remote, as Google TV's own Home: a row it moves to comes up to a third of the way down,
 * but nothing moves for what is already in sight in the top part of the screen, such as Play under the picture.
 */
@OptIn(ExperimentalFoundationApi::class)
val HomeScroll = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float =
        if (offset >= 0 && offset + size <= containerSize * 0.8f) 0f else offset - containerSize * 0.3f
}

/** For a page that opens with its buttons at the top: scroll only as far as needed to show what has focus, rather
 *  than bringing it towards the middle as TV lists do. */
@OptIn(ExperimentalFoundationApi::class)
val ScrollWhenNeeded = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float {
        val trailing = offset + size
        return when {
            offset >= 0 && trailing <= containerSize -> 0f
            offset < 0 && trailing > containerSize -> 0f
            kotlin.math.abs(offset) < kotlin.math.abs(trailing - containerSize) -> offset
            else -> trailing - containerSize
        }
    }
}
