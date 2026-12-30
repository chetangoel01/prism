@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Button
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Switch
import androidx.tv.material3.Text
import kotlinx.coroutines.launch

/** Settings, as a list in the middle of the screen: the player's choices, then the server and this TV. */
@Composable
fun SettingsScreen() {
    val scope = rememberCoroutineScope()
    val list = rememberLazyListState()
    // Audio, Subtitles and Subtitle Language: the person's other devices start titles the same way.
    var asking by remember { mutableStateOf<String?>(null) }
    FollowTabScroll(list)
    asking?.let { key ->
        val (title, values) = when (key) {
            "audioLanguage" -> "Audio" to (listOf("original") + Preferences.languages).map { it to audioLanguageName(it) }
            "subtitles" -> "Subtitles" to listOf("automatic", "always", "off").map { it to subtitleRuleName(it) }
            else -> "Subtitle Language" to Preferences.languages.map { it to TrackRules.languageName(it) }
        }
        val current = when (key) {
            "audioLanguage" -> Preferences.audioLanguage
            "subtitles" -> Preferences.subtitles
            else -> Preferences.subtitleLanguage
        }
        PickDialog(title, values, current, { asking = null }) { value -> scope.launch { Preferences.change(key, value) } }
    }
    LazyColumn(Modifier.fillMaxSize(), state = list, horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(top = TvLook.underTabs), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item { Heading("Playback") }
        item {
            ListItem(selected = false, onClick = { pages.add(Page.Quality) }, modifier = Modifier.width(560.dp),
                headlineContent = { Text("Quality") },
                supportingContent = { Text("Automatic picks the most your connection carries.") },
                trailingContent = {
                    androidx.compose.foundation.layout.Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(Preferences.qualities.firstOrNull { it.first == Preferences.quality }?.second ?: "Automatic")
                        Icon(Icons.Filled.KeyboardArrowRight, contentDescription = null)
                    }
                })
        }
        item {
            ListItem(selected = false, onClick = { asking = "audioLanguage" }, modifier = Modifier.width(560.dp),
                headlineContent = { Text("Audio") },
                supportingContent = { Text("The language a title starts in, where it has it.") },
                trailingContent = { Chosen(audioLanguageName(Preferences.audioLanguage)) })
        }
        item {
            ListItem(selected = false, onClick = { asking = "subtitles" }, modifier = Modifier.width(560.dp),
                headlineContent = { Text("Subtitles") },
                supportingContent = {
                    Text(when (Preferences.subtitles) {
                        "always" -> "Always on."
                        "off" -> "Off unless you turn them on."
                        else -> "On when the audio isn’t in the subtitles’ language."
                    })
                },
                trailingContent = { Chosen(subtitleRuleName(Preferences.subtitles)) })
        }
        if (Preferences.subtitles != "off") item {
            ListItem(selected = false, onClick = { asking = "subtitleLanguage" }, modifier = Modifier.width(560.dp),
                headlineContent = { Text("Subtitle Language") },
                trailingContent = { Chosen(TrackRules.languageName(Preferences.subtitleLanguage)) })
        }
        item {
            ListItem(selected = false, onClick = { scope.launch { Preferences.change("skipIntros", !Preferences.skipIntros) } },
                modifier = Modifier.width(560.dp),
                headlineContent = { Text("Skip Intros") },
                supportingContent = { Text("Skips an episode’s intro without asking.") },
                trailingContent = { Switch(checked = Preferences.skipIntros, onCheckedChange = null) })
        }
        item {
            ListItem(selected = false, onClick = { scope.launch { Preferences.change("playNextEpisode", !Preferences.playNextEpisode) } },
                modifier = Modifier.width(560.dp),
                headlineContent = { Text("Play Next Episode") },
                supportingContent = { Text("Starts the next episode when the credits roll.") },
                trailingContent = { Switch(checked = Preferences.playNextEpisode, onCheckedChange = null) })
        }
        item { Heading("Server") }
        item {
            val pairing = Connection.pairing
            ListItem(selected = false, onClick = {}, modifier = Modifier.width(560.dp),
                headlineContent = { Text(Connection.serverName) },
                supportingContent = {
                    val owner = pairing?.owner?.removeSuffix("@github").orEmpty()
                    Text(if (owner.isEmpty()) "Connected as ${Connection.deviceName}" else "Connected as ${Connection.deviceName} · $owner")
                })
        }
        item {
            ListItem(selected = false, onClick = { pages.add(Page.Disconnect) }, modifier = Modifier.width(560.dp),
                headlineContent = { Text("Disconnect", color = Color(0xFFFF6B60)) },
                supportingContent = { Text("Removes this TV from ${Connection.serverName}.") })
        }
        item {
            Text("Prism for Google TV · ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.labelSmall, color = Color.Gray,
                modifier = Modifier.padding(top = 16.dp, bottom = 32.dp))
        }
    }
}

/** A choice of several, the current one ticked and focused first. */
@Composable
private fun PickDialog(title: String, options: List<Pair<String, String>>, current: String, dismiss: () -> Unit, choose: (String) -> Unit) {
    val first = remember { FocusRequester() }
    androidx.compose.ui.window.Dialog(onDismissRequest = dismiss) {
        Column(Modifier.width(380.dp).dialogCard().padding(20.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = Color.White, modifier = Modifier.padding(start = 4.dp, bottom = 10.dp))
            val picked = options.indexOfFirst { it.first == current }.coerceAtLeast(0)
            LazyColumn(Modifier.heightIn(max = 400.dp), state = rememberLazyListState(maxOf(picked - 2, 0))) {
                items(options.size) { index ->
                    val (value, name) = options[index]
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

private fun Modifier.dialogCard(): Modifier = this.then(Modifier.clip(RoundedCornerShape(16.dp)).background(Color(0xFF202026)))

@Composable
private fun Chosen(name: String) {
    androidx.compose.foundation.layout.Row(verticalAlignment = Alignment.CenterVertically) {
        Text(name)
        Icon(Icons.Filled.KeyboardArrowRight, contentDescription = null)
    }
}

private fun audioLanguageName(value: String): String = if (value == "original") "Original Language" else TrackRules.languageName(value)

private fun subtitleRuleName(value: String): String = when (value) {
    "always" -> "Always"
    "off" -> "Off"
    else -> "Automatic"
}

@Composable
private fun Heading(text: String) {
    Text(text, style = MaterialTheme.typography.titleSmall, color = Color.Gray,
        modifier = Modifier.width(560.dp).padding(start = 16.dp, top = 16.dp, bottom = 4.dp))
}

/** Quality: Automatic, Original, or a cap. Kept on this TV, as each device's connection differs. */
@Composable
fun QualityPage() {
    val first = remember { FocusRequester() }
    Column(Modifier.fillMaxSize().padding(top = 56.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("Quality", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(bottom = 20.dp))
        LazyColumn(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            items(Preferences.qualities) { (value, name) ->
                ListItem(selected = false, onClick = { Preferences.choose(value); pages.removeAt(pages.lastIndex) },
                    modifier = Modifier.width(480.dp).let { if (value == Preferences.quality) it.focusRequester(first) else it },
                    headlineContent = { Text(name) },
                    supportingContent = {
                        Text(when (value) {
                            -1 -> "The most your connection carries, at home or away."
                            0 -> "The file as it is, when the TV plays it."
                            else -> "At most ${value / 1_000_000} megabits a second."
                        })
                    },
                    trailingContent = { if (value == Preferences.quality) Icon(Icons.Filled.Check, contentDescription = "Chosen") })
            }
        }
    }
    LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
}

/** Disconnect, asked once: the server forgets this TV's key, then the TV forgets the server. */
@Composable
fun DisconnectPage() {
    val cancel = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    var isLeaving by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Text("Disconnect from ${Connection.serverName}?", style = MaterialTheme.typography.headlineSmall)
        Text("To watch again on this TV, connect it again and allow it from another device.", color = Color.Gray,
            modifier = Modifier.padding(top = 10.dp, bottom = 24.dp))
        androidx.compose.foundation.layout.Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            OutlinedButton(onClick = { pages.removeAt(pages.lastIndex) }, modifier = Modifier.focusRequester(cancel)) { Text("Cancel") }
            Button(onClick = {
                isLeaving = true
                scope.launch {
                    val server = Connection.serverName
                    val id = Connection.pairing?.id
                    val told = id != null && runCatching { FrontDoor.call("removeDevice", mapOf("id" to id), timeoutSeconds = 10) }.isSuccess
                    pages.clear()
                    Connection.forget()
                    Connection.notice = if (told) null else
                        "$server didn’t answer, so it still lists this TV. Remove it in Settings → Devices on another device."
                }
            }, enabled = !isLeaving) { Text(if (isLeaving) "Disconnecting…" else "Disconnect") }
        }
    }
    LaunchedEffect(Unit) { runCatching { cancel.requestFocus() } }
}
