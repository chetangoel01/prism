@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.os.SystemClock
import android.view.KeyEvent
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn as MediaOptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import androidx.tv.material3.ExperimentalTvMaterial3Api
import kotlinx.coroutines.delay

/**
 * The player, over everything: the picture in Media3's PlayerView, and Prism's own controls over it (PlayerControls),
 * in the app's look, sized to be read across a room. The title's picture shows while it starts; Skip Intro, a slower
 * stream and Up Next come up over the picture; Subtitles, Audio, Quality, Chapters and Episodes open over it.
 */
@MediaOptIn(UnstableApi::class)
@Composable
fun PlayerScreen() {
    val playFocus = remember { FocusRequester() }
    val timelineFocus = remember { FocusRequester() }
    val idle = remember { FocusRequester() }
    val playback = Player.playback
    val trouble = Player.trouble
    val shown = PlayerLibrary.shown(Player.what, Player.playing, playback)
    // Back closes a panel, then a move of the place, then the controls, then the player, as Google TV's own players do.
    BackHandler {
        when {
            Player.trouble != null -> Player.close()
            PlayerUi.panel != null -> PlayerUi.closePanel()
            PlayerUi.scrubTo != null -> PlayerUi.cancelScrub()
            PlayerUi.controls -> PlayerUi.hide()
            else -> Player.close()
        }
    }
    LaunchedEffect(Unit) { PlayerUi.reset() }
    LaunchedEffect(playback?.id) { PlayerUi.reset() }
    // Over everything; the remote stays with the player until Back.
    Box(Modifier.fillMaxSize().background(Color.Black).focusProperties { onExit = { cancelFocusChange() } }.focusGroup()) {
        val exo = Player.exo
        if (exo != null) {
            AndroidView(
                factory = { context ->
                    PlayerView(context).apply {
                        useController = false
                        isFocusable = false
                        setKeepContentOnPlayerReset(true)
                        setShutterBackgroundColor(android.graphics.Color.BLACK)
                        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                        subtitleView?.setFractionalTextSize(SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * 1.15f)
                        // Placed by the padding below instead: WebVTT's lines sit on the view's bottom edge whatever
                        // this fraction says.
                        subtitleView?.setBottomPaddingFraction(0f)
                        player = exo
                    }
                },
                update = { view ->
                    if (view.player !== exo) view.player = exo
                    // Awake while it plays or starts; paused, the TV's screensaver may come on.
                    view.keepScreenOn = Player.isPlaying || Player.isStarting
                    // Subtitles sit inside the TV's safe area, and move up out of the controls' way. Padding moves
                    // every line, WebVTT's too, which keep to the bottom edge of the space they're given.
                    view.subtitleView?.let { subtitles ->
                        val lifted = PlayerUi.controls || PlayerUi.panel == "episodes"
                        val bottom = (view.resources.displayMetrics.heightPixels * (if (lifted) 0.3f else 0.07f)).toInt()
                        if (subtitles.paddingBottom != bottom) subtitles.setPadding(0, 0, 0, bottom)
                    }
                },
                modifier = Modifier.fillMaxSize(),
            )
        }
        // Where focus rests while the controls are hidden: the remote's keys go to PlayerKeys first.
        Box(Modifier.size(1.dp).focusRequester(idle).focusable())

        val waited = rememberWaiting()
        if (playback != null && trouble == null && Player.pictureShown) {
            val switching = Player.switching
            when {
                switching != null -> Loading(switching, Modifier.align(Alignment.Center))
                waited > 1 -> Loading("Loading…", Modifier.align(Alignment.Center))
            }
            AnimatedVisibility(PlayerUi.controls || PlayerUi.scrubTo != null, enter = fadeIn(), exit = fadeOut()) {
                Controls(playback, scrubOnly = !PlayerUi.controls, playFocus, timelineFocus)
            }
            val upNext = Player.upNext
            val next = playback.next
            val offer = Player.lowerQuality().takeIf { waited > 6 }
            if (!PlayerUi.controls && PlayerUi.panel == null && PlayerUi.scrubTo == null) {
                val corner = Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = 48.dp)
                val skippable = Player.skippable
                when {
                    upNext != null && next != null -> UpNextCard(next, upNext, Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = 44.dp))
                    skippable != null -> {
                        val left = ((skippable.end - Player.time) / maxOf(skippable.end - skippable.start, 1.0)).toFloat()
                        ActionPill(PlayerIcons.skip, if (skippable.kind == "recap") "Skip Recap" else "Skip Intro", left, corner)
                    }
                    offer != null -> {
                        androidx.compose.foundation.layout.Row(corner, verticalAlignment = Alignment.CenterVertically) {
                            NoticeChip("The network is slow here.")
                            ActionPill(PlayerIcons.quality, "Play at ${offer / 1_000_000} Mbps", null, Modifier.padding(start = 12.dp))
                        }
                    }
                }
            }
            Player.notice?.let { NoticeChip(it, Modifier.align(Alignment.TopEnd).padding(end = 48.dp, top = 36.dp)) }
            when (val panel = PlayerUi.panel) {
                null -> {}
                "episodes" -> EpisodesShelf(playback, { PlayerUi.closePanel() }, Modifier.align(Alignment.BottomCenter))
                else -> PlayerPanel(panel, playback, { PlayerUi.closePanel() }, Modifier.align(Alignment.CenterEnd))
            }
        }
        AnimatedVisibility(trouble == null && (!Player.pictureShown || Preview.word("ask") == "starting"), enter = fadeIn(), exit = fadeOut()) {
            StartingScreen(shown)
        }
        if (trouble != null) TroubleScreen(trouble, shown, playback)
    }
    // Focus follows what shows: the controls' Play or timeline as they come up, the pill that opened a panel once it
    // closes, and the resting place once they hide.
    LaunchedEffect(PlayerUi.controls, PlayerUi.wantFocus, Player.pictureShown) {
        // While it starts, the remote stays in the player, not on the page under it.
        if (!Player.pictureShown) {
            if (Player.trouble == null) runCatching { idle.requestFocus() }
            return@LaunchedEffect
        }
        val want = PlayerUi.wantFocus
        if (PlayerUi.controls && want != null) {
            delay(50)
            runCatching { if (want == "timeline") timelineFocus.requestFocus() else playFocus.requestFocus() }
            PlayerUi.wantFocus = null
        } else if (!PlayerUi.controls && Player.upNext == null) {
            runCatching { idle.requestFocus() }
        }
    }
    LaunchedEffect(PlayerUi.panel) {
        if (PlayerUi.panel == null && PlayerUi.controls) {
            delay(50)
            runCatching { PlayerUi.panelFrom?.requestFocus() ?: playFocus.requestFocus() }
        }
    }
    LaunchedEffect(Player.upNext == null) {
        if (Player.upNext == null && !PlayerUi.controls) runCatching { idle.requestFocus() }
    }
    // The controls go five seconds after the remote was last used, while it plays and nothing is open over them.
    LaunchedEffect(PlayerUi.controls, PlayerUi.touched, Player.isPlaying, PlayerUi.panel, PlayerUi.scrubTo) {
        if (PlayerUi.controls && Player.isPlaying && PlayerUi.panel == null && PlayerUi.scrubTo == null) {
            delay(5000)
            PlayerUi.hide()
        }
    }
    // A preview's "ask:" words, for a picture of each state once the picture shows: "paused", "controls", a panel
    // ("subtitles", "audio", "quality", "chapters", "episodes") over a paused picture, or "trouble". "starting" keeps
    // the starting screen up.
    LaunchedEffect(Player.pictureShown) {
        if (!Player.pictureShown) return@LaunchedEffect
        when (val ask = Preview.word("ask")) {
            "paused" -> Player.pause()
            "controls" -> PlayerUi.show()
            "subtitles", "audio", "quality", "chapters", "episodes" -> {
                Player.pause()
                delay(300)
                PlayerUi.open(ask, null)
            }
            "trouble" -> Player.previewTrouble()
        }
    }
    // Paused, the controls stay up.
    LaunchedEffect(Player.isPlaying, Player.pictureShown) {
        if (!Player.isPlaying && Player.pictureShown && Player.playback != null && Player.trouble == null && !PlayerUi.controls) PlayerUi.show()
    }
}

/**
 * The remote's keys while a movie or an episode plays, which MainActivity hands here before anything else. With the
 * controls hidden: OK pauses and brings them up (or presses Skip Intro, or a slower stream, when one shows), Left and
 * Right move the place, Up and Down bring the controls up. With them up, keys move focus among them, except Left and
 * Right on the timeline, which move the place, and OK there, which plays from it. The media keys work anywhere. Back is
 * PlayerScreen's.
 */
object PlayerKeys {
    private val held = mutableSetOf<Int>()

    fun dispatch(event: KeyEvent): Boolean {
        if (!Player.onScreen || Player.isBook) return false
        val code = event.keyCode
        val down = event.action == KeyEvent.ACTION_DOWN
        if (!down) {
            if (!held.remove(code)) return false
            if (code in SIDE && !PlayerUi.controls) PlayerUi.letGo()
            if (code in MEDIA_SIDE) PlayerUi.letGo()
            return true
        }
        if (code == KeyEvent.KEYCODE_BACK) return false
        val ready = Player.playback != null && Player.trouble == null && Player.pictureShown
        // The media keys, wherever focus is.
        when (code) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK -> {
                if (event.repeatCount == 0 && ready) {
                    val pausing = Player.isPlaying
                    Player.togglePlay()
                    if (pausing) PlayerUi.show()
                }
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PLAY -> { if (ready) Player.resume(); return true }
            KeyEvent.KEYCODE_MEDIA_PAUSE -> { if (ready) { Player.pause(); PlayerUi.show() }; return true }
            KeyEvent.KEYCODE_MEDIA_STOP -> { Player.close(); return true }
            KeyEvent.KEYCODE_MEDIA_NEXT -> { if (event.repeatCount == 0 && Player.playback?.next != null) Player.playNext(); return true }
            in MEDIA_SIDE -> {
                if (ready) {
                    held.add(code)
                    PlayerUi.nudge(code == KeyEvent.KEYCODE_MEDIA_FAST_FORWARD, event)
                }
                return true
            }
        }
        if (!ready || PlayerUi.panel != null) return false
        PlayerUi.touch()
        if (!PlayerUi.controls) {
            if (Player.upNext != null && Player.playback?.next != null) return false
            when (code) {
                in SELECT -> {
                    held.add(code)
                    if (event.repeatCount > 0) return true
                    val offer = Player.lowerQuality()
                        .takeIf { Player.waitingSince != 0L && SystemClock.uptimeMillis() - Player.waitingSince > 6000 }
                    when {
                        PlayerUi.scrubTo != null -> PlayerUi.go()
                        Player.skippable != null -> Player.skip()
                        offer != null -> Player.chooseQuality(offer)
                        // Paused with the controls put away by Back, OK plays on.
                        !Player.isPlaying -> Player.resume()
                        else -> {
                            Player.pause()
                            PlayerUi.show("play")
                        }
                    }
                    return true
                }
                in SIDE -> {
                    held.add(code)
                    PlayerUi.nudge(code == KeyEvent.KEYCODE_DPAD_RIGHT, event)
                    return true
                }
                KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN -> {
                    held.add(code)
                    if (event.repeatCount == 0) PlayerUi.show(if (code == KeyEvent.KEYCODE_DPAD_UP) "timeline" else "play")
                    return true
                }
            }
            return false
        }
        if (PlayerUi.timelineFocused) {
            when (code) {
                in SIDE -> {
                    held.add(code)
                    PlayerUi.nudge(code == KeyEvent.KEYCODE_DPAD_RIGHT, event)
                    return true
                }
                in SELECT -> {
                    held.add(code)
                    if (event.repeatCount > 0) return true
                    if (PlayerUi.scrubTo != null) {
                        PlayerUi.go()
                        Player.resume()
                    } else Player.togglePlay()
                    return true
                }
            }
        }
        return false
    }

    private val SELECT = setOf(KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER)
    private val SIDE = setOf(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT)
    private val MEDIA_SIDE = setOf(KeyEvent.KEYCODE_MEDIA_REWIND, KeyEvent.KEYCODE_MEDIA_FAST_FORWARD)
}
