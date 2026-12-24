@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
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
    FollowTabScroll(list)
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
