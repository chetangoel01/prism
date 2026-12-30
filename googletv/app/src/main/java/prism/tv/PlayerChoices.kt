@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.Base64
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.C
import androidx.media3.common.Tracks
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.LocalContentColor
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Locale

/**
 * Which audio and subtitles a title starts with, as the Mac's and the iPhone's players pick them: the language last
 * picked in its show, else Settings' Audio and Subtitles rules. And which of the stream's text tracks are which of the
 * server's subtitles, as Media3 names them by language and kind only.
 */
object TrackRules {
    /** The subtitles to start with when none were picked, as Settings' Subtitles has them, in its language: Always,
     *  those; Off, none; Automatic, those when the audio is in another language, else only its forced subtitles, which
     *  translate the lines spoken in other languages. Audio with no language is taken to be in the title's original
     *  language. */
    fun automaticSubtitles(playback: Playback): Playback.Subtitles? {
        val rule = Preferences.subtitles
        val language = Preferences.subtitleLanguage
        if (rule == "off") return null
        val audio = playback.playingAudio?.language.orEmpty()
        val spoken = audio.ifEmpty { playback.original }
        val inLanguage = playback.subtitles.filter { sameLanguage(it.language, language) }
        if (rule == "automatic" && (spoken.isEmpty() || sameLanguage(spoken, language))) return inLanguage.firstOrNull { it.forced && !it.burnIn }
        return best(inLanguage)
    }

    /** Of subtitles in one language, the ones to show: plain text first, then picture ones, then forced. */
    fun best(subtitles: List<Playback.Subtitles>): Playback.Subtitles? =
        subtitles.minByOrNull { (if (it.forced) 2 else 0) + (if (it.burnIn) 1 else 0) }

    /** "eng" and "en" alike, as Jellyfin and Media3 name languages, and "fre" and "fra". */
    fun sameLanguage(one: String, other: String): Boolean = one.isNotEmpty() && code(one) == code(other)

    private fun code(tag: String): String {
        val lower = tag.lowercase().substringBefore('-')
        BIBLIOGRAPHIC[lower]?.let { return it }
        return if (lower.length == 2) runCatching { Locale(lower).isO3Language }.getOrNull()?.ifEmpty { null } ?: lower else lower
    }

    private val BIBLIOGRAPHIC = mapOf("alb" to "sqi", "arm" to "hye", "baq" to "eus", "bur" to "mya", "chi" to "zho", "cze" to "ces",
        "dut" to "nld", "fre" to "fra", "geo" to "kat", "ger" to "deu", "gre" to "ell", "ice" to "isl", "mac" to "mkd", "mao" to "mri",
        "may" to "msa", "per" to "fas", "rum" to "ron", "slo" to "slk", "tib" to "bod", "wel" to "cym")

    /** "Japanese", in this TV's language; the server's name for the track when it has no language. */
    fun languageName(code: String): String =
        // Through code(), so Jellyfin's "fre" and "ger" read as French and German.
        if (code.isEmpty()) "" else Locale.forLanguageTag(code(code)).getDisplayLanguage(Locale.getDefault())
            .takeIf { it.isNotEmpty() && !it.equals(code(code), ignoreCase = true) } ?: code.uppercase()

    /** What a track's name says beyond its language: "English - AAC - Stereo - Default" is "AAC · Stereo". */
    fun details(title: String, language: String): String? {
        val name = languageName(language)
        return title.split(" - ").map { it.trim() }.filter {
            it.isNotEmpty() && !it.equals(name, ignoreCase = true) && !it.equals("Default", ignoreCase = true) && !it.equals("und", ignoreCase = true)
        }.joinToString(" · ").ifEmpty { null }
    }

    fun audioName(audio: Playback.Audio, playback: Playback): String =
        languageName(audio.language).ifEmpty { audio.title.substringBefore(" - ").ifEmpty { "Audio ${playback.audio.indexOf(audio) + 1}" } }

    /** The stream's text track for these subtitles: by language and forced, then plain or for the deaf, then in order. */
    fun textGroup(wanted: Playback.Subtitles, playback: Playback, tracks: Tracks): Tracks.Group? {
        val texts = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT && it.length > 0 }
        val inLanguage = texts.filter {
            val language = it.getTrackFormat(0).language.orEmpty()
            if (wanted.language.isEmpty()) language.isEmpty() || language == "und" else sameLanguage(language, wanted.language)
        }
        val forced = inLanguage.filter { (it.getTrackFormat(0).selectionFlags and C.SELECTION_FLAG_FORCED != 0) == wanted.forced }
            .ifEmpty { inLanguage }
        val deaf = isForDeaf(wanted.title)
        val kind = forced.filter { isForDeaf(it.getTrackFormat(0).label.orEmpty()) == deaf }.ifEmpty { forced }
        val peers = playback.subtitles.filter {
            !it.burnIn && it.forced == wanted.forced && isForDeaf(it.title) == deaf &&
                (if (wanted.language.isEmpty()) it.language.isEmpty() else sameLanguage(it.language, wanted.language))
        }
        return kind.getOrNull(peers.indexOf(wanted).coerceAtLeast(0)) ?: kind.firstOrNull()
    }

    private fun isForDeaf(name: String): Boolean =
        listOf("sdh", "hearing", "deaf", "(cc)").any { name.lowercase().contains(it) }
}

/**
 * Jellyfin's pictures of a title, for the picture over the timeline: sheets of small pictures one every few seconds,
 * fetched through the server (`thumbnails`) as they are needed and kept while the title plays.
 */
object Thumbs {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var title: String? = null
    private val sheets = HashMap<Int, Bitmap?>()
    /** When a sheet last failed to come. */
    private val failed = HashMap<Int, Long>()
    private var cut: Pair<Int, ImageBitmap>? = null
    /** Moves on as each sheet comes, so the picture over the timeline shows it. */
    var version by mutableIntStateOf(0)
        private set

    fun at(playback: Playback, seconds: Double): ImageBitmap? {
        val laid = playback.thumbnails ?: return null
        val key = "${playback.id}/${playback.source}/${laid.width}"
        if (key != title) {
            title = key
            sheets.clear()
            failed.clear()
            cut = null
        }
        val index = (seconds / laid.interval).toInt().coerceIn(0, laid.count - 1)
        cut?.let { (at, picture) -> if (at == index) return picture }
        val each = laid.columns * laid.rows
        val number = index / each
        if (!sheets.containsKey(number)) {
            // A sheet the server couldn't give is asked for again only after a while, not on every frame.
            if (SystemClock.uptimeMillis() - (failed[number] ?: Long.MIN_VALUE / 2) < 30_000) return null
            sheets[number] = null
            fetch(playback, laid, number, key)
            return null
        }
        val sheet = sheets[number] ?: return null
        val within = index % each
        val x = within % laid.columns * laid.width
        val y = within / laid.columns * laid.height
        if (x + laid.width > sheet.width || y + laid.height > sheet.height) return null
        val picture = Bitmap.createBitmap(sheet, x, y, laid.width, laid.height).asImageBitmap()
        cut = index to picture
        return picture
    }

    private fun fetch(playback: Playback, laid: Playback.Thumbnails, number: Int, key: String) {
        scope.launch {
            val sheet = runCatching {
                val reply = FrontDoor.call("thumbnails", mapOf("id" to playback.id, "source" to playback.source,
                    "width" to laid.width, "sheet" to number), timeoutSeconds = 20) as? JSONObject
                val bytes = Base64.decode(reply?.optString("image").orEmpty(), Base64.DEFAULT)
                withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
            }.getOrNull()
            if (title != key) return@launch
            if (sheet == null) {
                sheets.remove(number)
                failed[number] = SystemClock.uptimeMillis()
            } else sheets[number] = sheet
            version++
        }
    }
}

/** A choice in a side panel: its name, a line under it, and whether it's the one playing. */
class PanelChoice(val name: String, val note: String?, val chosen: Boolean, val group: String? = null, val pick: () -> Unit)

/**
 * The player's Subtitles, Audio, Quality and Chapters: a panel over the right of the picture, as Google TV's own
 * players show their choices, with the one playing ticked and focused first. Back closes it.
 */
@Composable
fun ChoicePanel(title: String, under: String?, foot: String?, choices: List<PanelChoice>, modifier: Modifier = Modifier) {
    val first = remember { FocusRequester() }
    val chosen = choices.indexOfFirst { it.chosen }.coerceAtLeast(0)
    var focused by remember { mutableStateOf(false) }
    Box(modifier.fillMaxHeight().width(372.dp).background(Color(0xFF16161A)).onFocusChanged { focused = it.hasFocus }) {
        Column(Modifier.fillMaxSize().padding(start = 24.dp, end = 24.dp, top = 40.dp, bottom = 28.dp)) {
            Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold, color = Color.White, modifier = Modifier.padding(horizontal = 8.dp))
            under?.let {
                Text(it, fontSize = 13.sp, lineHeight = 18.sp, color = Color(0xFFA8A8B0),
                    modifier = Modifier.padding(start = 8.dp, end = 8.dp, top = 4.dp))
            }
            LazyColumn(Modifier.weight(1f).padding(top = 14.dp), state = rememberLazyListState((chosen - 3).coerceAtLeast(0)),
                verticalArrangement = Arrangement.spacedBy(2.dp)) {
                items(choices.size) { index ->
                    val choice = choices[index]
                    if (choice.group != null && (index == 0 || choices[index - 1].group != choice.group)) {
                        Text(choice.group.uppercase(), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = Color(0xFF9C9CA6),
                            letterSpacing = 0.8.sp, modifier = Modifier.padding(start = 14.dp, top = 16.dp, bottom = 6.dp))
                    }
                    Surface(
                        onClick = choice.pick,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp).let { if (index == chosen) it.focusRequester(first) else it },
                        shape = ClickableSurfaceDefaults.shape(RoundedCornerShape(10.dp)),
                        colors = ClickableSurfaceDefaults.colors(containerColor = Color.Transparent, contentColor = Color(0xFFECECF0),
                            focusedContainerColor = Color(0xFFE8E8ED), focusedContentColor = Color(0xFF111114)),
                        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.02f),
                    ) {
                        Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(choice.name, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                choice.note?.let {
                                    Text(it, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                                        color = LocalContentColor.current.copy(alpha = 0.65f))
                                }
                            }
                            if (choice.chosen) Icon(Icons.Filled.Check, contentDescription = "Playing", modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
            foot?.let {
                Text(it, fontSize = 12.sp, lineHeight = 17.sp, color = Color(0xFF9C9CA6),
                    modifier = Modifier.padding(start = 14.dp, end = 14.dp, top = 12.dp))
            }
        }
    }
    LaunchedEffect(Unit) { first.focusWhenPlaced { focused } }
}

/** The choices of the panel open, made from what plays. */
@Composable
fun PlayerPanel(panel: String, playback: Playback, close: () -> Unit, modifier: Modifier = Modifier) {
    val show = playback.subtitle.substringBefore(" · ").takeIf { playback.what == "episode" && it.isNotEmpty() }
    when (panel) {
        "subtitles" -> {
            val now = Player.subtitles
            val texts = playback.subtitles.filter { !it.burnIn }
            val pictures = playback.subtitles.filter { it.burnIn }
            val choices = listOf(PanelChoice("Off", null, now == null) { Player.chooseSubtitles(null); close() }) +
                texts.map { s ->
                    PanelChoice(s.title, when {
                        s.forced -> "Only lines in other languages"
                        s.title.contains("SDH") -> "With sounds, for the deaf and hard of hearing"
                        else -> null
                    }, now == s) { Player.chooseSubtitles(s); close() }
                } +
                pictures.map { s ->
                    PanelChoice(TrackRules.languageName(s.language).ifEmpty { s.title.substringBefore(" - ") },
                        "Drawn into the picture, so the stream starts again from here", now == s, group = "In the picture") {
                        Player.chooseSubtitles(s); close()
                    }
                }
            val rule = when (Preferences.subtitles) {
                "always" -> "Always, in ${TrackRules.languageName(Preferences.subtitleLanguage)}"
                "off" -> "Off"
                else -> "Automatic, in ${TrackRules.languageName(Preferences.subtitleLanguage)}: on when the audio is in another language"
            }
            ChoicePanel("Subtitles", show?.let { "For $it, kept for its other episodes too." }, "Settings: $rule.", choices, modifier)
        }
        "audio" -> {
            val choices = playback.audio.map { audio ->
                val original = playback.original.isNotEmpty() && TrackRules.sameLanguage(audio.language, playback.original)
                PanelChoice(TrackRules.audioName(audio, playback),
                    listOfNotNull("Original".takeIf { original }, TrackRules.details(audio.title, audio.language)).joinToString(" · ").ifEmpty { null },
                    audio.index == Player.audioChoice) { Player.chooseAudio(audio); close() }
            }
            ChoicePanel("Audio", "${Connection.serverName} streams one language at a time.",
                "Another language starts the stream again from ${clock(Player.time)}, in a second or two." +
                    (show?.let { " Kept for $it." } ?: ""), choices, modifier)
        }
        "quality" -> {
            val choices = Preferences.qualities.map { (value, name) ->
                PanelChoice(name, when (value) {
                    -1 -> listOfNotNull("Now", playback.stream).joinToString(": ").takeIf { playback.stream != null }
                        ?: "The most your connection carries"
                    0 -> "The file as it is"
                    else -> "At most ${value / 1_000_000} megabits a second"
                }, value == Player.cap) { Player.chooseQuality(value); close() }
            }
            val where = when (playback.network) {
                "home" -> "On the home network."
                "away" -> "Away from home."
                else -> null
            }
            ChoicePanel("Quality", where, "Changes what plays from here. Settings’ Quality stays as it is.", choices, modifier)
        }
        "chapters" -> {
            val playing = playback.chapterAt(Player.time)
            val choices = playback.chapters.mapIndexed { index, chapter ->
                PanelChoice(chapter.title.ifEmpty { "Chapter ${index + 1}" }, clock(chapter.start), index == playing) {
                    Player.seekTo(chapter.start); close()
                }
            }
            ChoicePanel("Chapters", null, null, choices, modifier)
        }
    }
}
