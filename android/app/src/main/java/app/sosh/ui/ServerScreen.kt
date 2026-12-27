package app.sosh.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.sosh.AppState
import app.sosh.BuildConfig

/**
 * Which sosh server to be on (the live one, the test one, your own), from
 * the sign-in screen, the drawer or the update screen.
 */
@Composable
fun ServerScreen(app: AppState) {
    var typed by rememberSaveable { mutableStateOf("") }
    val all = remember(app.serverUrl) { app.knownServers() }
    Column(
        Modifier.fillMaxSize().ground().systemBarsPadding().imePadding().verticalScroll(rememberScrollState()).padding(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Column(
            Modifier.widthIn(max = 440.dp).fillMaxWidth().paper(RoundedCornerShape(28.dp), drop = 5.dp).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Which sosh?", Modifier.weight(1f), color = Ink, fontSize = 22.sp, fontWeight = FontWeight.ExtraBold)
                TextButton({ app.picking = false }) { Text("Back", color = InkLink, fontWeight = FontWeight.Bold) }
            }
            Text("Each has its own accounts and worlds. You stay signed in on the others.", color = InkDim, fontSize = 13.sp)
            all.forEach { s -> ServerRow(s, s.url == app.serverUrl) { app.setServer(s.url) } }
            Field("another address", typed, { typed = it }, KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done))
            if (BuildConfig.DEBUG) {
                Text("The emulator reaches your computer at http://10.0.2.2:4000", color = InkDim, fontSize = 12.sp)
            }
            PlasticButton({ app.setServer(typed) }, Modifier.fillMaxWidth().height(52.dp), tone = Tone.Green, enabled = !app.checking) {
                Text(if (app.checking) "Looking…" else "Use it", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp)
            }
        }
    }
}

/** A server to pick: its name and address, and how things stand there. */
@Composable
private fun ServerRow(s: AppState.Known, here: Boolean, pick: () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    Row(
        Modifier.fillMaxWidth().clip(shape).background(if (here) PaperDeep else Paper)
            .border(2.dp, if (here) GoodEdge else PaperEdge, shape)
            .clickable(onClick = pick).padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(s.name, color = Ink, fontSize = 15.sp, fontWeight = FontWeight.ExtraBold)
            Text(s.url.removePrefix("https://"), color = InkDim, fontSize = 12.sp)
        }
        val says = if (here) "you're here" else if (s.signedIn) "signed in" else ""
        Text(says, color = GoodEdge, fontSize = 12.sp, fontWeight = FontWeight.Bold)
    }
}
