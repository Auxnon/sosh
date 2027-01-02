package app.sosh

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.sosh.data.Catalog
import app.sosh.data.Conversation
import app.sosh.data.Embed
import app.sosh.data.Friends
import app.sosh.data.Me
import app.sosh.data.Member
import app.sosh.data.Message
import app.sosh.data.Reaction
import app.sosh.data.Server
import app.sosh.data.SessionStore
import app.sosh.data.Slot
import app.sosh.data.bag
import app.sosh.net.Api
import app.sosh.net.ApiError
import app.sosh.net.PhoenixSocket
import app.sosh.ui.Look
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom

/** Where the chat pane is: a server's chat, or a conversation with someone. */
sealed class Place {
    data class InServer(val id: Long) : Place()
    data class WithPerson(val handle: String) : Place()
}

/**
 * How much of a server's world shows over its chat: none, the two side by
 * side (stacked, held upright), or all world with the chat over it.
 */
enum class Pane { Chat, Both, World }

/** The servers the picker always has, and what it calls them. */
val SERVERS = listOf("sosh" to "https://sosh.makeavoy.com", "sosh test" to "https://sosh-test.makeavoy.com")

/** A newer app the server needs: at least `min`, from `download` (a web page). */
data class Update(val min: String, val download: String)

/**
 * Everything the app knows and does. The REST API (`Api`) signs in and
 * manages things; the socket (`PhoenixSocket`) brings everything live:
 * `user:<id>` for our own changes, and one chat channel at a time
 * (`server:<id>` or `dm:<id>`) for the pane that's open.
 */
class AppState(context: Context, private val app: CoroutineScope) {
    /** Work for the server we're on: dropped when we go to another. */
    private var scope = visit()
    private fun visit() = CoroutineScope(app.coroutineContext + SupervisorJob(app.coroutineContext[Job]))

    private val store = SessionStore(context)
    private val resolver = context.applicationContext.contentResolver

    var serverUrl by mutableStateOf(store.server ?: BuildConfig.DEFAULT_SERVER)
        private set
    var token: String? by mutableStateOf(null)
        private set
    var me: Me? by mutableStateOf(null)
        private set
    /** Signing in from a saved token, before we know it's still good. */
    var restoring by mutableStateOf(false)
        private set
    var online by mutableStateOf(false)
        private set

    val servers = mutableStateListOf<Server>()
    var friends by mutableStateOf(Friends())
        private set
    val conversations = mutableStateListOf<Conversation>()
    var bag by mutableStateOf<List<Slot?>>(emptyList())
        private set
    /** Marbles kept out of the bag (`Sosh.Players`): just a number. */
    var wallet by mutableStateOf(0L)
        private set
    /** The item in hand in the world: chosen here or in the game (`hold`). */
    var held by mutableStateOf<String?>(null)
        private set
    var catalog by mutableStateOf(Catalog.default)
        private set

    var place: Place? by mutableStateOf(null)
        private set
    val messages = mutableStateListOf<Message>()
    /** In a server: how much of its world is showing. */
    var pane by mutableStateOf(Pane.Chat)
    val members = mutableStateListOf<Member>()
    var loadingOlder by mutableStateOf(false)
        private set

    /** An open call: a ticket for its page (ui/CallPane.kt). */
    data class Call(val ticket: String)

    /** Someone ringing us in a DM. */
    data class Ring(val place: String, val from: String)

    var call by mutableStateOf<Call?>(null)
        private set
    /** Over the whole screen, or a small box in the corner. */
    var callBig by mutableStateOf(true)
    /** In it, past the warning. */
    var inCall by mutableStateOf(false)
        private set
    var ringing by mutableStateOf<Ring?>(null)
    /** Handles in the open chat's call. */
    var callPeople by mutableStateOf<List<String>>(emptyList())
        private set
    /** Whose small frames the world would like (its live paintings), and where they go. */
    var callWant by mutableStateOf<List<String>>(emptyList())
    var onCallFrame: ((String, Int, Int, String) -> Unit)? = null

    /** A line to show briefly (errors, confirmations). */
    var notice: String? by mutableStateOf(null)

    /** The server needs a newer app: the version, and where to get it. Nothing else shows. */
    var update by mutableStateOf<Update?>(null)
        private set

    private fun newApi(base: String, token: String?) = Api(base, token) { o ->
        scope.launch(Dispatchers.Main) { update = Update(o.optString("min"), o.optString("download")) }
    }

    /** Someone Google vouches for who has no account yet: they pick a handle. */
    data class GoogleNew(val code: String, val verifier: String, val email: String, val suggestion: String)

    /** Does this server do "Continue with Google"? */
    var googleOn by mutableStateOf(false)
        private set
    var googleNew by mutableStateOf<GoogleNew?>(null)

    /** Ask the server whether this app is new enough (before signing in). */
    private fun checkVersion() = scope.launch {
        update = null
        googleOn = false
        try {
            api.get("/client")
            googleOn = api.get("/auth/options").optBoolean("google")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) { }
    }

    private var api = newApi(serverUrl, null)
    private var socket: PhoenixSocket? = null
    private var user: PhoenixSocket.Channel? = null
    private var chat: PhoenixSocket.Channel? = null

    init {
        store.adopt(serverUrl)
        store.known += serverUrl
        checkVersion()
        restore()
    }

    /** Pick up the session we have on this server, if we do. */
    private fun restore() {
        val saved = store.token(serverUrl)
        restoring = saved != null
        if (saved == null) return
        val server = serverUrl
        api.token = saved
        scope.launch {
            try {
                val all = api.get("/me")
                startSession(saved, Me.from(all.getJSONObject("user")))
                absorb(all)
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiError) {
                if (e.status == 401) store.setToken(server, null)
            } catch (e: Exception) {
                notice = "Can't reach the server."
            }
            restoring = false
        }
    }

    /** How the screen is drawn: clean, or at a console's resolution. */
    var look by mutableStateOf(Look.entries.firstOrNull { it.name == store.look } ?: Look.Clean)
        private set

    fun nextLook() {
        look = Look.entries[(look.ordinal + 1) % Look.entries.size]
        store.look = look.name
    }

    /** Choosing which sosh server to be on (`ServerScreen`), and asking one whether it is one. */
    var picking by mutableStateOf(false)

    /** Counts the world's starts: a new number is a new world view. */
    var worldRun by mutableStateOf(0)
        private set
    /** The world's page died (Android took its process): it can be restarted. */
    var worldStopped by mutableStateOf(false)

    fun restartWorld() {
        GameLog.add("restarting the world")
        worldStopped = false
        worldRun++
    }

    var checking by mutableStateOf(false)
        private set

    /** A server to pick: what to call it, its address, and whether we're signed in there. */
    data class Known(val name: String, val url: String, val signedIn: Boolean)

    fun knownServers(): List<Known> {
        val named = SERVERS.map { it.second }
        val rest = (store.known + serverUrl - named.toSet()).sorted()
        return SERVERS.map { (n, u) -> Known(n, u, store.token(u) != null) } +
            rest.map { Known(it.substringAfter("://"), it, store.token(it) != null) }
    }

    /**
     * Go to another sosh server, once it's answered that it is one. Where
     * we're signed in already, straight in; our session here is kept for
     * coming back.
     */
    fun setServer(typed: String) {
        val u = Api.address(typed)
        if (u == null) {
            notice = "That isn't a server address."
            return
        }
        if (u == serverUrl) {
            picking = false
            return
        }
        if (checking) return
        checking = true
        app.launch {
            val found = try {
                Api(u).get("/client").has("ok")
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiError) {
                // (one that needs a newer app says so once we're there)
                e.reason == "update_required"
            } catch (e: Exception) {
                null
            }
            checking = false
            when (found) {
                true -> switch(u)
                false -> notice = "There's no sosh at $u."
                null -> notice = "Can't reach $u."
            }
        }
    }

    private fun switch(url: String) {
        // answers still on their way are the old server's
        scope.cancel()
        scope = visit()
        forget()
        googleNew = null
        store.googleVerifier = null
        worldForm = null
        worldStopped = false
        GameLog.add("going to $url")
        loadingOlder = false
        sharing = false
        serverUrl = url
        store.server = url
        store.known += url
        api = newApi(url, null)
        picking = false
        checkVersion()
        restore()
    }

    /** The websocket address for the API's server. */
    fun socketUrl(): String {
        val ws = serverUrl.replaceFirst("https://", "wss://").replaceFirst("http://", "ws://")
        return "$ws/socket/websocket?vsn=2.0.0"
    }

    // -- signing in

    /** Run a call, putting any error in `notice`; true if it worked. */
    private suspend fun attempt(block: suspend () -> Unit): Boolean = try {
        block()
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: ApiError) {
        notice = e.message
        false
    } catch (e: Exception) {
        notice = "Can't reach the server."
        false
    }

    fun login(email: String, password: String, done: (String?) -> Unit) = scope.launch {
        try {
            signedIn(api.post("/auth/login", JSONObject().put("email", email).put("password", password)))
            done(null)
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiError) {
            done(e.reason)
            notice = e.message
        } catch (e: Exception) {
            notice = "Can't reach the server."
        }
    }

    /** Sign up: `done(true)` when a code was emailed. */
    fun register(email: String, handle: String, password: String, done: (Boolean) -> Unit) = scope.launch {
        attempt {
            val r = api.post("/auth/register", JSONObject().put("email", email).put("handle", handle).put("password", password))
            if (r.has("token")) signedIn(r) else done(true)
        }
    }

    fun confirm(email: String, code: String) = scope.launch {
        attempt { signedIn(api.post("/auth/confirm", JSONObject().put("email", email).put("code", code))) }
    }

    fun resend(email: String) = scope.launch {
        attempt { api.post("/auth/resend", JSONObject().put("email", email)) }
        notice = "If that address needs it, a new code is on its way."
    }

    fun forgot(email: String, done: () -> Unit) = scope.launch {
        if (attempt { api.post("/auth/forgot", JSONObject().put("email", email)) }) done()
    }

    fun reset(email: String, code: String, password: String) = scope.launch {
        attempt {
            signedIn(api.post("/auth/reset", JSONObject().put("email", email).put("code", code).put("password", password)))
        }
    }

    /**
     * Sign in with Google, in the browser (the server's
     * `SoshWeb.GoogleController`): it comes back to `sosh://signed-in` with a
     * code that's only good with the verifier we keep.
     */
    fun google(context: Context) {
        val flags = Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP
        val verifier = Base64.encodeToString(ByteArray(32).also { SecureRandom().nextBytes(it) }, flags)
        val challenge = Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()), flags)
        store.googleVerifier = verifier
        val url = Uri.parse("${serverUrl.trimEnd('/')}/auth/google?client=android&challenge=$challenge")
        try {
            context.startActivity(Intent(Intent.ACTION_VIEW, url))
        } catch (e: ActivityNotFoundException) {
            notice = "There's no browser to sign in with."
        }
    }

    /** The browser came back (or `uri` is nothing of ours). */
    fun googleBack(uri: Uri?) {
        if (uri?.scheme != "sosh" || uri.host != "signed-in" || me != null) return
        val verifier = store.googleVerifier ?: return
        store.googleVerifier = null
        val code = uri.getQueryParameter("code")
        if (code == null) {
            notice = Api.describe(uri.getQueryParameter("error") ?: "google_failed")
            return
        }
        scope.launch {
            attempt {
                val r = api.post("/auth/google", JSONObject().put("code", code).put("verifier", verifier))
                if (r.has("token")) signedIn(r)
                else googleNew = GoogleNew(code, verifier, r.optString("email"), r.optString("suggestion"))
            }
        }
    }

    fun googleHandle(handle: String) = scope.launch {
        val g = googleNew ?: return@launch
        attempt {
            val r = api.post("/auth/google", JSONObject().put("code", g.code).put("verifier", g.verifier).put("handle", handle))
            googleNew = null
            signedIn(r)
        }
    }

    private suspend fun signedIn(r: JSONObject) {
        val t = r.getString("token")
        store.setToken(serverUrl, t)
        api.token = t
        startSession(t, Me.from(r.getJSONObject("user")))
        absorb(api.get("/me"))
    }

    private fun startSession(t: String, m: Me) {
        token = t
        me = m
        connect()
    }

    fun logout() {
        val t = token
        val was = api
        app.launch { if (t != null) runCatching { was.delete("/auth/session") } }
        store.setToken(serverUrl, null)
        api = newApi(serverUrl, null)
        forget()
    }

    /** Whoever was signed in, off the screen. */
    private fun forget() {
        socket?.disconnect()
        socket = null
        user = null
        chat = null
        online = false
        token = null
        me = null
        place = null
        playing = null
        endCall()
        ringing = null
        callPeople = emptyList()
        held = null
        bag = emptyList()
        wallet = 0
        servers.clear()
        conversations.clear()
        messages.clear()
        members.clear()
        friends = Friends()
    }

    // -- live

    private fun connect() {
        socket?.disconnect()
        val s = PhoenixSocket(socketUrl() + "&token=" + token)
        s.onState = {
            if (online != it) GameLog.add(if (it) "connected" else "connection lost", bad = !it)
            online = it
        }
        socket = s
        val u = s.channel("user:${me!!.id}")
        u.onJoin = { absorb(it) }
        u.onError = { if (it.optString("reason") == "signed_out") logout() }
        u.on("servers") { refreshServers() }
        u.on("friends") { refreshFriends() }
        u.on("bag") { bag = bag(it.optJSONArray("bag")) }
        u.on("wallet") { wallet = it.optLong("wallet") }
        u.on("hold") { held = if (it.isNull("item")) null else it.optString("item") }
        u.on("character") { c -> me = me?.copy(character = c.optJSONObject("character") ?: JSONObject()) }
        u.on("dm") { refreshConversations() }
        u.on("gift") { p ->
            val from = p.optJSONObject("from")?.optString("handle") ?: "someone"
            notice = "@$from sent you a gift"
        }
        u.on("calling") { p -> if (!inCall) ringing = Ring(p.optString("place"), p.optString("from")) }
        u.on("removed") { p ->
            val id = p.optLong("server_id")
            if (place == Place.InServer(id)) open(null)
            refreshServers()
        }
        user = u
        s.connect()
        place?.let { open(it) }
    }

    /** Take in an "everything" answer (`Sosh.Me.everything/1`). */
    private fun absorb(all: JSONObject) {
        all.optJSONObject("user")?.let { me = Me.from(it) }
        all.optJSONArray("servers")?.let { setServers(it) }
        all.optJSONObject("friends")?.let { friends = Friends.from(it) }
        all.optJSONArray("conversations")?.let { setConversations(it) }
        all.optJSONArray("bag")?.let { bag = bag(it) }
        if (all.has("wallet")) wallet = all.optLong("wallet")
        all.optJSONObject("catalog")?.let { catalog = Catalog.from(it) }
        if (place == null) servers.firstOrNull { it.isMember }?.let { open(Place.InServer(it.id)) }
    }

    private fun setServers(a: JSONArray) {
        servers.clear()
        for (i in 0 until a.length()) servers.add(Server.from(a.getJSONObject(i)))
    }

    private fun setConversations(a: JSONArray) {
        conversations.clear()
        for (i in 0 until a.length()) conversations.add(Conversation.from(a.getJSONObject(i)))
    }

    fun refreshServers() = scope.launch { attempt { setServers(api.get("/servers").getJSONArray("servers")) } }
    fun refreshFriends() = scope.launch { attempt { friends = Friends.from(api.get("/friends")) } }
    fun refreshConversations() = scope.launch { attempt { setConversations(api.get("/dms").getJSONArray("conversations")) } }

    fun server(id: Long): Server? = servers.firstOrNull { it.id == id }

    // -- the chat pane

    /** Show a server's chat or a conversation (null: nothing). */
    fun open(p: Place?) {
        chat?.leave()
        chat = null
        place = p
        playing = null
        messages.clear()
        members.clear()
        callPeople = emptyList()
        val s = socket ?: return
        when (p) {
            null -> {}
            is Place.InServer -> {
                val ch = s.channel("server:${p.id}")
                ch.onJoin = { r -> setMessages(r.optJSONArray("messages")); calling(r.optJSONArray("call")) }
                ch.onError = { r -> notice = Api.describe(r.optString("reason")) }
                bindChat(ch)
                ch.on("members") { loadMembers() }
                ch.on("calls") { refreshServers() }
                ch.on("removed") { open(null); refreshServers() }
                chat = ch
                loadMembers()
            }
            is Place.WithPerson -> scope.launch {
                attempt {
                    val r = api.get("/dms/${p.handle}/messages")
                    val ch = s.channel("dm:${r.getLong("conversation_id")}")
                    ch.onJoin = { j -> setMessages(j.optJSONArray("messages")); calling(j.optJSONArray("call")) }
                    bindChat(ch)
                    chat = ch
                    setMessages(r.optJSONArray("messages"))
                }
            }
        }
    }

    private fun bindChat(ch: PhoenixSocket.Channel) {
        ch.on("message") { m -> upsert(Message.from(m)) }
        ch.on("call") { c -> calling(c.optJSONArray("people")) }
        ch.on("gift") { m -> upsert(Message.from(m), keepMine = true) }
        ch.on("deleted") { d -> messages.removeAll { it.id == d.optLong("id") } }
        ch.on("edited") { d ->
            change(d.optLong("id")) { it.copy(body = d.optString("body"), editedAt = d.optString("edited_at")) }
        }
        ch.on("reactions") { d -> change(d.optLong("id")) { it.copy(reactions = Reaction.list(d.optJSONArray("reactions"))) } }
        ch.on("pins") { d -> change(d.optLong("id")) { it.copy(pins = d.optInt("pins")) } }
        ch.on("embeds") { d -> change(d.optLong("id")) { it.copy(embeds = Embed.list(d.optJSONArray("embeds"))) } }
    }

    // -- calls (Sosh.Calls): the call itself is a web page (ui/CallPane.kt)

    private fun calling(a: JSONArray?) {
        callPeople = (0 until (a?.length() ?: 0)).map { a!!.optString(it) }
    }

    /** Open the call of `at` ("server:<id>", "dm:<id>"), or the open chat's. */
    fun startCall(at: String? = chat?.topic) {
        ringing = null
        if (call != null) { callBig = true; return }
        val u = user
        if (at == null || u == null) { notice = "Not connected."; return }
        u.push("call_ticket", JSONObject().put("place", at)) { status, r ->
            if (status == "ok") { callBig = true; call = Call(r.getString("ticket")) } else notice = Api.describe(r.optString("reason"))
        }
    }

    fun endCall() {
        call = null
        inCall = false
        callWant = emptyList()
    }

    /** Word from the call's page (`CallHost`). */
    fun callSaid(m: JSONObject) {
        if (call == null) return
        when (m.optString("say")) {
            "joined" -> inCall = true
            "left" -> { inCall = false; callWant = emptyList() }
            "frame" -> onCallFrame?.invoke(m.optString("handle"), m.optInt("w"), m.optInt("h"), m.optString("px"))
        }
    }

    private fun change(id: Long, f: (Message) -> Message) {
        val i = messages.indexOfFirst { it.id == id }
        if (i >= 0) messages[i] = f(messages[i])
    }

    /** Push `event` about a message to the open chat; `done` with the reply. */
    private fun act(event: String, payload: JSONObject, done: (JSONObject) -> Unit = {}) {
        val ch = chat
        if (ch == null) {
            notice = "Not connected."
            return
        }
        ch.push(event, payload) { status, r ->
            if (status == "ok") done(r) else notice = Api.describe(r.optString("reason"))
        }
    }

    fun editMessage(m: Message, body: String) =
        act("edit", JSONObject().put("id", m.id).put("body", body)) { r -> upsert(Message.from(r.getJSONObject("message")), keepMine = true) }

    /** Our `emoji` on `m`, or off it if it's there already. */
    fun react(m: Message, emoji: String) {
        val on = m.reactions.none { it.emoji == emoji && me?.id in it.users }
        act("react", JSONObject().put("id", m.id).put("emoji", emoji).put("on", on)) { r ->
            change(m.id) { it.copy(reactions = Reaction.list(r.optJSONArray("reactions"))) }
        }
    }

    /** A sign of `m` into our pockets, to place in the world. */
    fun pin(m: Message) = act("pin", JSONObject().put("id", m.id)) { r ->
        change(m.id) { it.copy(pins = r.optInt("pins")) }
        notice = "A sign of it is in your pockets: place it in the world."
    }

    private fun setMessages(a: JSONArray?) {
        messages.clear()
        for (i in 0 until (a?.length() ?: 0)) messages.add(Message.from(a!!.getJSONObject(i)))
    }

    /**
     * A message in (or changed). Broadcasts carry gifts sealed for
     * everyone; what we know of our own (what we sent, what we opened)
     * stays.
     */
    private fun upsert(m: Message, keepMine: Boolean = false) {
        val i = messages.indexOfFirst { it.id == m.id }
        if (i < 0) {
            messages.add(m)
            return
        }
        val old = messages[i]
        val gift = if (keepMine && old.gift?.item != null && m.gift != null)
            m.gift.copy(item = old.gift.item, count = old.gift.count) else m.gift
        messages[i] = m.copy(gift = gift ?: old.gift)
    }

    fun loadOlder() {
        val first = messages.firstOrNull() ?: return
        val ch = chat ?: return
        if (loadingOlder) return
        loadingOlder = true
        ch.push("history", JSONObject().put("before", first.id)) { status, r ->
            loadingOlder = false
            if (status == "ok") {
                val a = r.optJSONArray("messages") ?: return@push
                val older = (0 until a.length()).map { Message.from(a.getJSONObject(it)) }
                messages.addAll(0, older)
            }
        }
    }

    /** The shared cart playing in the chat, by key (one at a time). */
    var playing by mutableStateOf<String?>(null)

    /** A picture or cart going up to the open pane. */
    var sharing by mutableStateOf(false)
        private set

    /** Share a picture (or a .game.png) from the phone into the open pane. */
    fun share(uri: Uri) = scope.launch {
        if (chat == null) {
            notice = "Not connected."
            return@launch
        }
        sharing = true
        attempt {
            val (bytes, name) = withContext(Dispatchers.IO) { readShared(uri) }
            if (bytes == null) {
                notice = "That's over 8 MB."
            } else {
                val media = api.upload(bytes, name).getJSONObject("media")
                post("", media = media.getString("key"))
            }
        }
        sharing = false
    }

    /** Keep a picture from the phone without posting it: for a painting. */
    fun keep(uri: Uri) = scope.launch {
        sharing = true
        attempt {
            val (bytes, name) = withContext(Dispatchers.IO) { readShared(uri) }
            if (bytes == null) notice = "That's over 8 MB." else api.upload(bytes, name)
        }
        sharing = false
    }

    // Its bytes (null if over the server's 8 MB) and its file name.
    private fun readShared(uri: Uri): Pair<ByteArray?, String> {
        var name = "picture"
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
        }
        val max = 8 * 1024 * 1024
        val bytes = resolver.openInputStream(uri)?.use { input ->
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                out.write(buf, 0, n)
                if (out.size() > max) return Pair(null, name)
            }
            out.toByteArray()
        }
        return Pair(bytes, name)
    }

    /** Where something the server names by path (a picture's `url`) is. */
    fun resolve(path: String): String = serverUrl.trimEnd('/') + path

    /** Post to the open pane, with items for `giftTo` if given, or a picture we uploaded (`media`, its key). */
    fun post(body: String, giftItem: String? = null, giftCount: Int = 1, giftTo: String? = null, media: String? = null) {
        val payload = JSONObject().put("body", body)
        if (media != null) payload.put("media", media)
        if (giftItem != null && giftTo != null) {
            payload.put("gift", JSONObject().put("item", giftItem).put("count", giftCount).put("to", giftTo))
        }
        val ch = chat
        if (ch == null) {
            notice = "Not connected."
            return
        }
        ch.push("post", payload) { status, r ->
            if (status == "ok") upsert(Message.from(r.getJSONObject("message")))
            else notice = Api.describe(r.optString("reason"))
        }
    }

    /** Send items to someone directly (a DM carrying them). */
    fun giftDirect(handle: String, item: String, count: Int, note: String) = scope.launch {
        attempt {
            api.post(
                "/dms/$handle/messages",
                JSONObject().put("body", note).put("gift", JSONObject().put("item", item).put("count", count).put("to", handle)),
            )
            notice = "Sent $count $item to @$handle."
            refreshConversations()
        }
    }

    fun claim(m: Message) = settle(m, "claim")
    fun cancel(m: Message) = settle(m, "cancel")

    private fun settle(m: Message, how: String) = scope.launch {
        attempt {
            val r = api.post("/messages/${m.id}/$how").getJSONObject("message")
            upsert(Message.from(r))
            val g = Message.from(r).gift
            if (how == "claim" && g?.item != null) notice = "${g.count} ${g.item}: in your bag."
        }
    }

    fun deleteMessage(m: Message) = scope.launch { attempt { api.delete("/messages/${m.id}") } }

    // -- servers and members

    fun loadMembers() {
        val p = place as? Place.InServer ?: return
        scope.launch {
            attempt {
                val a = api.get("/servers/${p.id}/members").getJSONArray("members")
                members.clear()
                for (i in 0 until a.length()) members.add(Member.from(a.getJSONObject(i)))
            }
        }
    }

    fun join(s: Server) = scope.launch {
        attempt {
            val status = api.post("/servers/${s.id}/join").optString("status")
            notice = if (status == "member") "Joined ${s.name}." else "Asked to join ${s.name}: someone there has to let you in."
            setServers(api.get("/servers").getJSONArray("servers"))
            if (status == "member") open(Place.InServer(s.id))
        }
    }

    fun leave(s: Server) = scope.launch {
        attempt {
            api.post("/servers/${s.id}/leave")
            if (place == Place.InServer(s.id)) open(null)
            setServers(api.get("/servers").getJSONArray("servers"))
        }
    }

    fun memberAction(s: Server, handle: String, action: String, role: String? = null) = scope.launch {
        attempt {
            val body = JSONObject()
            role?.let { body.put("role", it) }
            api.post("/servers/${s.id}/members/$handle/$action", body)
            loadMembers()
        }
    }

    fun invite(s: Server, handle: String) = scope.launch {
        if (attempt { api.post("/servers/${s.id}/invite", JSONObject().put("handle", handle)) }) notice = "Invited @$handle."
    }

    /** The world whose settings are open (null: a new one is being made). */
    var worldForm: Server? = null

    /** Make a world of our own, and go to it. */
    fun createServer(name: String, description: String, policy: String, kind: String, done: () -> Unit) = scope.launch {
        attempt {
            val s = api.post(
                "/servers",
                JSONObject().put("name", name).put("description", description).put("policy", policy).put("kind", kind),
            ).getJSONObject("server")
            setServers(api.get("/servers").getJSONArray("servers"))
            open(Place.InServer(s.getLong("id")))
            notice = "Made ${s.optString("name")}."
            done()
        }
    }

    fun updateServer(s: Server, name: String, description: String, policy: String, calls: Boolean, done: () -> Unit) = scope.launch {
        attempt {
            api.patch("/servers/${s.id}", JSONObject().put("name", name).put("description", description).put("policy", policy).put("calls", calls))
            setServers(api.get("/servers").getJSONArray("servers"))
            done()
        }
    }

    // -- friends

    fun addFriend(handle: String) = scope.launch {
        attempt {
            val st = api.post("/friends", JSONObject().put("handle", handle.trim().removePrefix("@"))).optString("status")
            notice = if (st == "accepted") "You're friends now." else "Asked @$handle."
            friends = Friends.from(api.get("/friends"))
        }
    }

    fun acceptFriend(handle: String) = scope.launch {
        attempt { api.post("/friends/$handle/accept"); friends = Friends.from(api.get("/friends")) }
    }

    fun removeFriend(handle: String) = scope.launch {
        attempt { api.delete("/friends/$handle"); friends = Friends.from(api.get("/friends")) }
    }

    // -- you

    /**
     * Move bag slot `a` to `b` (sorting it): onto a stack of the same thing
     * as far as it goes (bags of marbles pour together), else they swap.
     * A swap shows straight away; the server's answer, which tells the
     * game too, has the last word, and it's put back if it says no.
     */
    fun bagMove(a: Int, b: Int) {
        val before = bag
        if (a == b || a !in before.indices || b !in before.indices) return
        val x = before[a]
        val y = before[b]
        val pours = x != null && y != null && (x.item == y.item || (x.marbles != null && y.marbles != null))
        if (!pours) bag = before.toMutableList().also { it[a] = y; it[b] = x }
        bagOp(JSONObject().put("move", JSONArray().put(a).put(b)), before)
    }

    /** Take `n` off the stack in `slot` into an empty pocket (a bag of marbles splits in two). */
    fun bagSplit(slot: Int, n: Int) = bagOp(JSONObject().put("split", JSONArray().put(slot).put(n)), bag)

    /** Set the whole stack in `slot` down in the world, at our feet (we have to be in it). */
    fun bagDrop(slot: Int) = bagOp(JSONObject().put("drop", slot), bag)

    private fun bagOp(p: JSONObject, before: List<Slot?>) {
        val u = user ?: return
        u.push("bag", p) { status, r ->
            if (status == "ok") {
                bag = bag(r.optJSONArray("bag"))
            } else {
                bag = before
                notice = Api.describe(r.optString("reason"))
            }
        }
    }

    /** Empty the bag of marbles in `slot` into the wallet. */
    fun deposit(slot: Int) = walletAction(JSONObject().put("deposit", slot))

    /** Every bag of marbles in the pockets, into the wallet. */
    fun depositAll() = bag.forEachIndexed { i, s -> if (s?.marbles != null) deposit(i) }

    /** Take `n` marbles out of the wallet into the pockets. */
    fun withdraw(n: Long) = walletAction(JSONObject().put("withdraw", n))

    private fun walletAction(p: JSONObject) {
        val u = user ?: return
        u.push("wallet", p) { status, r ->
            if (status == "ok") {
                bag = bag(r.optJSONArray("bag"))
                wallet = r.optLong("wallet")
            } else {
                notice = Api.describe(r.optString("reason"))
            }
        }
    }

    /** Put `item` in hand in the world; the game says back what it took. */
    fun hold(item: String) {
        held = item
        user?.push("hold", JSONObject().put("item", item))
    }

    fun saveCharacter(c: JSONObject, done: () -> Unit) = scope.launch {
        attempt {
            val r = api.put("/me/character", JSONObject().put("character", c))
            me = Me.from(r.getJSONObject("user"))
            done()
        }
    }
}
