package prism.tv

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player as Media3Player
import androidx.media3.exoplayer.ExoPlayer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * What plays, in Media3's player, as the iPhone's Player: the server picks the stream (`play`), the place is told back
 * to it (`played`) every minute, on pause and at the end, Skip Intro shows over an intro or a recap, and Next Episode
 * once the credits start, counting down when Play Next Episode is on.
 */
object Player {
    /** How long Up Next counts down before the next episode plays. */
    private const val COUNTDOWN = 15.0

    private lateinit var context: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var watcher: Job? = null

    var exo: ExoPlayer? by mutableStateOf(null)
        private set
    var playback by mutableStateOf<Playback?>(null)
        private set
    /** Waiting for the server's answer: the player shows, with its spinner. */
    var isStarting by mutableStateOf(false)
        private set
    var failure by mutableStateOf<String?>(null)
    /** The intro or recap playing now, for Skip Intro. */
    var skippable by mutableStateOf<Playback.Segment?>(null)
        private set
    /** Seconds until the next episode plays (0 when it waits for the person), once the credits start. */
    var upNext by mutableStateOf<Double?>(null)
        private set
    val isOpen: Boolean get() = isStarting || playback != null

    /** A preview's place to start at, as "at:60". */
    private var previewAt: Double? = null

    fun start(context: Context) {
        this.context = context.applicationContext
    }

    /** Runs `work` past the screen that asked for it (Connect's Cancel tells the server after its screen has gone). */
    fun later(work: suspend () -> Unit) {
        scope.launch { runCatching { work() } }
    }

    /** Counts plays and closes: an answer to an older play, or to one closed while it started, is dropped. */
    private var generation = 0

    fun play(what: String, id: String, fromStart: Boolean = false) {
        val mine = ++generation
        scope.launch { begin(mine, what, id, fromStart) }
    }

    private suspend fun begin(mine: Int, what: String, id: String, fromStart: Boolean) {
        report(done = true)
        watcher?.cancel()
        exo?.stop()
        isStarting = true
        playback = null
        failure = null
        skippable = null
        upNext = null
        val reply = try {
            FrontDoor.call("play", mapOf(
                "what" to what, "id" to (if (what == "movie") id.toIntOrNull() ?: 0 else id), "device" to (Connection.pairing?.name ?: "TV"),
                "fromStart" to fromStart, "maxBitrate" to Preferences.quality, "burn" to -1, "audio" to -1), timeoutSeconds = 60) as? JSONObject
        } catch (error: Failure) {
            if (mine != generation) return
            isStarting = false
            failure = error.message
            return
        }
        if (mine != generation) {
            // Closed, or another title asked for, while this one started: the server hears it ended where it was.
            reply?.let { Playback.from(it) }?.let { abandoned(it) }
            return
        }
        val playback = reply?.let { Playback.from(it) } ?: run { isStarting = false; failure = "${Connection.serverName} could not play that."; return }
        val player = exo ?: ExoPlayer.Builder(context).build().also { made ->
            made.addListener(object : Media3Player.Listener {
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (!isPlaying && made.playbackState == Media3Player.STATE_READY) report(done = false)
                }
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Media3Player.STATE_ENDED) ended()
                }
                override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
                    // The player closes, so the tabs show why rather than a black screen.
                    close()
                    failure = "This didn’t play: ${error.errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' ')}."
                }
            })
            exo = made
        }
        val address = playback.master ?: playback.url
        val item = MediaItem.Builder().setUri(address)
            .apply { if (address.contains(".m3u8")) setMimeType(MimeTypes.APPLICATION_M3U8) }
            .setMediaMetadata(MediaMetadata.Builder().setTitle(playback.title).setSubtitle(playback.subtitle).build())
            .build()
        val at = previewAt ?: if (fromStart) 0.0 else playback.position
        previewAt = null
        player.setMediaItem(item, (at * 1000).toLong())
        player.prepare()
        player.playWhenReady = true
        this.playback = playback
        isStarting = false
        watch(playback)
    }

    /** Skip Intro and Up Next follow the picture; the server hears the place every minute. */
    private fun watch(playback: Playback) {
        watcher = scope.launch {
            var reported = System.currentTimeMillis()
            while (isActive) {
                delay(500)
                val player = exo ?: break
                val time = player.currentPosition / 1000.0
                val length = player.duration.takeIf { it > 0 }?.div(1000.0) ?: playback.duration
                val segment = playback.segments.firstOrNull { it.kind != "credits" && time >= it.start && time < it.end - 1 }
                if (segment != null && Preferences.skipIntros && skippable == null) {
                    player.seekTo((segment.end * 1000).toLong())
                } else if (segment != skippable) {
                    skippable = segment
                }
                if (playback.next != null && length > 0) {
                    val shows = playback.credits?.start ?: (length - COUNTDOWN)
                    val plays = minOf(shows + COUNTDOWN, length)
                    if (Preferences.playNextEpisode && time >= plays) {
                        playNext()
                        break
                    }
                    upNext = when {
                        time < shows -> null
                        !Preferences.playNextEpisode -> 0.0
                        else -> kotlin.math.ceil(plays - time)
                    }
                }
                if (System.currentTimeMillis() - reported > 60_000 && player.isPlaying) {
                    reported = System.currentTimeMillis()
                    report(done = false)
                }
            }
        }
    }

    fun skip() {
        val segment = skippable ?: return
        exo?.seekTo((segment.end * 1000).toLong())
        skippable = null
    }

    fun playNext() {
        val next = playback?.next ?: return
        upNext = null
        play("episode", next.id, fromStart = true)
    }

    private fun ended() {
        if (playback?.next != null && Preferences.playNextEpisode) playNext() else close()
    }

    /** Closes the player, which ends what plays; the server hears where the person stopped. */
    fun close() {
        if (!isOpen) return
        generation++
        report(done = true)
        watcher?.cancel()
        exo?.stop()
        exo?.clearMediaItems()
        playback = null
        isStarting = false
        skippable = null
        upNext = null
        scope.launch { if (Connection.pairing != null) { Store.loadLibrary(); Store.loadContinueWatching() } }
    }

    private fun report(done: Boolean) {
        val playback = playback ?: return
        val player = exo ?: return
        val position = (player.currentPosition / 1000.0).coerceIn(0.0, 1_000_000.0)
        val fields = mapOf(
            "what" to playback.what, "id" to playback.id, "session" to playback.session, "source" to playback.source,
            "position" to position, "listened" to 0, "paused" to !player.isPlaying, "done" to done,
            "device" to (Connection.pairing?.name ?: "TV"))
        scope.launch { runCatching { FrontDoor.call("played", fields, timeoutSeconds = if (done) 10 else 25) } }
    }

    private fun abandoned(playback: Playback) {
        val fields = mapOf(
            "what" to playback.what, "id" to playback.id, "session" to playback.session, "source" to playback.source,
            "position" to playback.position, "listened" to 0, "paused" to true, "done" to true,
            "device" to (Connection.pairing?.name ?: "TV"))
        scope.launch { runCatching { FrontDoor.call("played", fields, timeoutSeconds = 10) } }
    }

    /** A preview's "at:60" starts the next play there. */
    fun startPreviewAt(seconds: Double?) {
        previewAt = seconds
    }
}
