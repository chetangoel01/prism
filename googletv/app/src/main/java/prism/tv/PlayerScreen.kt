@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.activity.compose.BackHandler
import android.view.KeyEvent
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.focus.onFocusChanged
import androidx.annotation.OptIn as MediaOptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.focusProperties
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.delay
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.PlayerView
import androidx.tv.material3.Button
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text

/**
 * The player, over everything: Media3's own PlayerView with its controls for the remote (play, pause, seek, and the
 * audio and subtitle tracks under its settings), plus Skip Intro and Next Episode where the server marked them.
 */
@MediaOptIn(UnstableApi::class)
@Composable
fun PlayerScreen() {
    val skip = remember { FocusRequester() }
    val next = remember { FocusRequester() }
    val view = remember { mutableStateOf<PlayerView?>(null) }
    val playerFocus = remember { FocusRequester() }
    // Back hides the controls first, then leaves the player, as Google TV's own players do.
    BackHandler {
        val shown = view.value
        if (shown != null && shown.isControllerFullyVisible) shown.hideController() else Player.close()
    }
    DisposableEffect(Unit) {
        onDispose {
            PlayerKeys.view = null
            PlayerKeys.buttonHasFocus = false
        }
    }
    // Over everything; the remote stays with the player and its buttons until Back.
    Box(Modifier.fillMaxSize().background(Color.Black).focusProperties { onExit = { cancelFocusChange() } }.focusGroup()) {
        val exo = Player.exo
        if (exo != null && Player.playback != null) {
            AndroidView(
                factory = { context ->
                    PlayerView(context).apply {
                        useController = true
                        setShowSubtitleButton(true)
                        setShowNextButton(false)
                        setShowPreviousButton(false)
                        controllerShowTimeoutMs = 4000
                        keepScreenOn = true
                        player = exo
                        requestFocus()
                        view.value = this
                        PlayerKeys.view = this
                    }
                },
                update = { view -> if (view.player !== exo) view.player = exo },
                modifier = Modifier.fillMaxSize().focusRequester(playerFocus),
            )
            // The remote speaks to the player from the start, not to the card under it that started it.
            LaunchedEffect(Player.playback?.session) {
                delay(100)
                runCatching { playerFocus.requestFocus() }
                view.value?.let { it.requestFocus(); it.showController() }
            }
        }
        val playback = Player.playback
        if (playback == null) {
            Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                Text("Starting…", style = MaterialTheme.typography.titleMedium, color = Color.White)
            }
        }
        val segment = Player.skippable
        val upNext = Player.upNext
        Box(Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = 96.dp)) {
            when {
                segment != null -> Button(onClick = { Player.skip() },
                    modifier = Modifier.focusRequester(skip).onFocusChanged { PlayerKeys.buttonHasFocus = it.isFocused }) {
                    Text(if (segment.kind == "recap") "Skip Recap" else "Skip Intro")
                }
                upNext != null && playback?.next != null -> Button(onClick = { Player.playNext() },
                    modifier = Modifier.focusRequester(next).onFocusChanged { PlayerKeys.buttonHasFocus = it.isFocused }) {
                    val left = upNext.toInt()
                    Text(if (Preferences.playNextEpisode && left > 0) "Next Episode in $left" else "Next Episode")
                }
            }
        }
        LaunchedEffect(segment != null) { if (segment != null) runCatching { skip.requestFocus() } }
        LaunchedEffect(upNext != null) { if (upNext != null) runCatching { next.requestFocus() } }
        // Once Skip Intro or Next Episode goes, the remote speaks to the player again.
        LaunchedEffect(segment == null && upNext == null) {
            if (segment == null && upNext == null) {
                PlayerKeys.buttonHasFocus = false
                runCatching { playerFocus.requestFocus() }
                view.value?.requestFocus()
            }
        }
    }
}

/**
 * The remote's keys while the player is open, which MainActivity hands here before anything else, as Media3 asks of a
 * TV app: PlayerView brings its controls up for any key and passes it on to them, so the remote always reaches the
 * player, even once its controls hide and Compose's focus has nowhere inside it. Select on Skip Intro or Next Episode
 * presses that button; any other key leaves it for the player. Back is PlayerScreen's.
 */
@MediaOptIn(UnstableApi::class)
object PlayerKeys {
    var view: PlayerView? = null
    var buttonHasFocus = false

    fun dispatch(event: KeyEvent): Boolean {
        val view = view ?: return false
        if (!Player.onScreen || Player.isBook || event.keyCode == KeyEvent.KEYCODE_BACK) return false
        if (buttonHasFocus) {
            if (event.keyCode in SELECT) return false
            buttonHasFocus = false
            view.requestFocus()
        }
        return view.dispatchKeyEvent(event)
    }

    private val SELECT = setOf(KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER)
}
