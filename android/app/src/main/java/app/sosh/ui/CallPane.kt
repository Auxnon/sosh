package app.sosh.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CallEnd
import androidx.compose.material.icons.filled.CloseFullscreen
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.core.net.toUri
import app.sosh.AppState
import app.sosh.GameLog
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the call's page says to the app: `SoshCall.say(json)`
 * (client/web/call.js, `tell`): joined, left, or a small frame of somebody
 * for their live painting in the world.
 */
private class CallHost(private val onSay: (JSONObject) -> Unit) {
    private val ui = Handler(Looper.getMainLooper())

    @JavascriptInterface
    fun say(json: String) {
        val m = try { JSONObject(json) } catch (e: Exception) { return }
        ui.post { onSay(m) }
    }
}

/**
 * The open call (`AppState.call`), over everything else: the page every
 * client uses (`/call`), in a web view of its own. It has only its ticket,
 * never our session, and it asks about what a call gives away (the IP
 * address) before it does anything.
 *
 * Made small it's the same web view in a smaller box, so the sound goes on
 * while we're in the chat or the world. The microphone and the camera are
 * asked of Android only as the page wants them, and given to our own server's
 * page alone.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun BoxScope.CallPane(app: AppState) {
    val call = app.call ?: return
    val ctx = LocalContext.current
    var web by remember(call) { mutableStateOf<WebView?>(null) }
    var asking by remember(call) { mutableStateOf<PermissionRequest?>(null) }

    fun has(p: String) = ContextCompat.checkSelfPermission(ctx, p) == PackageManager.PERMISSION_GRANTED
    fun settle(r: PermissionRequest) {
        val given = r.resources.filter { NEEDS[it]?.let(::has) == true }
        if (given.isEmpty()) r.deny() else r.grant(given.toTypedArray())
    }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asking?.let(::settle)
        asking = null
    }

    BackHandler(enabled = app.callBig) { app.callBig = false }
    LaunchedEffect(web, app.callWant) {
        web?.evaluateJavascript("window.soshWant&&window.soshWant(${JSONArray(app.callWant)})", null)
    }
    DisposableEffect(call) { onDispose { web?.destroy() } }

    val shape = RoundedCornerShape(22.dp)
    Box(
        Modifier.align(if (app.callBig) Alignment.Center else Alignment.TopEnd).systemBarsPadding()
            .then(if (app.callBig) Modifier.fillMaxSize().padding(8.dp) else Modifier.padding(top = 74.dp, end = 12.dp).width(210.dp).height(230.dp)),
    ) {
        Column(Modifier.fillMaxSize().clip(shape).background(Night).border(3.dp, Edge, shape)) {
            Row(
                Modifier.fillMaxWidth().background(Panel).padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("call", Modifier.weight(1f), color = TextMain, fontWeight = FontWeight.ExtraBold, fontSize = 15.sp)
                PlasticButton({ app.callBig = !app.callBig }, Modifier.size(40.dp), shape = RoundedCornerShape(13.dp)) {
                    Icon(if (app.callBig) Icons.Filled.CloseFullscreen else Icons.Filled.OpenInFull, if (app.callBig) "make it small" else "make it big", Modifier.size(18.dp))
                }
                PlasticButton({ app.endCall() }, Modifier.size(40.dp), tone = Tone.Orange, shape = RoundedCornerShape(13.dp)) {
                    Icon(Icons.Filled.CallEnd, "leave the call", Modifier.size(18.dp))
                }
            }
            AndroidView(
                factory = { c ->
                    WebView(c).apply {
                        keepScreenOn = true
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mediaPlaybackRequiresUserGesture = false
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        val home = app.serverUrl.toUri()
                        fun ours(u: android.net.Uri) = u.scheme == home.scheme && u.host == home.host && u.port == home.port
                        webViewClient = object : WebViewClient() {
                            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = !ours(request.url)
                            override fun onPageFinished(view: WebView, url: String?) {
                                view.evaluateJavascript("window.soshWant&&window.soshWant(${JSONArray(app.callWant)})", null)
                            }
                            // without this Android would end the app as well
                            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                                GameLog.add("the call's page stopped", bad = true)
                                app.endCall()
                                return true
                            }
                        }
                        webChromeClient = object : WebChromeClient() {
                            override fun onPermissionRequest(request: PermissionRequest) {
                                val want = request.resources.mapNotNull { NEEDS[it] }
                                if (!ours(request.origin) || want.isEmpty()) return request.deny()
                                if (want.all(::has)) return settle(request)
                                asking?.deny()
                                asking = request
                                ask.launch(want.toTypedArray())
                            }

                            override fun onPermissionRequestCanceled(request: PermissionRequest) {
                                if (asking == request) asking = null
                            }
                        }
                        addJavascriptInterface(CallHost { app.callSaid(it) }, "SoshCall")
                        loadUrl("${app.serverUrl}/call#${call.ticket}")
                        web = this
                    }
                },
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}

/** What the page can ask for, and what Android calls it. */
private val NEEDS = mapOf(
    PermissionRequest.RESOURCE_AUDIO_CAPTURE to Manifest.permission.RECORD_AUDIO,
    PermissionRequest.RESOURCE_VIDEO_CAPTURE to Manifest.permission.CAMERA,
)
