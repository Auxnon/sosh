package app.sosh

import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent
import android.view.MotionEvent
import android.webkit.WebView
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import app.sosh.ui.AuthScreen
import app.sosh.ui.UpdateScreen
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.gif.AnimatedImageDecoder
import app.sosh.ui.BagScreen
import app.sosh.ui.CallPane
import app.sosh.ui.Centered
import app.sosh.ui.ChatScreen
import app.sosh.ui.CreatorScreen
import app.sosh.ui.ExploreScreen
import app.sosh.ui.FriendsScreen
import app.sosh.ui.Gamepad
import app.sosh.ui.Ink
import app.sosh.ui.InkDim
import app.sosh.ui.InkLink
import app.sosh.ui.LogScreen
import app.sosh.ui.MembersScreen
import app.sosh.ui.Paper
import app.sosh.ui.WorldScreen
import app.sosh.ui.Screen
import app.sosh.ui.ServerScreen
import app.sosh.ui.SoshTheme
import app.sosh.ui.retro
import app.sosh.ui.BookScreen
import kotlinx.coroutines.delay

class MainActivity : ComponentActivity() {
    private lateinit var app: AppState

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // pictures in chat move if they're gifs or animated webp
        SingletonImageLoader.setSafe { ctx ->
            ImageLoader.Builder(ctx).components { add(AnimatedImageDecoder.Factory()) }.build()
        }
        app = AppState(applicationContext, lifecycleScope)
        if (savedInstanceState == null) app.googleBack(intent?.data)
        setContent {
            SoshTheme {
                var screen by remember { mutableStateOf(Screen.Chat) }
                val back = { screen = Screen.Chat }
                BackHandler(enabled = screen != Screen.Chat) { back() }
                BackHandler(enabled = app.picking) { app.picking = false }
                // another server: from its chat
                LaunchedEffect(app.serverUrl) { screen = Screen.Chat }
                Box(Modifier.fillMaxSize().retro(app.look)) {
                    when {
                        app.picking -> ServerScreen(app)
                        app.update != null -> UpdateScreen(app, app.update!!)
                        app.me == null && app.restoring -> Centered("signing in...")
                        app.me == null -> AuthScreen(app)
                        else -> when (screen) {
                            Screen.Chat -> ChatScreen(app) { screen = it }
                            Screen.Explore -> ExploreScreen(app, back) { app.worldForm = null; screen = Screen.World }
                            Screen.Friends -> FriendsScreen(app, back) { h -> app.open(Place.WithPerson(h)); back() }
                            Screen.Bag -> BagScreen(app, back)
                            Screen.Creator -> CreatorScreen(app, back)
                            Screen.Members -> MembersScreen(app, back) { app.worldForm = (app.place as? Place.InServer)?.let { app.server(it.id) }; screen = Screen.World }
                            Screen.World -> WorldScreen(app, app.worldForm, back)
                            Screen.Book -> BookScreen(app, back)
                            Screen.Log -> LogScreen(app, back)
                        }
                    }
                    if (app.me != null) CallPane(app)
                    app.ringing?.let { r ->
                        // it rings for a while, not for good
                        LaunchedEffect(r) {
                            delay(30_000)
                            if (app.ringing == r) app.ringing = null
                        }
                        AlertDialog(
                            onDismissRequest = { app.ringing = null },
                            containerColor = Paper, titleContentColor = Ink, textContentColor = InkDim,
                            title = { Text("@${r.from} is calling") },
                            text = { Text("You'll be asked about your IP address before you join.") },
                            confirmButton = { TextButton({ app.startCall(r.place) }) { Text("Answer", color = InkLink) } },
                            dismissButton = { TextButton({ app.ringing = null }) { Text("Not now", color = InkDim) } },
                        )
                    }
                    app.notice?.let { n ->
                        LaunchedEffect(n) {
                            delay(3500)
                            if (app.notice == n) app.notice = null
                        }
                        Snackbar(Modifier.align(Alignment.BottomCenter).systemBarsPadding().padding(16.dp)) { Text(n) }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        app.googleBack(intent.data)
    }

    // a controller or a keyboard drives the world that's showing, if one is,
    // unless a text field of ours has the keyboard
    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        Gamepad.key(event) { currentFocus?.let { it !is WebView && it.onCheckIsTextEditor() } == true } ||
            super.dispatchKeyEvent(event)

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean =
        Gamepad.motion(event) || super.dispatchGenericMotionEvent(event)
}
