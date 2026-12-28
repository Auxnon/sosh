package app.sosh.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.webkit.WebView
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.sosh.AppState
import app.sosh.BuildConfig
import app.sosh.GameLog

/** What this is running on, at the top of a shared log. */
private fun about(app: AppState): String {
    val web = WebView.getCurrentWebViewPackage()?.let { "${it.packageName} ${it.versionName}" } ?: "none"
    return "sosh ${BuildConfig.VERSION_NAME} on ${app.serverUrl}\n" +
        "${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}\nweb view: $web"
}

/** What the world and the app have been saying (`GameLog`), to send with a bug. */
@Composable
fun LogScreen(app: AppState, back: () -> Unit) = Page("Log", back) {
    LogContents(about(app), { app.notice = "Copied." }) { app.restartWorld(); back() }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ColumnScope.LogContents(about: String, copied: () -> Unit, restart: () -> Unit) {
    val ctx = LocalContext.current
    FlowRow(
        Modifier.fillMaxWidth().padding(vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        PlasticButton({
            val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, GameLog.text(about))
            ctx.startActivity(Intent.createChooser(send, "Share the log"))
        }, tone = Tone.Green) { Text("Share", fontWeight = FontWeight.ExtraBold) }
        PlasticButton({
            val clip = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clip.setPrimaryClip(ClipData.newPlainText("sosh log", GameLog.text(about)))
            copied()
        }) { Text("Copy", fontWeight = FontWeight.ExtraBold) }
        PlasticButton(restart) { Text("Restart the world", fontWeight = FontWeight.ExtraBold) }
    }
    val list = rememberLazyListState()
    LaunchedEffect(Unit) { if (GameLog.lines.isNotEmpty()) list.scrollToItem(GameLog.lines.size) }
    SelectionContainer(Modifier.weight(1f).padding(bottom = 10.dp)) {
        LazyColumn(
            Modifier.fillMaxSize().paper(RoundedCornerShape(20.dp)).padding(14.dp),
            state = list, verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            item { Text(about, color = InkDim, fontSize = 13.sp, fontWeight = FontWeight.Bold) }
            if (GameLog.lines.isEmpty()) item { Text("Nothing yet: open a world first.", color = InkDim, fontSize = 13.sp) }
            items(GameLog.lines) { l ->
                Text(
                    "${l.at}  ${l.text}${if (l.times > 1) "  (x${l.times})" else ""}",
                    color = if (l.bad) Color(0xFFB3261E) else Ink, fontSize = 12.sp, lineHeight = 16.sp, fontFamily = FontFamily.Monospace,
                )
            }
        }
    }
}
