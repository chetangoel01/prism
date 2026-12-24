@file:OptIn(ExperimentalTvMaterial3Api::class)

package prism.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Button
import androidx.tv.material3.ExperimentalTvMaterial3Api
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

private sealed class Step {
    data object Address : Step()
    data class Server(val server: String) : Step()
    data class Waiting(val server: String, val asking: Asking) : Step()
    data class Code(val server: String) : Step()
}

/**
 * Connect, as on the Apple TV: the server (found on the home network, the last one, or typed with the remote), then
 * Connect, which asks the devices already connected to allow this TV by matching a number; or a code from Prism on a Mac.
 */
@Composable
fun ConnectFlow() {
    val start = Preview.word("connect") ?: Connection.lastServer
    var step by remember { mutableStateOf<Step>(if (start != null) Step.Server(start) else Step.Address) }
    when (val now = step) {
        Step.Address -> AddressScreen { step = Step.Server(it) }
        is Step.Server -> ServerScreen(now.server, asked = { step = Step.Waiting(now.server, it) },
            useCode = { step = Step.Code(now.server) }, change = { step = Step.Address })
        is Step.Waiting -> WaitingScreen(now.server, now.asking) { step = Step.Server(now.server) }
        is Step.Code -> CodeScreen(now.server) { step = Step.Server(now.server) }
    }
}

@Composable
private fun Header(title: String, line: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Image(painterResource(R.drawable.prism_mark), contentDescription = null, modifier = Modifier.size(56.dp).padding(bottom = 6.dp))
        Text(title, fontSize = 34.sp, fontWeight = FontWeight.Bold)
        Text(line, style = MaterialTheme.typography.bodyLarge, color = Color.Gray, textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 8.dp).width(560.dp))
    }
}

/** The server's newest posters, dimmed, behind Connect: rows of them, every other row half a poster along. */
@Composable
private fun PosterWall(posters: List<String>) {
    if (posters.isEmpty()) return
    val width = 96.dp
    val height = 144.dp
    val gap = 12.dp
    Box(Modifier.fillMaxSize().clipToBounds()) {
        for (row in 0 until 4) {
            for (column in 0 until 10) {
                AsyncImage(model = pictureUrl("small:tmdb:" + posters[(row * 10 + column) % posters.size]), contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.offset(x = (width + gap) * column - (if (row % 2 == 1) width / 2 else 0.dp) - 16.dp,
                        y = (height + gap) * row - 36.dp)
                        .requiredSize(width, height).clip(RoundedCornerShape(8.dp)).background(Color(0xFF1C1C22)))
            }
        }
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.74f)))
    }
}

@Composable
private fun AddressScreen(chosen: (String) -> Unit) {
    var text by remember { mutableStateOf("") }
    var failure by remember { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }
    val firstFound = remember { FocusRequester() }
    val context = LocalContext.current
    DisposableEffect(Unit) {
        Nearby.start(context)
        onDispose { Nearby.stop() }
    }
    fun go() {
        val server = Connection.address(text)
        if (server == null) failure = "That isn’t a server’s address. It looks like 192.168.1.20."
        else chosen(server)
    }
    // Scrolls rather than squeezes when the keyboard comes up, so the field keeps its height and stays in sight.
    Box(Modifier.fillMaxSize().imePadding(), contentAlignment = Alignment.Center) {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Header("Prism", "Your movies and shows, on this TV. Choose your server, or type its address.")
        Spacer(Modifier.height(28.dp))
        if (Nearby.servers.isEmpty()) {
            Text("Looking for servers on this network…", color = Color.Gray)
        } else {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Nearby.servers.forEachIndexed { index, found ->
                    Button(onClick = { chosen(found.address) },
                        modifier = Modifier.width(420.dp).then(if (index == 0) Modifier.focusRequester(firstFound) else Modifier)) {
                        Text(found.name, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
                    }
                }
            }
        }
        Text("Or type its address", color = Color.Gray, modifier = Modifier.padding(top = 32.dp, bottom = 10.dp))
        BasicTextField(
            value = text, onValueChange = { text = it; failure = null }, singleLine = true,
            textStyle = TextStyle(color = Color.White, fontSize = 20.sp),
            cursorBrush = SolidColor(Color.White),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
                keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { go() }),
            modifier = Modifier.width(420.dp).focusRequester(focus).clip(RoundedCornerShape(10.dp))
                .background(Color.White.copy(alpha = 0.1f)).border(1.dp, Color.White.copy(alpha = 0.3f), RoundedCornerShape(10.dp))
                .padding(horizontal = 16.dp, vertical = 12.dp),
            decorationBox = { field ->
                if (text.isEmpty()) Text("192.168.1.20", color = Color.Gray, fontSize = 20.sp)
                field()
            },
        )
        failure?.let { Text(it, color = Color(0xFFFFB340), modifier = Modifier.padding(top = 12.dp)) }
        Button(onClick = { go() }, modifier = Modifier.padding(top = 20.dp)) { Text("Continue") }
    }
    }
    // The first server found, if one answers within a moment; otherwise the address, with the keyboard.
    // A server that answers later still takes the focus while nothing is typed, which puts the keyboard away.
    LaunchedEffect(Unit) {
        // The server's button is there a frame or two after the list changes, not at once.
        suspend fun focusFound(): Boolean {
            repeat(10) {
                withFrameNanos { }
                if (runCatching { firstFound.requestFocus() }.getOrDefault(false)) return true
            }
            return false
        }
        val found = withTimeoutOrNull(2000) { snapshotFlow { Nearby.servers.size }.first { it > 0 } } != null
        if (found && focusFound()) return@LaunchedEffect
        focus.requestFocus()
        snapshotFlow { Nearby.servers.size }.first { it > 0 }
        if (text.isEmpty()) focusFound()
    }
}

@Composable
private fun ServerScreen(server: String, asked: (Asking) -> Unit, useCode: () -> Unit, change: () -> Unit) {
    var hello by remember { mutableStateOf<Hello?>(null) }
    var trouble by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var isAsking by remember { mutableStateOf(false) }
    var attempt by remember { mutableStateOf(0) }
    val scope = rememberCoroutineScope()
    val connectFocus = remember { FocusRequester() }
    val name = hello?.name ?: android.net.Uri.parse(server).host ?: server
    /** Its door for TVs on the home network, rather than the tailnet's. */
    val isHome = server.toHttpUrlOrNull()?.let { Pins.applies(it) } == true

    fun connect() {
        isAsking = true
        Connection.notice = null
        scope.launch {
            try {
                val reply = FrontDoor.ask(server, "POST", "join", JSONObject().put("name", Connection.deviceName)
                    .put("model", Connection.model).put("kind", FrontDoor.KIND)) as? JSONObject
                if (reply != null) asked(Asking.from(reply))
            } catch (error: Failure) {
                failure = error.message
            }
            isAsking = false
        }
    }

    LaunchedEffect(server, attempt) {
        trouble = null
        try {
            val read = Hello.from(FrontDoor.ask(server, "GET", "hello", timeoutSeconds = 8) as? JSONObject ?: JSONObject())
            hello = read
            // Before the Google TV app, the server refused a TV's ask with no reason it could show.
            if (read.version == null || read.kinds?.contains(FrontDoor.KIND) != true) {
                trouble = "${read.name} runs an older Prism. Update it by running setup on it again, or connect with a code from Prism on a Mac."
            } else if (Preview.word("join") != null && !previewAsked) {
                previewAsked = true
                connect()
            }
        } catch (error: Failure.OldServer) {
            trouble = "$name runs an older Prism. Connect with a code from Prism on a Mac."
        } catch (error: Failure.OtherAccount) {
            trouble = error.message
        } catch (error: Failure.Refused) {
            trouble = error.message
        } catch (error: Failure) {
            trouble = if (isHome) "$name isn’t answering. Check that it’s on, and on the same network as this TV."
                else "$name isn’t answering. Check that Tailscale is on, on this TV and on the server."
        }
    }
    LaunchedEffect(hello, trouble) { if (hello != null && trouble == null) runCatching { connectFocus.requestFocus() } }

    Box(Modifier.fillMaxSize()) {
        PosterWall(hello?.posters ?: emptyList())
        Column(Modifier.fillMaxSize().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Header("Prism", "Your movies and shows from $name, on this TV.")
            Spacer(Modifier.height(24.dp))
            val troubleNow = trouble
            val helloNow = hello
            when {
                troubleNow != null -> Text("⚠ $troubleNow", color = Color(0xFFFFB340), textAlign = TextAlign.Center, modifier = Modifier.width(560.dp))
                helloNow != null -> Row(
                    Modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.12f)).padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(9.dp).clip(CircleShape).background(Color(0xFF34C759)))
                    val owner = helloNow.owner.removeSuffix("@github")
                    Text(helloNow.name, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 8.dp))
                    Text(when {
                        isHome -> " · on this network"
                        owner.isEmpty() -> " · on your tailnet"
                        else -> " · on your tailnet as $owner"
                    }, color = Color.Gray)
                }
                else -> Text("Looking for $name…", color = Color.Gray)
            }
            Connection.notice?.let { Text(it, color = Color.Gray, modifier = Modifier.padding(top = 12.dp)) }
            failure?.let { Text(it, color = Color(0xFFFFB340), modifier = Modifier.padding(top = 12.dp)) }
            Row(Modifier.padding(top = 24.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                if (trouble == null) {
                    Button(onClick = { connect() }, enabled = hello != null && !isAsking, modifier = Modifier.focusRequester(connectFocus)) {
                        Text(if (isAsking) "Asking…" else "Connect")
                    }
                } else {
                    Button(onClick = { attempt++ }) { Text("Try Again") }
                }
                OutlinedButton(onClick = useCode) { Text("Use a Code") }
                OutlinedButton(onClick = change) { Text("Change Server") }
            }
        }
    }
}

/** A preview's "join:1" asks once, as Connect would. */
private var previewAsked = false

/** The number to match on the device that allows this TV, until it's allowed, denied or the ask runs out. */
@Composable
private fun WaitingScreen(server: String, asking: Asking, back: () -> Unit) {
    var failure by remember { mutableStateOf<String?>(null) }
    val cancelFocus = remember { FocusRequester() }
    fun cancel() {
        Player.later { FrontDoor.ask(server, "DELETE", "join/${asking.id}", timeoutSeconds = 5) }
        back()
    }
    BackHandler { cancel() }
    LaunchedEffect(asking.id) {
        while (true) {
            val answer = try {
                FrontDoor.ask(server, "GET", "join/${asking.id}", timeoutSeconds = 40) as? JSONObject
            } catch (error: Failure) {
                failure = error.message
                delay(3000)
                continue
            }
            when (answer?.optString("state")) {
                "allowed" -> {
                    val hello = runCatching { Hello.from(FrontDoor.ask(server, "GET", "hello") as JSONObject) }.getOrNull()
                    Connection.paired(Pairing(server, answer.optString("key"), answer.optString("id"), answer.optString("name"),
                        hello?.name, hello?.owner, Pins.seen(server)))
                    return@LaunchedEffect
                }
                "denied" -> {
                    Connection.notice = answer.text("by")?.let { "$it didn’t allow this TV." } ?: "This TV wasn’t allowed."
                    back(); return@LaunchedEffect
                }
                "expired" -> {
                    Connection.notice = "Nobody allowed this TV in time. Connect to ask again."
                    back(); return@LaunchedEffect
                }
            }
        }
    }
    LaunchedEffect(Unit) { cancelFocus.requestFocus() }
    val devices = listOf("mac" to "Mac", "iphone" to "iPhone", "ipad" to "iPad").filter { (asking.devices[it.first] ?: 0) > 0 }
        .map { it.second }.let { names -> if (names.size > 1) names.dropLast(1).joinToString(", ") + " or " + names.last() else names.firstOrNull() }
        ?: "Mac, iPhone or iPad"
    Column(Modifier.fillMaxSize().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Header("Allow This TV", "Open Prism on your $devices. Check it shows this number, then choose Allow.")
        Row(Modifier.padding(vertical = 28.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
            for (digit in asking.number) Text(digit.toString(), fontSize = 52.sp, fontWeight = FontWeight.Bold)
        }
        Text(failure ?: "Waiting for Allow…", color = Color.Gray)
        OutlinedButton(onClick = { cancel() }, modifier = Modifier.padding(top = 20.dp).focusRequester(cancelFocus)) { Text("Cancel") }
    }
}

/** A code from Prism on a Mac, in Settings → Devices. */
@Composable
private fun CodeScreen(server: String, back: () -> Unit) {
    var code by remember { mutableStateOf("") }
    var failure by remember { mutableStateOf<String?>(null) }
    var isPairing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }
    BackHandler { back() }
    fun pair() {
        isPairing = true
        failure = null
        scope.launch {
            try {
                val paired = FrontDoor.ask(server, "POST", "pair", JSONObject().put("code", code).put("name", Connection.deviceName)
                    .put("kind", FrontDoor.KIND)) as JSONObject
                val hello = runCatching { Hello.from(FrontDoor.ask(server, "GET", "hello") as JSONObject) }.getOrNull()
                Connection.paired(Pairing(server, paired.optString("key"), paired.optString("id"), paired.optString("name"),
                    hello?.name, hello?.owner, Pins.seen(server)))
            } catch (error: Failure) {
                failure = error.message
            }
            isPairing = false
        }
    }
    Box(Modifier.fillMaxSize().imePadding(), contentAlignment = Alignment.Center) {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Header("Connect with a Code", "On your Mac, open Prism’s Settings → Devices and choose Add a Device. Type the code it shows.")
        Spacer(Modifier.height(24.dp))
        BasicTextField(
            value = code, onValueChange = { code = it.uppercase().take(9) }, singleLine = true,
            textStyle = TextStyle(color = Color.White, fontSize = 26.sp, textAlign = TextAlign.Center),
            cursorBrush = SolidColor(Color.White),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false,
                imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { pair() }),
            modifier = Modifier.width(300.dp).focusRequester(focus).clip(RoundedCornerShape(10.dp))
                .background(Color.White.copy(alpha = 0.1f)).padding(14.dp),
        )
        failure?.let { Text(it, color = Color(0xFFFFB340), modifier = Modifier.padding(top = 12.dp)) }
        Row(Modifier.padding(top = 20.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Button(onClick = { pair() }, enabled = code.length >= 8 && !isPairing) { Text(if (isPairing) "Connecting…" else "Connect") }
            OutlinedButton(onClick = back) { Text("Cancel") }
        }
    }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
}
