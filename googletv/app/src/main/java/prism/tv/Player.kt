package prism.tv

import android.content.Context
import android.hardware.display.DisplayManager
import android.net.Uri
import android.util.Log
import android.view.Display
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player as Media3Player
import androidx.media3.common.Timeline
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.trackselection.AdaptiveTrackSelection
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.trackselection.ExoTrackSelection
import androidx.media3.exoplayer.trackselection.FixedTrackSelection
import androidx.media3.exoplayer.upstream.BandwidthMeter
import androidx.media3.session.MediaSession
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
 * to it (`played`) every minute, on pause and at the end, Skip Intro shows over an intro or a recap, and Up Next
 * once the credits start, counting down when Play Next Episode is on. A movie or an episode starts in the audio and
 * with the subtitles the person's rules ask for (Settings, or what they picked in its show), and another language,
 * picture subtitles or another quality is a new stream from the same place. A stream that breaks is asked for again,
 * twice, before the player says what went wrong. An audiobook plays as speech at the person's speed, with its chapters
 * and a sleep timer, and goes on when the person leaves Now Playing or the app (BookService).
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
    /** What went wrong underneath a failure to play, under it in smaller words: the player's own code says too little. */
    var failureDetail by mutableStateOf<String?>(null)
    /** The intro or recap playing now, for Skip Intro. */
    var skippable by mutableStateOf<Playback.Segment?>(null)
        private set
    /** Seconds until the next episode plays (0 when it waits for the person), once the credits start. */
    var upNext by mutableStateOf<Double?>(null)
        private set
    /** Watch Credits: no Up Next for this episode; the next plays at its end, as Play Next Episode says. */
    var creditsWatched by mutableStateOf(false)
        private set
    val isOpen: Boolean get() = isStarting || playback != null || trouble != null

    /** The picture of this title has come (its first frame), so the starting screen gives way to it. */
    var pictureShown by mutableStateOf(false)
        private set
    /** Since when (uptime ms) it has waited for the stream while meaning to play, after its picture came; 0 if not. */
    var waitingSince by mutableLongStateOf(0L)
        private set
    /** Where it starts, for the starting screen. */
    var startsAt by mutableDoubleStateOf(0.0)
        private set
    /** How far the stream has loaded, for the timeline. */
    var loaded by mutableDoubleStateOf(0.0)
        private set
    /** What the player says while a new stream comes for another language, subtitles or quality. */
    var switching by mutableStateOf<String?>(null)
        private set
    /** A word for a few seconds: "Skipped the intro". */
    var notice by mutableStateOf<String?>(null)
        private set
    private var noticeJob: Job? = null

    /** Why a movie or an episode isn't playing, said in the player with Try Again; `at` is where it stopped. */
    data class Trouble(val words: String, val detail: String?, val at: Double)
    var trouble by mutableStateOf<Trouble?>(null)
        private set
    private var retries = 0
    private var steadySince = 0L

    /** The audio streaming and the picture subtitles burned in, by Jellyfin's numbers (-1: the server's pick, none). */
    var audioChoice by mutableIntStateOf(-1)
        private set
    var burn by mutableIntStateOf(-1)
        private set
    /** The quality asked for while the player is open: Settings' at first, then what the person picks in the player. */
    var cap by mutableIntStateOf(-1)
        private set
    /** The subtitles showing: text ones Media3 draws, picture ones burned in; none for Off. */
    var subtitles by mutableStateOf<Playback.Subtitles?>(null)
        private set
    /** Whether the person picked subtitles for this title, so a change of audio leaves them. */
    private var subtitlesPicked = false
    /** "Hey Google, pause", and Google TV's own controls, for a movie or an episode. */
    private var videoSession: MediaSession? = null

    /** What is loaded: "movie", "episode" or "book", and its ID; nothing once closed. */
    var what by mutableStateOf<String?>(null)
        private set
    var playing by mutableStateOf<String?>(null)
        private set
    val isBook: Boolean get() = what == "book"
    /** A book's Now Playing over the tabs; Back leaves it playing under them. */
    var shown by mutableStateOf(true)
        private set
    /** Whether the player or Now Playing is over everything, and has the remote. */
    val onScreen: Boolean get() = isOpen && (!isBook || shown)

    /** Where it is and how long it is, for Now Playing, every half second. */
    var time by mutableDoubleStateOf(0.0)
        private set
    var length by mutableDoubleStateOf(0.0)
        private set
    /** Playing, or meaning to as soon as it has loaded: what Pause pauses. */
    var isPlaying by mutableStateOf(false)
        private set
    /** A book's speed, as the person's other devices play books. */
    var speed by mutableFloatStateOf(1f)
        private set
    /** The book's cover, as the library has it, for Now Playing and what Google TV shows of it. */
    var picture by mutableStateOf<String?>(null)
        private set

    /** A sleep timer: so many minutes, or the end of the chapter playing when it was set. */
    sealed interface Sleep {
        data class Minutes(val minutes: Int) : Sleep
        data object ChapterEnd : Sleep
    }
    var sleep by mutableStateOf<Sleep?>(null)
        private set
    /** Seconds of listening left on a timer of minutes. */
    var sleepLeft by mutableDoubleStateOf(0.0)
        private set
    private var sleepChapter = 0
    /** Seconds heard since the server last heard where the person is, which Audiobookshelf counts as listening time. */
    private var listened = 0.0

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

    /** Whether the title playing was asked for from its start (Start Over, the next episode), not where it was left. */
    var fromStart by mutableStateOf(false)
        private set

    /** Counts new streams asked for while a title plays: only the latest one's answer is used. */
    private var restreams = 0
    /** What the latest new stream asks for, so the next one builds on it before its answer comes. */
    private var wantedAudio = -1
    private var wantedBurn = -1
    private var wantedCap = -1

    /** Plays a title or a book: where the person left it, from its start, or from `at` seconds (a book's chapter).
     *  `picture` is a book's cover, as the library has it. */
    fun play(what: String, id: String, fromStart: Boolean = false, at: Double? = null, picture: String? = null) {
        // A title from the tabs starts at Settings' quality; the next episode, or another picked in the player, keeps
        // what the person picked there.
        if (!isOpen || what == "book" || this.what == "book") cap = Preferences.quality
        val mine = ++generation
        this.fromStart = fromStart
        // Shown at once: Now Playing or the player, waiting for the server's answer.
        this.what = what
        playing = id
        shown = true
        this.picture = picture
        scope.launch { begin(mine, what, id, fromStart, at) }
    }

    private suspend fun begin(mine: Int, what: String, id: String, fromStart: Boolean, at: Double?) {
        report(done = true)
        watcher?.cancel()
        exo?.stop()
        if (what != "book") BookService.stop(context)
        isStarting = true
        playback = null
        failure = null
        failureDetail = null
        trouble = null
        skippable = null
        upNext = null
        creditsWatched = false
        pictureShown = false
        waitingSince = 0L
        switching = null
        subtitles = null
        subtitlesPicked = false
        audioChoice = -1
        burn = -1
        wantedAudio = -1
        wantedBurn = -1
        wantedCap = cap
        retries = 0
        setSleepTimer(null)
        time = previewAt ?: at ?: 0.0
        startsAt = time
        length = 0.0
        loaded = 0.0
        if (what == "book") releaseVideoSession()
        val reply = try {
            ask(what, id, fromStart, cap, -1, -1)
        } catch (error: Failure) {
            if (mine != generation) return
            if (what == "book") failed(error.message) else stopped(error.message ?: "${Connection.serverName} didn’t answer.", null, at ?: 0.0)
            return
        }
        if (mine != generation) {
            // Closed, or another title asked for, while this one started: the server hears it ended where it was.
            reply?.let { Playback.from(it) }?.let { abandoned(it) }
            return
        }
        val playback = reply?.let { Playback.from(it) } ?: run {
            if (what == "book") failed("${Connection.serverName} could not play that.")
            else stopped("${Connection.serverName} could not play that.", null, at ?: 0.0)
            return
        }
        val player = exo ?: newPlayer().also { made ->
            made.addListener(object : Media3Player.Listener {
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (!isPlaying && made.playbackState == Media3Player.STATE_READY) report(done = false)
                }
                override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                    isPlaying = playWhenReady
                    // A book playing again keeps going outside the app, though Android may have stopped its service
                    // while it was paused.
                    if (playWhenReady) keepGoing()
                }
                override fun onPlaybackStateChanged(state: Int) {
                    when (state) {
                        Media3Player.STATE_ENDED -> ended()
                        Media3Player.STATE_BUFFERING ->
                            if (pictureShown && waitingSince == 0L) waitingSince = android.os.SystemClock.uptimeMillis()
                        Media3Player.STATE_READY -> {
                            waitingSince = 0L
                            switching = null
                        }
                    }
                }
                override fun onRenderedFirstFrame() {
                    pictureShown = true
                    switching = null
                }
                override fun onTracksChanged(tracks: Tracks) {
                    showTextSubtitles()
                }
                override fun onPlayerError(error: PlaybackException) {
                    // The cause underneath, which the code name alone hides ("io unspecified"): in the log, whole, and
                    // under the notice, so it can be read off the screen of a TV no computer reaches.
                    Log.e(TAG, "${what ?: "Something"} $playing didn't play: ${error.errorCodeName}", error)
                    val cause = generateSequence(error.cause) { it.cause }.lastOrNull()
                    val detail = listOfNotNull(error.errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' '),
                        cause?.let { listOfNotNull(it.javaClass.simpleName, it.message).joinToString(": ") }).joinToString(" · ").take(200)
                    if (isBook) {
                        // The player closes, so the tabs show why rather than a black screen.
                        close()
                        failure = "This didn’t play: ${error.errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' ')}."
                        failureDetail = cause?.let { listOfNotNull(it.javaClass.simpleName, it.message).joinToString(": ").take(200) }
                    } else {
                        broke(error, detail)
                    }
                }
            })
            exo = made
        }
        val book = playback.isBook
        val item = mediaItem(playback)
        // A book is speech: other sound gives way to it, and it pauses for another app's, as a movie does too.
        player.setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
            .setContentType(if (book) C.AUDIO_CONTENT_TYPE_SPEECH else C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
        speed = if (book) Preferences.bookSpeed else 1f
        player.setPlaybackSpeed(speed)
        player.volume = 1f
        val start = previewAt ?: at ?: if (fromStart) 0.0 else playback.position
        previewAt = null
        player.setMediaItem(item, (start * 1000).toLong())
        player.prepare()
        player.playWhenReady = true
        isPlaying = true
        this.playback = playback
        audioChoice = playback.audioIndex ?: -1
        wantedAudio = audioChoice
        time = start
        startsAt = start
        length = playback.duration
        listened = 0.0
        isStarting = false
        // Keeps a book going once the person leaves the app or the screensaver starts.
        if (book) BookService.start(context) else {
            if (videoSession == null) videoSession = runCatching { MediaSession.Builder(context, VideoControls(player)).setId("video").build() }.getOrNull()
            // The audio and the subtitles the person's rules ask for, in this title.
            scope.launch { startingTracks(mine, playback) }
        }
        watch(playback)
    }

    /** The server's `play`: a stream of a title from where the person left it or its start, under a cap, with these
     *  picture subtitles burned in and this audio (-1 for none and for the server's pick). */
    private suspend fun ask(what: String, id: String, fromStart: Boolean, cap: Int, burn: Int, audio: Int): JSONObject? =
        FrontDoor.call("play", mapOf(
            "what" to what, "id" to (if (what == "movie") id.toIntOrNull() ?: 0 else id), "device" to (Connection.pairing?.name ?: "TV"),
            "fromStart" to fromStart, "maxBitrate" to cap, "burn" to burn, "audio" to audio), timeoutSeconds = 60) as? JSONObject

    /** What Media3 plays of a reply, with what Google TV shows of it. */
    private fun mediaItem(playback: Playback): MediaItem {
        val book = playback.isBook
        val address = playback.master ?: playback.url
        // What Google TV shows of a book playing, with its cover: from its site, or the server's copy as it is.
        val cover = picture ?: playback.picture
        val about = MediaMetadata.Builder().setTitle(playback.title).setSubtitle(playback.subtitle)
            .apply {
                if (book) {
                    setArtist(playback.subtitle)
                    pictureUrl(cover)?.let { setArtworkUri(Uri.parse(it)) }
                        // Small enough to go between apps.
                        ?: Books.coverData(cover)?.takeIf { it.size <= 512_000 }?.let { setArtworkData(it, MediaMetadata.PICTURE_TYPE_FRONT_COVER) }
                } else {
                    setDisplayTitle(playback.title)
                }
            }
            .build()
        return MediaItem.Builder().setUri(address)
            .apply { if (address.contains(".m3u8")) setMimeType(MimeTypes.APPLICATION_M3U8) else if (book) playback.mime?.let { setMimeType(it) } }
            .setMediaMetadata(about)
            .build()
    }

    /**
     * A new stream of what plays, from `at`: in another audio, with other picture subtitles burned in, or under another
     * cap. The picture stays as it was, with `saying` over it, until the new one comes; the old stream's session is told
     * it ended. False if the server refused, and then the old stream plays on.
     */
    private suspend fun restream(saying: String?, at: Double = currentTime(), audio: Int = wantedAudio, burn: Int = wantedBurn,
                                 cap: Int = wantedCap): Boolean? {
        val what = what?.takeIf { it != "book" } ?: return false
        val id = playing ?: return false
        val mine = generation
        val ticket = ++restreams
        wantedAudio = audio
        wantedBurn = burn
        wantedCap = cap
        switching = saying
        val reply = try {
            ask(what, id, false, cap, burn, audio)
        } catch (error: Failure) {
            if (mine != generation || ticket != restreams) return null
            switching = null
            unwant()
            Log.w(TAG, "A new stream of $what $id was refused: ${error.message}")
            lastRefusal = error.message
            return false
        }
        if (mine != generation || ticket != restreams) {
            reply?.let { Playback.from(it) }?.let { abandoned(it) }
            return null
        }
        val next = reply?.let { Playback.from(it) }
        val player = exo
        if (next == null || player == null) {
            switching = null
            unwant()
            return false
        }
        val keepPlaying = player.playWhenReady || trouble != null || player.playbackState == Media3Player.STATE_IDLE
        report(done = true)
        watcher?.cancel()
        this.playback = next
        this.audioChoice = next.audioIndex ?: audio
        this.burn = burn
        this.cap = cap
        unwant()
        trouble = null
        player.setMediaItem(mediaItem(next), (at * 1000).toLong())
        player.prepare()
        player.playWhenReady = keepPlaying
        time = at
        length = next.duration
        watch(next)
        return true
    }

    /** Nothing more asked for than what plays. */
    private fun unwant() {
        wantedAudio = audioChoice
        wantedBurn = burn
        wantedCap = cap
    }

    /** What the server said when it last refused a new stream. */
    private var lastRefusal: String? = null

    private fun currentTime(): Double = exo?.currentPosition?.div(1000.0) ?: time

    /** A movie or an episode stopped playing, or never started: said in the player, which stays open. */
    private fun stopped(words: String, detail: String?, at: Double) {
        isStarting = false
        switching = null
        waitingSince = 0L
        exo?.playWhenReady = false
        trouble = Trouble(words, detail, at)
    }

    /** A stream broke: asked for again from where it was, twice, then said. */
    private fun broke(error: PlaybackException, detail: String) {
        val at = currentTime()
        val words = when (error.errorCode) {
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
            PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS, PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
            PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND, PlaybackException.ERROR_CODE_TIMEOUT ->
                "${Connection.serverName} stopped sending the stream."
            in 3000..3999, in 4000..4999 -> "This TV couldn’t play the stream ${Connection.serverName} sent."
            else -> "Something went wrong while this played."
        }
        if (retries < 2 && playback != null) {
            retries++
            val mine = generation
            scope.launch {
                delay(1500L * retries)
                if (mine != generation) return@launch
                if (restream("Trying again…", at) == false) stopped(words + (if (retries >= 2) " Prism tried again twice." else ""), lastRefusal ?: detail, at)
            }
        } else {
            stopped("$words Prism tried again twice by itself.", detail, at)
        }
    }

    /** A preview's "ask:trouble": the screen a stream that stopped coming leaves, for its picture. */
    fun previewTrouble() = stopped("${Connection.serverName} stopped sending the stream. Prism tried again twice by itself.",
        "io network connection timeout · SocketException: Socket closed", currentTime())

    /** Try Again: the same stream asked for again from where it stopped, or under `cap`. */
    fun tryAgain(cap: Int = this.cap) {
        val stopped = trouble ?: return
        retries = 0
        if (playback == null) {
            val what = what ?: return
            val id = playing ?: return
            // Still open with the trouble shown, so play() keeps this cap; it starts as it was asked to.
            this.cap = cap
            play(what, id, fromStart = fromStart && stopped.at <= 0, at = stopped.at.takeIf { it > 0 })
            return
        }
        trouble = null
        scope.launch {
            if (restream("Trying again…", stopped.at, cap = cap) == false) trouble = stopped.copy(detail = lastRefusal ?: stopped.detail)
        }
    }

    /** A step down from what streams now, for a slow network: 20, 8 or 3 Mbps; none below 3. */
    fun lowerQuality(): Int? {
        val now = cap.takeIf { it > 0 } ?: playback?.bitrate?.takeIf { it > 0 } ?: playback?.cap?.takeIf { it > 0 } ?: Int.MAX_VALUE
        return listOf(20_000_000, 8_000_000, 3_000_000).firstOrNull { it < now * 0.9 }
    }

    /** Streams at this quality instead, from where it is. Kept while the player is open, not in Settings. */
    fun chooseQuality(quality: Int) {
        if (quality == wantedCap && trouble == null) return
        scope.launch {
            val name = Preferences.qualities.firstOrNull { it.first == quality }?.second ?: "${quality / 1_000_000} Mbps"
            if (restream("Switching to $name…", cap = quality) == false) say(lastRefusal ?: "That quality didn’t load.")
        }
    }

    /** Streams this audio instead, from where it is, and keeps its language for the show. Subtitles the person hasn't
     *  picked follow it, as Settings has them. */
    fun chooseAudio(audio: Playback.Audio, remembering: Boolean = true) {
        val playback = playback ?: return
        if (audio.index == wantedAudio) return
        scope.launch {
            if (remembering && audio.language.isNotEmpty()) playback.show?.let { Preferences.remember(it, audio = audio.language) }
            when (restream("Switching to ${TrackRules.audioName(audio, playback)}…", audio = audio.index)) {
                false -> { say(lastRefusal ?: "This audio didn’t load."); return@launch }
                null -> return@launch
                true -> {}
            }
            val now = this@Player.playback ?: return@launch
            val remembered = now.show?.let { Preferences.tracks[it]?.subtitles }.orEmpty()
            if (remembering && !subtitlesPicked && remembered.isEmpty()) show(TrackRules.automaticSubtitles(now))
        }
    }

    /** The subtitles the person picked, or Off, kept for the show ("off" for none). */
    fun chooseSubtitles(subtitles: Playback.Subtitles?) {
        subtitlesPicked = true
        val show = playback?.show
        scope.launch {
            if (show != null && subtitles?.language != "") Preferences.remember(show, subtitles = subtitles?.language ?: "off")
            show(subtitles)
        }
    }

    /** Shows these subtitles, or none: text ones by Media3, picture ones burned into a stream of their own. */
    private suspend fun show(subtitles: Playback.Subtitles?) {
        val before = this.subtitles
        this.subtitles = subtitles
        val wanted = if (subtitles?.burnIn == true) subtitles.index else -1
        if (wanted != wantedBurn) {
            val saying = if (wanted >= 0) "Adding ${subtitles!!.title} subtitles…" else "Taking the subtitles off the picture…"
            when (restream(saying, burn = wanted)) {
                // The stream is as it was, and so are the subtitles on it.
                false -> { this.subtitles = before; say(lastRefusal ?: "These subtitles didn’t load."); return }
                null -> return
                true -> {}
            }
        }
        showTextSubtitles()
    }

    /** The text subtitles chosen, among the stream's, or none drawn. */
    private fun showTextSubtitles() {
        val player = exo ?: return
        val playback = playback?.takeIf { !it.isBook } ?: return
        val wanted = subtitles?.takeIf { !it.burnIn }
        val builder = player.trackSelectionParameters.buildUpon().clearOverridesOfType(C.TRACK_TYPE_TEXT)
        if (wanted == null) {
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
        } else {
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            val group = TrackRules.textGroup(wanted, playback, player.currentTracks)
            if (group != null) builder.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, 0))
            else builder.setPreferredTextLanguage(wanted.language.ifEmpty { null })
        }
        val parameters = builder.build()
        if (parameters != player.trackSelectionParameters) player.trackSelectionParameters = parameters
    }

    /** A title's first audio and subtitles: those last picked in its show, else as Settings has them. Neither is kept. */
    private suspend fun startingTracks(mine: Int, playback: Playback) {
        val picks = playback.show?.let { Preferences.tracks[it] } ?: Preferences.Picks()
        val wanted = picks.audio ?: Preferences.audioLanguage.takeIf { it != "original" }
        if (wanted != null && !TrackRules.sameLanguage(playback.playingAudio?.language.orEmpty(), wanted)) {
            playback.audio.firstOrNull { TrackRules.sameLanguage(it.language, wanted) }?.let { match ->
                restream("Switching to ${TrackRules.audioName(match, playback)}…", audio = match.index)
            }
        }
        val now = this.playback ?: return
        if (mine != generation || subtitlesPicked) return
        val words = picks.subtitles.orEmpty()
        show(when {
            words.isEmpty() -> TrackRules.automaticSubtitles(now)
            words == "off" -> null
            else -> TrackRules.best(now.subtitles.filter { TrackRules.sameLanguage(it.language, words) })
        })
    }

    /** A word over the picture for a few seconds. */
    fun say(words: String) {
        notice = words
        noticeJob?.cancel()
        noticeJob = scope.launch { delay(4000); notice = null }
    }

    private fun releaseVideoSession() {
        videoSession?.release()
        videoSession = null
    }

    /** Nothing plays: what was playing before stopped, and Google TV no longer shows it. */
    private fun failed(why: String?) {
        isStarting = false
        failure = why
        failureDetail = null
        what = null
        playing = null
        exo?.run { playWhenReady = false; clearMediaItems() }
        BookService.stop(context)
    }

    /** A book playing goes on once the person leaves the app: its service, started again if Android stopped it. */
    fun keepGoing() {
        if (isBook && playback != null) BookService.start(context)
    }

    /** Skip Intro and Up Next follow the picture; the server hears the place every minute. */
    private fun watch(playback: Playback) {
        watcher = scope.launch {
            var reported = System.currentTimeMillis()
            var ticked = System.currentTimeMillis()
            while (isActive) {
                delay(500)
                val player = exo ?: break
                val time = player.currentPosition / 1000.0
                val length = player.duration.takeIf { it > 0 }?.div(1000.0) ?: playback.duration
                this@Player.time = time
                this@Player.length = length
                loaded = player.bufferedPosition / 1000.0
                // Playing again for a while: a later break gets its tries again.
                if (player.isPlaying) {
                    if (steadySince == 0L) steadySince = System.currentTimeMillis()
                    else if (System.currentTimeMillis() - steadySince > 30_000) retries = 0
                } else steadySince = 0L
                val now = System.currentTimeMillis()
                val heard = if (player.isPlaying) minOf((now - ticked) / 1000.0, 1.0) else 0.0
                ticked = now
                if (playback.isBook) {
                    listened += heard
                    sleepFollows(player, playback, time, length, heard)
                }
                val segment = playback.segments.firstOrNull { it.kind != "credits" && time >= it.start && time < it.end - 1 }
                if (segment != null && Preferences.skipIntros && skippable == null) {
                    player.seekTo((segment.end * 1000).toLong())
                    say(if (segment.kind == "recap") "Skipped the recap" else "Skipped the intro")
                } else if (segment != skippable) {
                    skippable = segment
                }
                if (playback.next != null && length > 0) {
                    val shows = playback.credits?.start ?: (length - COUNTDOWN)
                    val plays = minOf(shows + COUNTDOWN, length)
                    // Back before the credits, Up Next comes again when they do.
                    if (creditsWatched && time < shows - 1) creditsWatched = false
                    if (Preferences.playNextEpisode && !creditsWatched && time >= plays) {
                        playNext()
                        break
                    }
                    upNext = when {
                        creditsWatched -> null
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

    /** A sleep timer runs down while the book plays, fading over its last ten seconds, then pauses it. */
    private fun sleepFollows(player: ExoPlayer, playback: Playback, time: Double, length: Double, heard: Double) {
        when (val timer = sleep) {
            null -> return
            is Sleep.Minutes -> {
                sleepLeft -= heard
                player.volume = (sleepLeft / 10).toFloat().coerceIn(0f, 1f)
            }
            Sleep.ChapterEnd -> {
                val end = playback.chapterEnd(sleepChapter, length)
                player.volume = ((end - time) / 10 / speed).toFloat().coerceIn(0f, 1f)
                sleepLeft = if (playback.chapterAt(time) > sleepChapter || time >= end - 0.3) 0.0 else end - time
            }
        }
        if (sleepLeft <= 0) {
            player.pause()
            setSleepTimer(null)
        }
    }

    /** Sets the sleep timer, or turns it off, its sound back up. */
    fun setSleepTimer(timer: Sleep?) {
        sleep = timer
        exo?.volume = 1f
        when (timer) {
            is Sleep.Minutes -> sleepLeft = timer.minutes * 60.0
            Sleep.ChapterEnd -> {
                sleepChapter = playback?.chapterAt(time) ?: 0
                sleepLeft = 1.0
            }
            null -> sleepLeft = 0.0
        }
    }

    fun showNowPlaying() {
        if (isBook && isOpen) shown = true
    }

    /** Back from Now Playing: the book goes on under the tabs. */
    fun hideNowPlaying() {
        shown = false
    }

    fun togglePlay() {
        if (exo?.playWhenReady == true) pause() else resume()
    }

    fun resume() {
        val player = exo ?: return
        if (player.playbackState == Media3Player.STATE_ENDED) player.seekTo(0)
        player.play()
    }

    fun pause() {
        exo?.pause()
    }

    fun seekTo(seconds: Double) {
        val player = exo ?: return
        val end = (player.duration.takeIf { it > 0 }?.div(1000.0) ?: length).coerceAtLeast(0.0)
        val to = seconds.coerceIn(0.0, maxOf(end - 1, 0.0))
        player.seekTo((to * 1000).toLong())
        time = to
        // End of Chapter is then the end of the chapter the person moved to.
        if (sleep == Sleep.ChapterEnd) sleepChapter = playback?.chapterAt(to) ?: 0
    }

    /** Back or Forward by so many seconds, as the person's Skip Back and Skip Forward say. */
    fun skipBy(seconds: Int) = seekTo((exo?.currentPosition ?: 0) / 1000.0 + seconds)

    /** To the start of the chapter playing, or, near its start already, of the one before. */
    fun previousChapter() {
        val playback = playback?.takeIf { it.chapters.size > 1 } ?: return
        val now = (exo?.currentPosition ?: 0) / 1000.0
        val index = playback.chapterAt(now)
        val start = playback.chapters.getOrNull(index)?.start ?: 0.0
        seekTo(if (now - start > 3 || index == 0) start else playback.chapters[index - 1].start)
    }

    fun nextChapter() {
        val playback = playback?.takeIf { it.chapters.size > 1 } ?: return
        val now = (exo?.currentPosition ?: 0) / 1000.0
        playback.chapters.getOrNull(playback.chapterAt(now) + 1)?.let { seekTo(it.start) }
    }

    /** A book's speed, which the person's other devices then play books at too. */
    fun changeSpeed(speed: Float) {
        this.speed = speed
        exo?.setPlaybackSpeed(speed)
        // Only the speeds the person's other devices offer are kept for them.
        if (speed in Preferences.speeds) scope.launch { Preferences.changeSpeed(speed) }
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

    /** Watch Credits: Up Next goes, and the credits play on. */
    fun watchCredits() {
        creditsWatched = true
        upNext = null
    }

    private fun ended() {
        if (playback?.next != null && Preferences.playNextEpisode) playNext() else close()
    }

    /** What's left of a book once the activity has gone: a book playing goes on, anything else stops. */
    fun leftApp() {
        if (isOpen && !(isBook && exo?.playWhenReady == true)) close()
    }

    /** Closes the player, which ends what plays; the server hears where the person stopped. */
    fun close() {
        if (!isOpen) return
        val book = isBook
        generation++
        report(done = true)
        watcher?.cancel()
        exo?.stop()
        // Not meaning to play either, so Pause and Play read right when the next title starts.
        exo?.playWhenReady = false
        exo?.clearMediaItems()
        exo?.volume = 1f
        BookService.stop(context)
        playback = null
        isStarting = false
        isPlaying = false
        skippable = null
        upNext = null
        creditsWatched = false
        trouble = null
        switching = null
        notice = null
        pictureShown = false
        waitingSince = 0L
        subtitles = null
        releaseVideoSession()
        what = null
        playing = null
        setSleepTimer(null)
        scope.launch {
            if (Connection.pairing == null) return@launch
            if (book) Books.load() else { Store.loadLibrary(); Store.loadContinueWatching() }
        }
    }

    private fun report(done: Boolean) {
        val playback = playback ?: return
        val player = exo ?: return
        val position = (player.currentPosition / 1000.0).coerceIn(0.0, 1_000_000.0)
        val fields = mapOf(
            "what" to playback.what, "id" to playback.id, "session" to playback.session, "source" to playback.source,
            "position" to position, "listened" to listened.coerceAtMost(100_000.0), "paused" to !player.isPlaying, "done" to done,
            "device" to (Connection.pairing?.name ?: "TV"))
        listened = 0.0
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

    private const val TAG = "Prism"

    /** Media3's player, the picture kept to one version of a title (OneVersion). */
    @OptIn(UnstableApi::class)
    private fun newPlayer(): ExoPlayer =
        ExoPlayer.Builder(context).setTrackSelector(DefaultTrackSelector(context, OneVersion(::screenShowsHdr))).build()

    /** Whether the screen shows HDR, as Google TV says; yes when it can't say. A preview's "screen:hdr" or
     *  "screen:sdr" says instead, as the emulator's screen shows no HDR. */
    private fun screenShowsHdr(): Boolean = Preview.word("screen")?.let { it == "hdr" }
        ?: context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY)?.isHdr ?: true
}

/**
 * Media3's choice of tracks, with the picture kept to one version of a title all through. A list of streams offers an
 * HDR title as it is and as SDR copies at the same bitrate (Jellyfin's, and the server's own away stream with its SDR
 * twin), and Media3 would start on the last while it takes the network to be slow, an SDR copy the server has to make,
 * then move to the first once it has measured it: the picture changes, and the screen switches modes. This keeps the
 * first version, as listed (the title as it is), or on a screen that shows no HDR, an HDR title's next, as Apple's
 * players pick by the screen: the versions after an HDR title's first are its SDR copies, whatever their codec says
 * (Jellyfin names its 8-bit HEVC copy as 10-bit HEVC, "hvc1.2"). Versions at different bitrates are left to Media3,
 * which moves between them as the network allows. Sound and subtitles are chosen as before.
 */
@OptIn(UnstableApi::class)
private class OneVersion(private val hdrScreen: () -> Boolean) : ExoTrackSelection.Factory {
    private val adaptive = AdaptiveTrackSelection.Factory()

    override fun createTrackSelections(
        definitions: Array<out ExoTrackSelection.Definition?>, bandwidthMeter: BandwidthMeter,
        mediaPeriodId: MediaSource.MediaPeriodId, timeline: Timeline,
    ): Array<ExoTrackSelection?> {
        val chosen = adaptive.createTrackSelections(definitions, bandwidthMeter, mediaPeriodId, timeline)
        return Array(definitions.size) { i ->
            val definition = definitions[i]
            if (definition == null || definition.tracks.size < 2 || definition.group.type != C.TRACK_TYPE_VIDEO) return@Array chosen[i]
            val bitrates = definition.tracks.map { definition.group.getFormat(it).bitrate }
            if (bitrates.distinct().size > 1) return@Array chosen[i]
            val versions = definition.tracks.sorted()
            val sdr = !hdrScreen() && isHdr(definition.group.getFormat(versions[0]))
            FixedTrackSelection(definition.group, versions[if (sdr) 1 else 0])
        }
    }

    /** Whether the title as it is (a list's first version) is HDR: by its colours, or as a list of streams names its
     *  codec, 10-bit HEVC (Main 10, as Jellyfin and the server name their HDR) or Dolby Vision. */
    private fun isHdr(format: Format): Boolean {
        if (ColorInfo.isTransferHdr(format.colorInfo)) return true
        val codec = format.codecs?.substringBefore(',')?.lowercase() ?: return false
        return listOf("hvc1.2", "hev1.2", "dvh", "dva").any { codec.startsWith(it) }
    }
}

/**
 * Google TV's controls and the voice ("Hey Google, pause", "skip ahead two minutes") for a movie or an episode: back
 * and on by ten seconds, as the remote's Left and Right, and a seek through Player, which keeps the timeline in step.
 */
@OptIn(UnstableApi::class)
private class VideoControls(player: Media3Player) : ForwardingPlayer(player) {
    override fun getSeekBackIncrement(): Long = 10_000L
    override fun getSeekForwardIncrement(): Long = 10_000L
    override fun seekBack() = Player.skipBy(-10)
    override fun seekForward() = Player.skipBy(10)
    override fun seekTo(positionMs: Long) = Player.seekTo(positionMs / 1000.0)
}
