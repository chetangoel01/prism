package prism.tv

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player.Commands
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

/**
 * Keeps an audiobook playing once the person leaves Prism or the TV's screensaver starts, as Android asks of an app
 * that plays sound in the background: a media session around the player, which Media3 keeps in the foreground while it
 * plays. Google TV shows it as playing, and the remote's play, pause, rewind and fast-forward reach it from anywhere.
 * Only for a book: a movie or an episode stops when the person leaves (MainActivity.onStop).
 */
@OptIn(UnstableApi::class)
class BookService : MediaSessionService() {
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val exo = Player.exo ?: return stopSelf()
        // Choosing it in Google TV opens Prism, with Now Playing over it.
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(MainActivity.NOW_PLAYING, true),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        session = MediaSession.Builder(this, BookControls(exo)).setSessionActivity(open).build().also { addSession(it) }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onDestroy() {
        // The player is the app's (Player): only the session goes.
        session?.release()
        session = null
        super.onDestroy()
    }

    companion object {
        fun start(context: Context) {
            // Android refuses a start from the background (a remote's Play under the screensaver): Media3 itself keeps
            // the service going then.
            try {
                context.startService(Intent(context, BookService::class.java))
            } catch (_: IllegalStateException) {
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, BookService::class.java))
        }
    }
}

/**
 * Google TV's controls and the remote, as Now Playing's: rewind and fast-forward by the person's Skip Back and Skip
 * Forward, previous and next by chapter (never back to the book's start), and a seek or a speed through Player, which
 * keeps the sleep timer and the speed shown in step.
 */
private class BookControls(player: androidx.media3.common.Player) : ForwardingPlayer(player) {
    override fun getSeekBackIncrement(): Long = Preferences.skipBack * 1000L
    override fun getSeekForwardIncrement(): Long = Preferences.skipForward * 1000L
    override fun seekBack() = Player.skipBy(-Preferences.skipBack)
    override fun seekForward() = Player.skipBy(Preferences.skipForward)
    override fun seekToPrevious() = Player.previousChapter()
    override fun seekToPreviousMediaItem() = Player.previousChapter()
    override fun seekToNext() = Player.nextChapter()
    override fun seekToNextMediaItem() = Player.nextChapter()
    override fun seekTo(positionMs: Long) = Player.seekTo(positionMs / 1000.0)
    override fun seekTo(mediaItemIndex: Int, positionMs: Long) =
        Player.seekTo(if (positionMs == C.TIME_UNSET) 0.0 else positionMs / 1000.0)
    override fun seekToDefaultPosition() = Player.seekTo(0.0)
    override fun seekToDefaultPosition(mediaItemIndex: Int) = Player.seekTo(0.0)
    override fun setPlaybackSpeed(speed: Float) = Player.changeSpeed(speed)
    override fun setPlaybackParameters(playbackParameters: PlaybackParameters) = Player.changeSpeed(playbackParameters.speed)

    override fun isCommandAvailable(command: Int): Boolean =
        command in CHAPTERS || super.isCommandAvailable(command)

    override fun getAvailableCommands(): Commands = super.getAvailableCommands().buildUpon().addAll(*CHAPTERS.toIntArray()).build()

    companion object {
        private val CHAPTERS = listOf(COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
            COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
    }
}
