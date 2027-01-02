package app.sosh.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.sosh.AppState
import app.sosh.Place
import app.sosh.data.Member
import app.sosh.data.Server

/** A page behind the rail: the plastic bar with the way back, then its content. */
@Composable
fun Page(title: String, back: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().ground().systemBarsPadding().imePadding().padding(start = 10.dp, end = 10.dp, top = 8.dp)) {
        Row(
            Modifier.fillMaxWidth().height(60.dp).plastic().padding(horizontal = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            PlasticButton(back, Modifier.size(46.dp)) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "back", Modifier.size(22.dp)) }
            Text(title, color = TextMain, fontSize = 20.sp, fontWeight = FontWeight.ExtraBold)
        }
        Spacer(Modifier.height(6.dp))
        content()
    }
}

/** Every server: enter the ones we're in, ask to join the rest. */
@Composable
fun ExploreScreen(app: AppState, back: () -> Unit, make: () -> Unit) = Page("Servers", back) {
    LaunchedEffect(Unit) { app.refreshServers() }
    LazyColumn(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            PlasticButton(make, Modifier.fillMaxWidth().height(50.dp), tone = Tone.Green) {
                Text("Make your own", fontWeight = FontWeight.ExtraBold, fontSize = 15.sp)
            }
        }
        items(app.servers, key = { it.id }) { s ->
            Surface(color = Panel, shape = RoundedCornerShape(12.dp)) {
                Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(s.name, fontWeight = FontWeight.Bold)
                        Text(s.description, color = TextDim, fontSize = 13.sp)
                        Text(
                            "${s.members} members · " + when (s.policy) {
                                "open" -> "anyone can join"
                                "friends" -> "the owner's friends join, others ask"
                                else -> "join by approval"
                            },
                            color = TextDim, fontSize = 12.sp,
                        )
                    }
                    when (s.status) {
                        "member" -> Button({ app.open(Place.InServer(s.id)); back() }) { Text("Open") }
                        "pending" -> Text("asked", color = TextDim)
                        "banned" -> Text("banned", color = Bad)
                        "invited" -> Button({ app.join(s) }) { Text("Accept") }
                        else -> OutlinedButton({ app.join(s) }) { Text(if (s.policy == "open") "Join" else "Ask") }
                    }
                }
            }
        }
    }
}

/** Who can come in, as the server calls it, on a button, and at length. */
private val policies = listOf(
    Triple("open", "Anyone", "Public: anyone can join, or fly in by airship."),
    Triple("friends", "Friends", "Your friends can join or fly in; anyone else has to ask."),
    Triple("approval", "By asking", "Private: everyone has to ask, and only members can fly in."),
)

/** Make a world (`s` null), or change one of ours. */
@Composable
fun WorldScreen(app: AppState, s: Server?, back: () -> Unit) = Page(if (s == null) "Make a world" else "World settings", back) {
    var name by rememberSaveable { mutableStateOf(s?.name ?: "") }
    var about by rememberSaveable { mutableStateOf(s?.description ?: "") }
    var policy by rememberSaveable { mutableStateOf(s?.policy ?: "open") }
    var kind by rememberSaveable { mutableStateOf("sea") }
    var calls by rememberSaveable { mutableStateOf(s?.calls ?: true) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 8.dp)) {
        PaperCard(Modifier.fillMaxWidth()) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (s == null) {
                    Text(
                        "Your own universe of islands, with its own chat. It joins the grid next to the others, so airships can fly there.",
                        color = InkDim, fontSize = 13.sp,
                    )
                }
                Field("name", name, { name = it.take(32) }, KeyboardOptions(imeAction = ImeAction.Next))
                Field("what it's about (or nothing)", about, { about = it.take(200) }, KeyboardOptions(imeAction = ImeAction.Done))
                Label("who can come in", color = InkFaint)
                Choices(policies.map { it.first to it.second }, policy) { policy = it }
                Text(policies.first { it.first == policy }.third, color = InkDim, fontSize = 13.sp)
                if (s == null) {
                    Label("under its islands", color = InkFaint)
                    Choices(listOf("sea" to "The sea", "land" to "Wild land"), kind) { kind = it }
                } else {
                    Label("voice and video calls", color = InkFaint)
                    Choices(listOf("on" to "On", "off" to "Off"), if (calls) "on" else "off") { calls = it == "on" }
                    Text(
                        if (calls) "Any member can join. People in a call can see each other's IP address." else "Nobody can call here. Turning them off ends a call that's on.",
                        color = InkDim, fontSize = 13.sp,
                    )
                }
                PlasticButton(
                    {
                        if (s == null) app.createServer(name.trim(), about.trim(), policy, kind, back)
                        else app.updateServer(s, name.trim(), about.trim(), policy, calls, back)
                    },
                    Modifier.fillMaxWidth().height(52.dp), tone = Tone.Orange,
                ) { Text(if (s == null) "Make it" else "Save", fontWeight = FontWeight.ExtraBold, fontSize = 16.sp) }
            }
        }
    }
}

/** A few buttons, one of them on. */
@Composable
private fun Choices(all: List<Pair<String, String>>, on: String, pick: (String) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        all.forEach { (value, label) ->
            PlasticButton({ pick(value) }, Modifier.weight(1f), tone = if (value == on) Tone.Green else Tone.Plastic) {
                Text(label, fontWeight = FontWeight.Bold, fontSize = 14.sp, maxLines = 1)
            }
        }
    }
}

@Composable
fun FriendsScreen(app: AppState, back: () -> Unit, dm: (String) -> Unit) = Page("Friends", back) {
    var handle by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { app.refreshFriends() }
    Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(
            handle, { handle = it.filter { c -> c.isLetterOrDigit() || c == '_' || c == '@' }.take(17) },
            Modifier.weight(1f), label = { Text("add by handle") }, singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
        )
        Spacer(Modifier.width(8.dp))
        Button({ if (handle.isNotBlank()) { app.addFriend(handle); handle = "" } }) { Text("Add") }
    }
    val f = app.friends
    LazyColumn(Modifier.padding(horizontal = 12.dp)) {
        if (f.incoming.isNotEmpty()) item { Section("Asking you") }
        items(f.incoming) { p ->
            PersonRow(p.handle) {
                TextButton({ app.acceptFriend(p.handle) }) { Text("Accept") }
                TextButton({ app.removeFriend(p.handle) }) { Text("Decline", color = Bad) }
            }
        }
        item { Section("Friends") }
        if (f.friends.isEmpty()) item { Text("No one yet: add someone by their handle.", color = TextDim) }
        items(f.friends) { p ->
            PersonRow(p.handle) {
                TextButton({ dm(p.handle) }) { Text("Message") }
                TextButton({ app.removeFriend(p.handle) }) { Text("Remove", color = TextDim) }
            }
        }
        if (f.outgoing.isNotEmpty()) item { Section("You asked") }
        items(f.outgoing) { p ->
            PersonRow(p.handle) { TextButton({ app.removeFriend(p.handle) }) { Text("Withdraw", color = TextDim) } }
        }
    }
}

@Composable
private fun Section(title: String) {
    Text(title, color = TextDim, fontSize = 13.sp, modifier = Modifier.padding(top = 16.dp, bottom = 4.dp))
}

@Composable
private fun PersonRow(handle: String, actions: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("@$handle", color = handleColor(handle), modifier = Modifier.weight(1f))
        actions()
    }
}

/**
 * The bag. Tap something to send it to someone: in the chat that's open
 * (everyone sees the gift, only they can open it) or straight to a friend.
 */
@Composable
fun BagScreen(app: AppState, back: () -> Unit) = Page("Pockets", back) {
    var picked by remember { mutableStateOf<String?>(null) }
    var toFriend by remember { mutableStateOf<String?>(null) }
    Text(
        "Drag to sort your pockets, hold one for more. Tap something to send it to someone: they open it from the chat.",
        color = TextDim, fontSize = 13.sp, modifier = Modifier.padding(12.dp),
    )
    WalletRow(app, Modifier.padding(horizontal = 12.dp).paper().padding(12.dp))
    val drag = remember { PocketDrag() }
    drag.onDrop = { from, to -> if (to is PocketDrag.Target.Pocket) app.bagMove(from, to.i) }
    var origin by remember { mutableStateOf(Offset.Zero) }
    Box(Modifier.fillMaxWidth().weight(1f).onGloballyPositioned { origin = it.positionInRoot() }) {
        Box(Modifier.padding(4.dp).fillMaxWidth().paper().padding(12.dp)) {
            Box(Modifier.background(PaperDeep, RoundedCornerShape(18.dp)).padding(horizontal = 6.dp, vertical = 12.dp)) {
                PocketGrid(app, drag, app.held, { i -> app.bag.getOrNull(i)?.let { picked = it.item } }) { i ->
                    listOf(PocketAction("Send") { app.bag.getOrNull(i)?.let { picked = it.item } })
                }
            }
        }
        DragGhost(app.bag, drag, origin)
    }
    picked?.let { item ->
        AlertDialog(
            onDismissRequest = { picked = null },
            title = { Text("Send $item") },
            text = {
                Column {
                    val slot = app.bag.indexOfFirst { it?.item == item }
                    if (app.bag.getOrNull(slot)?.marbles != null) {
                        TextButton({ app.deposit(slot); picked = null }) { Text("Put them in your wallet") }
                    }
                    val here = app.place
                    if (here != null) {
                        Text("In the chat that's open:", color = TextDim)
                        TextButton({ toFriend = null; picked = null; giftHere = item }) {
                            Text(
                                when (here) {
                                    is Place.InServer -> "${app.server(here.id)?.name ?: "this server"} (pick who)"
                                    is Place.WithPerson -> "@${here.handle}"
                                }
                            )
                        }
                    }
                    Text("Or straight to a friend:", color = TextDim)
                    if (app.friends.friends.isEmpty()) Text("No friends yet.", color = TextDim)
                    app.friends.friends.forEach { f ->
                        TextButton({ toFriend = f.handle }) { Text("@${f.handle}") }
                    }
                }
            },
            confirmButton = { TextButton({ picked = null }) { Text("Cancel") } },
        )
    }
    toFriend?.let { handle ->
        val item = picked ?: return@let
        CountDialog(app, item, "@$handle", { toFriend = null; picked = null }) { n ->
            app.giftDirect(handle, item, n, "@$handle")
            toFriend = null
            picked = null
        }
    }
    giftHere?.let { item -> GiftSheet(app, item) { giftHere = null; back() } }
}

// which item the bag is sending into the open chat (GiftSheet takes over)
private var giftHere by mutableStateOf<String?>(null)

@Composable
private fun CountDialog(app: AppState, item: String, to: String, close: () -> Unit, send: (Int) -> Unit) {
    val max = app.bag.filterNotNull().filter { it.item == item }.sumOf { it.count }
    var n by remember { mutableStateOf(1) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("$item for $to") },
        text = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton({ if (n > 1) n-- }) { Text("−") }
                Text("$n of $max")
                TextButton({ if (n < max) n++ }) { Text("+") }
            }
        },
        confirmButton = { Button({ send(n) }, enabled = n in 1..max) { Text("Send") } },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

/**
 * A server's members, and those waiting to get in for whoever may let
 * them. Tap someone to act on them, as far as your role allows.
 */
@Composable
fun MembersScreen(app: AppState, back: () -> Unit, settings: () -> Unit) {
    val s = serverFor(app) ?: run { back(); return }
    LaunchedEffect(s.id) { app.loadMembers() }
    var acting by remember { mutableStateOf<Member?>(null) }
    var inviting by remember { mutableStateOf(false) }
    Page("${s.name}: members", back) {
        Row(Modifier.padding(horizontal = 12.dp)) {
            if (s.can("invite")) TextButton({ inviting = true }) { Text("Invite") }
            if (s.can("manage_server")) TextButton(settings) { Text("Settings") }
            Spacer(Modifier.weight(1f))
            if (s.role != "owner") TextButton({ app.leave(s); back() }) { Text("Leave", color = Bad) }
        }
        LazyColumn(Modifier.padding(horizontal = 12.dp)) {
            val groups = app.members.groupBy { it.status }
            for ((status, title) in listOf("pending" to "Waiting to get in", "invited" to "Invited", "member" to "Members", "banned" to "Banned")) {
                val list = groups[status] ?: continue
                item { Section("$title — ${list.size}") }
                items(list, key = { it.person.id }) { m ->
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("@${m.person.handle}", color = handleColor(m.person.handle), modifier = Modifier.weight(1f))
                        if (m.role != "member") Text(m.role, color = Accent, fontSize = 12.sp)
                        if (m.person.id != app.me?.id) TextButton({ acting = m }) { Text("…") }
                    }
                }
            }
        }
    }
    acting?.let { m -> MemberActions(app, s, m) { acting = null } }
    if (inviting) HandleDialog("Invite to ${s.name}", { inviting = false }) { app.invite(s, it); inviting = false }
}

@Composable
private fun MemberActions(app: AppState, s: Server, m: Member, close: () -> Unit) {
    val h = m.person.handle
    AlertDialog(
        onDismissRequest = close,
        title = { Text("@$h") },
        text = {
            Column {
                Text("${m.status}, ${m.role}", color = TextDim)
                if (m.status == "pending" && s.can("approve")) {
                    TextButton({ app.memberAction(s, h, "approve"); close() }) { Text("Let them in") }
                    TextButton({ app.memberAction(s, h, "reject"); close() }) { Text("Turn down") }
                }
                if (m.status == "member" && s.can("set_roles")) {
                    val ranks = listOf("member", "moderator", "admin")
                    val mine = listOf("member", "moderator", "admin", "owner").indexOf(s.role)
                    ranks.filterIndexed { i, r -> i < mine && r != m.role }.forEach { r ->
                        TextButton({ app.memberAction(s, h, "role", r); close() }) { Text("Make $r") }
                    }
                }
                if (m.status == "member" && s.can("kick")) TextButton({ app.memberAction(s, h, "kick"); close() }) { Text("Kick", color = Bad) }
                if (m.status != "banned" && s.can("ban")) TextButton({ app.memberAction(s, h, "ban"); close() }) { Text("Ban", color = Bad) }
                if (m.status == "banned" && s.can("ban")) TextButton({ app.memberAction(s, h, "unban"); close() }) { Text("Unban") }
                HorizontalDivider()
                TextButton({ app.addFriend(h); close() }) { Text("Add friend") }
            }
        },
        confirmButton = { TextButton(close) { Text("Close") } },
    )
}

@Composable
fun HandleDialog(title: String, close: () -> Unit, done: (String) -> Unit) {
    var h by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(title) },
        text = { OutlinedTextField(h, { h = it.removePrefix("@").take(16) }, label = { Text("handle") }, singleLine = true) },
        confirmButton = { Button({ if (h.isNotBlank()) done(h) }) { Text("OK") } },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

@Composable
fun Centered(text: String) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(text, color = TextDim, style = MaterialTheme.typography.bodyLarge)
    }
}
