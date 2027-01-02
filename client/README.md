# sosh client

The sosh frontend is a [Petrichor64](../../petrichor64) game. The same scripts run as
a desktop app and in the browser, and all UI (connect screen, chat, name tags,
speech bubbles, buttons) is drawn in-engine on the `gui` layer, so the two builds
behave identically.

```
client/
  scripts/   Lua (silt): main (app, network), tools (keys, pointer), hud, phx,
             avatar, world, blocks, farm, carry, furniture, ships (and
             helpers), wild (the wilderness), woods (trees, rocks, mushrooms,
             sails: blocks drawn as models), light (the sun, sky and haze by
             the time of day), bag, ui, util
  assets/    generated models (.glb) and tile textures
  faces/     the players' faces, 128x96 pngs: edit them in any paint program,
             then `just assets`
  tools/     gen_assets.py — regenerates assets/; gen_character.py — the player,
             their clothes, hair and hats (draw_faces.py drew the first faces)
  icon.png   cart icon (required by `pack`)
  justfile   build/run recipes
```

## Running

Needs a Petrichor64 engine with the **`ws`** feature, which provides
`conn("ws://…")`. The web build always has it. For desktop, build it with
`just engine`. The `chor`/`petrichor64` binary in `~/.cargo/bin` predates it.

```sh
just engine        # desktop engine with websockets (once)
just db            # Postgres for the world, on :5442
just serve         # Phoenix on :4000, in another terminal (container if no local mix)
just desktop       # the desktop app (desktop/), the game inside it; it starts on
                   # https://sosh.makeavoy.com, its server button changes that
SOSH_GAME=$PWD/client just desktop   # with the game from here, not the server
```

The recipes run from the repo root or `client/`. Containers use podman if it's
installed, otherwise docker (`CTR=docker` to choose). On macOS (Docker
Desktop) the server container publishes :4000 and reaches Postgres at
`host.docker.internal` instead of sharing the host network.

Web (served by Phoenix from `server/priv/static/`):

```sh
just web           # build the wasm engine + pack the game into priv/static
just serve         # open http://localhost:4000
```

The page is sosh's own, `client/web/index.html`: one `<petrichor-64>`
element (the engine's `web/petrichor64-element.js`) filling the window,
running `/game.game.png` with the `open` policy, plus sosh's scripts beside
it: `gamepad.js` (controllers, off in the Android app), `recover.js` (a lost
GPU), `bridge.js` (the page's side of the game: shared carts over the chat,
pictures into it, the screen name, `soshCall` and the element's `call` and
`title` events). `just web-engine` (and the root `Containerfile`, the same
steps) builds the engine with `trunk build --release` in the engine checkout,
copies its `web/dist/` into `server/priv/static/`, then puts sosh's
`index.html` over the engine's stock page and copies the scripts in; the one
patch left is `import "/bridge-worker.js";` at the top of the engine's
`worker.js`, which gives the game's `conn` its line to the page. The engine
itself is untouched. A shared cart's page (`/play/<key>`) is separate: the
server writes it (`SoshWeb.PlayController`) and `play.js` starts the engine
on it directly.

To try the book in a browser, open http://localhost:4000, sign in, and call
the game from the console (calls made before the game has loaded wait for
it):

```js
soshCall("book_open")            // the book opens; book_close() shuts it
soshCall("book_search", "cloth") // filter the index ("" clears it)
soshCall("book_show", "bed")     // that recipe
soshCall("book_mode", true)      // the book-only screen (leaves the world); false: back
document.querySelector("petrichor-64").addEventListener("call", (e) => console.log(e.detail))
                                 // what the game calls back: {name: "book", args: ["open"]}, book_step
```

After a script or asset change, rerun `just pack` (web) or reload the desktop
client (Super+R). The client needs the engine at the commit pinned in the Containerfile (`feat/call` for now). The
recipes use the `~/projects/petrichor64-ws` worktree of it if that exists,
else `~/projects/petrichor64`; set `P64=/path/to/petrichor64` to override.

## Hosted by the desktop app

The desktop app (`desktop/`) runs this game as a Petrichor64 instance in its
world pane. It talks to the game over the engine's host channel
(`host.recv`), in `scripts/hosted.lua`: `session <socket url> <token> <user
id> <server id>` signs the game in as the app's session and takes it into
that server, and `enter <server id>` moves it to another. Hosted, the game
is `APP.embedded`, as in the Android app's world view: the app has the chat,
the creator and the way home. Where nothing hosts it (`chor`, the web),
`host` is nil or silent and nothing changes.

### The book's calls

The apps drive the book (`scripts/book.lua`) with the engine's host calls
(Petrichor64's `guide/call.md`: `Instance::call` in Rust, `el.call(name,
...args)` on the web), which call these globals by name before the next
`loop()`:

| Call | What it does |
|---|---|
| `book_open()` | opens the book |
| `book_close()` | shuts it |
| `book_search(text)` | filters the index by `text` (back to the index if a recipe is open); `""` clears it |
| `book_show(item)` | opens that item's recipe, opening the book if it's shut |
| `book_mode(on)` | `true`: the screen with only the book, out of any world (a session signs in but never enters a server); `false`: back to the usual screens |

The game calls back with `host.call` (`Instance::calls`, or the element's
`call` event with `detail` `{name, args}`), when there's a host:

| Call | When |
|---|---|
| `book("open" \| "closed")` | the book opened or shut (it shuts while a station opened from it is up, and opens again after) |
| `book_step(recipe, spread)` | what's showing changed: the recipe's item and its spread (0 the overview, then one per step); `""` and `0` on the index |

`/call <name> [args]` in chat makes the same five calls by hand, e.g.
`/call book_search cloth`, `/call book_show bed`, `/call book_mode true`.

## The world

The world is a grid of **universes**. Each is 96×96 blocks of floating
islands, over the sea or over wild land far below. Universe (0, 0) is the
plaza; (1, 0) lies east of it. A universe with nobody in it sleeps: crops
stop ticking (and catch up the moment someone arrives), empty ships fly
home, and a universe whose ship has flown away builds another.

**Airships** are blocks that fly together: a hull, a deck with rails, a
helm at the stern and a balloon on four masts. One docks by each
universe's home island, its side to the shore; step aboard amidships,
where the rail is open. Anyone at the helm steers it. It only turns about
the vertical, and it can't fly through islands or other ships. Everyone on
deck moves with it. A ship is built like anything else: put blocks on it
(deck, hull, balloon, rail and helm blocks come from digging one, and new
players start with some deck), set chests and furniture down on it.
Whatever's aboard flies with it. Fly one off the edge
of the universe and it crosses into the neighbour on that side, everyone
and everything aboard, if the grid has one; if not, the ship stops there.

Your **bag** goes by your name and follows you between universes. Digging
fills it and building spends from it. New players start with wood, stone,
path, deck and two pots.

**Things are made from recipes**, in **the book** (O, or the book button
on the right): an index you can search by typing, and for each thing its
steps, one a spread, what you need first coming first (anything your bag
already has enough of is skipped). Each step says what goes in, where it's
done, the gesture and what comes out, and whether it's ready: the bag has
it and you're near the station (the server says which you're near). "Do
it" does a hand step there and then; a station step opens the station,
and when it's made the book comes back on the next step. The book opens
again where you left off (your recipes in progress follow you between
devices). **Stations** (veneer, bench, spinning wheel, loom) are furniture:
click one in reach to open its screen. Pick a tool along the top (the
bench saws and assembles), drag what goes in from the bag (or tap a slot),
then draw the gesture on the work: a long stroke along the block at the
veneer, a cut square across the plank at the bench, once round the
spinning wheel, back and forth across the loom. Each go makes a batch
(4 planks from 4 wood, 4 posts from 2 planks, 2 yarn from 4 wool, 2 cloth
from 4 yarn) and a cleaner stroke makes more of it, half at worst. What's made flies to the bag. Furniture too big for a bag asks
whether to build it there (aim it like placing, R turns it) or carry it.

**Furniture**: chests, drawers, dressers, table, stool, chair, sofa,
bookshelf, lamp, wardrobe, bed, doors, the stations. Click a stool, chair,
sofa or rock with the walk tool to sit on it; moving gets you up. Chests,
drawers, dressers, bookshelves and wardrobes hold things. Most furniture
stays whole: carry it (one thing at a time) to move it. Drawers and stools
pack into the bag when empty. Dressers and wardrobes are heavy (so are sofas
and bookshelves) and take two to lift: another player, or a golem
of your own. Digging furniture breaks
it: half of what it was made of comes back, and everything it held. Whatever
doesn't fit in your bag is left in a sack. Clicking empty furniture with the
walk tool offers to **break** it for three quarters of its parts (the button
on the right does it for what you hold). Blueprints laid out before recipes
still stand as scaffolding: click one to take it down and get back what was
put in. Holding something heavy alone pins you where you stand until a
second carrier takes hold: put it down or break it.

**Sails** are canvas blocks (4 from a cloth, by hand). They're cut to fit:
one with nothing over it and nothing beside it on one side is a triangle, so
a stair of them against a mast is a taut sail. **Rocks** are 2 stone, by
hand. **Mushrooms** grow in the wilderness: chanterelles, porcini and young
ink caps can be eaten, fly agarics and moonshrooms are for looking at.

**Sheep** wander the islands. Click one in reach with the walk tool to
shear it for wool (it grows back); spin the wool into yarn, weave the yarn
into cloth.

## Controls

- **1–5**: tool. **Walk** clicks a block to walk onto it (a dashed ring
  shows where under the pointer; a click drops a ring that stays until you
  get there), furniture to open it (a station's screen, or an offer to
  break empty furniture), a sheep to shear it, and a ship's helm to take
  it. **Dig**
  queues blocks (up to 10, outlined; click one again to take it off): you
  walk over beside each in turn and dig it into your bag. It breaks
  furniture and takes scaffolding down (everything put in comes back).
  Walking (the keys, or a walk click) drops the queue.
  **Build** places what's picked from the bag on the outlined face. Press
  and drag to draw a line of blocks: straight along any axis or a perfect
  diagonal (a stair, if it climbs), shown in scaffolding until you let go
  (up to 16 blocks, within reach and what the bag holds).
  **Plant** plants carrots on grass or dirt, or picks them once ripe.
  **Carry** lifts a pot, a cow or furniture over your head and puts it
  down on a face. The toolbar at the bottom does the same.
- **Z / X**: what the build tool uses.
  **R** turns furniture. A green outline shows where they'll
  go.
- **O**: the book (type to search, left/right turn the pages, Esc closes
  it). `/book` in chat does the same, and `/call <name> [args]` makes the
  calls an app makes (`book_open`, `book_close`, `book_search`,
  `book_show`, `book_mode`; see "The book's calls").
- **I**: the bag. With furniture open, click a bag slot to put that stack
  in and a furniture slot to take it out. Otherwise clicking a slot picks
  it to build with. **Esc** closes it.
- **Golems** are made from the book and wake where they're placed. Click
  yours for its pockets, and to have it follow, wait or pack up. Clay ones
  (by hand, from clay, dirt and grass) lose the thread now and then; the
  porcelain, stone and metal ones need runes from a rune table, and a kiln.
  One that follows comes along everywhere, the wilderness included, where
  it can be killed: it leaves what it held and most of its parts.
- **Paintings** are made blank at the bench. Put one on the floor and it
  stands on an easel; put it against a wall and it hangs there. Click it to
  pick one of your pictures or gifs, or to add a new one:
  it shows that for good, in the bag too, till you break it for its parts.
  Pick **me, live** and it's your window instead: whoever's in a call with
  you sees you on it, moving; to anyone else it's blank, with your name.
- **call** (on the web; the apps have their own button) opens this server's
  voice and video call over the game, and so does `/voice`.
- **H**: holding one end of something heavy, ask your nearest golem for
  the other. Clicking it with the carry tool does the same.
- **B**: take the helm you're standing at, or let go of it. At the helm,
  **W / S** drive the ship ahead and astern, **A / D** turn it, and
  **Space / C** climb and sink.
- **WASD / arrows**: walk. One block is a step up, two is a wall.
- **7–0**: emote (wave, dance, jump, cheer). The buttons on the right do the
  same.
- **Enter**: chat (Enter sends, Esc cancels). What's said in the world is a
  bubble over the speaker and is read out in their voice, Animal Crossing
  style, to anyone within 16 blocks, louder the nearer (`scripts/voice.lua`,
  on sound-chor's `speech.lua`).
- **F**: your look (the character creator). **G**: put down what you
  carry (one cell ahead), let go of the helm, or sit and stand.
- **Q/E, right-drag, or drag the world**: orbit the camera. **Scroll**: zoom.
  Clicks on the world act when let go, so a drag never digs or walks.
- **A controller**, laid out like an Xbox one (`client/web/gamepad.js` in
  the browser, natively in the app): left stick or d-pad walk and steer
  (the arrow keys), right stick and the bumpers turn the camera, A takes
  the helm or lets go, B closes what's open, X is pose (G), Y the bag, the
  triggers climb and sink at a helm, view (back) asks a helper, menu
  (start) opens the book, and the sticks' clicks change what the tool
  uses (Z/X). With the book open it only turns the pages and shuts it.
- **Heights**: a block at z fills z..z+1 to the game and the server, but
  the engine draws it centred on z, so every entity and the camera are
  drawn half a block lower to match (`DRAW_DZ`, `scripts/util.lua`).

### Chat, pictures and shared games

On a wide screen the server's chat is a column on the right
(`scripts/chatpane.lua`), as the Android app puts it beside the world: a
bar with where you are and who's here, each message on cream paper under
its speaker's name tag, the box to type in at the bottom (click it, or
Enter), the wheel to scroll back. The camera slides so you stay in the
middle of the world that's left. Narrower than 560 gui pixels (or taller
than wide), the chat floats over the world as before. The gui itself is
`attr{gui_px=2}`: two logical pixels a gui pixel, never coarser than
320x240, so a bigger window gets more room rather than bigger letters.

Messages can carry a picture (png, jpeg, gif, webp) or a Petrichor64 cart
(a `.game.png`). The game doesn't draw them: it shows a shape the size of
a letter where they sit (`scripts/media.lua`), a framed hill for a picture,
the same with its sun going round for a gif or animated webp, and a
cartridge for a game, with what it is. The Android app shows the pictures
themselves.

**In the browser**:

- **Sharing.** Drop a picture on the page, paste one, or press **+** by the
  chat box (or type `/share`). It's posted to the chat you're in.
- **Shared games.** Click one in the chat and it runs right there in a box
  (the chat column's top, or the world's top left), as its own instance
  with no way into sosh. **x** closes it.

The engine gives Lua no way to call into the page, so the game reaches it
over a `conn`. The VM worker imports `client/web/bridge-worker.js` first,
and that turns a `conn` to `/sosh-bridge` into a channel to the page's
`client/web/bridge.js` instead of a network socket. The game
(`scripts/web.lua`) sends it a cart to show and where, and a share ticket
for the open chat (`user:<id>` `media_ticket`). The ticket can only post
pictures into that one chat, for an hour; the page never sees the session.

**Calls** are a page of their own, `/call` (`web/call.html`, `call.js`,
`call.css`), the same for every client: a frame over the game on the web
(`host.call("call_open", ticket)`, `scripts/calls.lua`), a web view in the
Android app, the browser from the desktop app. Sound and pictures go straight
between the people in it (WebRTC), so they can see each other's IP address:
the page warns of it every time and does nothing, and the server tells nobody,
till it's agreed to. The page never has the session, only a ticket from
`user:<id>` `call_ticket` (`place`: `server:<id>` or `dm:<id>`), after the
`#`, for that chat's calls alone. With it (`call_token`) its socket can join
only `call:<place>` (`SoshWeb.CallChannel`), which passes the introductions
along. Who's in a call is `call` in the chat's join reply and its `call`
event; a server's owner can turn its calls off
(`server_update` `calls`, heard as `calls` `{on}`), which ends one going on;
the first into a DM's call rings the other (`calling` on `user:<id>`).
The page tells whoever holds it `joined`, `left`, and, for the portraits near
us (`call_want`), `frame`: 60x45 in 64 set colours, a letter a pixel, which
reach the game as `call_state` and `call_frame`. Browsers only give a page the
microphone and camera over https (or on localhost).

The same page is the book's bridge to the Android app. `soshCall(name, ...args)`
calls a global function of the cart through the `<petrichor-64>` element's
`call` (kept until the element is there): `book_open()`, `book_close()`,
`book_search(text)`, `book_show(item)`, `book_mode(on)`. The cart's own calls
back (`call` events on the element: `book` with `"open"` or `"closed"`,
`book_step` with `(recipe, spread)`) go to `SoshHost.call(name, argsJson)`
when the app put a `SoshHost` object on `window`; a browser has none. With
`sosh-book` in the user agent the page asks for `book_mode(true)` and
`book_open()` every second until the game says the book is open; the marker
is read in the page, not in Lua (with no `sosh-enter/<id>` the game enters
no world anyway).
A cart runs on its own page, `/play/<key>` (`client/web/play.js`). Its
Content-Security-Policy lets it fetch the engine and that one cart and
connect nowhere, so it gets no `/socket` and no `/api`. It shows in a
sandboxed frame.

**On the desktop** a picture can't be picked from inside the engine yet,
and a cart's line says where to play it (`<server>/play/<key>`). The engine
can't run a second cart inside the first: see the README's engine notes.

In the browser, a background tab can lose its GPU (the WebGL context or
WebGPU device). An engine with GPU restore (`petrichor-gpu-lost` /
`petrichor-gpu-restored` events) rebuilds it without missing a beat;
`client/web/recover.js` is the fallback, reloading the page if an engine
never says it restored (or, older, never says anything), which would
otherwise leave the world black or purple. The game rejoins where you
stood.

Everything reaches about 7 blocks. The server enforces this and refuses
anything farther.

## Protocol

`phx.lua` speaks Phoenix Channels (V2 JSON serializer) over the engine's
websocket, with reply callbacks for request/response pushes.

On the web the page signs people in, over the game (`web/signin.js`,
`web/signin.css`: the apps' look), through `/api/auth/*`; it calls the game's
`web_sign_in(token, id, handle)`, keeps the session in an `HttpOnly` cookie
(`/web/session`) for next time, and comes back when the game's screen is
`auth` again. Elsewhere the game's own form does it:

The socket starts signed out (account.lua). It can only join
**`auth:lobby`**: `login`, `register` (the server emails a 6-digit code),
`confirm`, `resend`, `forgot` and `reset`, each answering a session `token`
once you're signed in, plus `whoami` (the Android app's world view is already
signed in by its user agent; `whoami` also says which server to open,
`enter`, and that it's in the app, `app`, where the HUD leaves out chat,
looks, the way home and the bag, which the app has as its own screens). The client connects again with
`&token=<token>` and joins:

- **`user:<id>`**: your own channel. The join reply has everything: you, your
  bag, the servers and your place in each, friends, conversations, the
  character catalog. Requests: `enter` (go to a server's universe),
  `join_server`, `leave_server`, `friend_add`/`friend_accept`/`friend_remove`,
  `character`, `dm_post`, `claim`/`cancel` (open or take back a gift),
  `bag_swap` (`a`, `b`: sort the bag by swapping two slots), `wallet`
  (`deposit`: a slot holding a bag of marbles, or `withdraw`: how many;
  replies `bag` and `wallet`), `hold`
  (`item`: the item in hand, passed on to your other clients), `crafting`
  (replies `crafting`, the recipes in progress as `{recipe: {step, at}}`, and
  `stations`, the station kinds you're in range of), `set_crafting`
  (`crafting`: that map; replies the cleaned one, at most 20 recipes),
  `catalog` (replies `catalog`, the same one an `actions:gx,gy` join gives:
  for the book outside a world),
  `craft` (`step`: a recipe step done outside any world, a hand step or
  one at a station you're in range of in one, with no stroke; replies
  what came of it as `craft_action` does, and your `bag`; heavy furniture
  is `place_or_carry`, finished only in a world), `members`,
  `member` (moderation), `invite`, `server_create` {name, description, policy, kind},
  `server_update`, `media_ticket`
  (`place`: `"server:<id>"`: a ticket for the web page to share pictures
  there), `upload` (`data` in base64, `name`: a picture or cart to attach,
  for clients that can't make HTTP requests). Events tell you
  when servers, friends, your bag, your `wallet`, your `crafting`, your
  `stations`, the item in hand or your character change, and about DMs and gifts. See `SoshWeb.UserChannel`.
- **`server:<id>`**: a server's chat, for its members. `post` (`body`, and
  optionally `gift: {item, count, to}` and `media`, the key of an upload) and `history`; `message`, `gift`,
  `edited`, `deleted`, `reactions`, `pins` and `members` come in. Gifts go out wrapped: who they're for,
  not what's in them. `edit` and `delete` your own messages (moderators
  delete anyone's), `react` with one of 👍 ❤️ 😂 😮 😢 🎉 (`on: false`
  takes it off), and `pin` one: a sign of it goes into your bag as
  `sign:<pin id>`, placed like furniture, and anyone near it in the world
  reads the message (`SoshWeb.MessageOps`, `Sosh.Signs`). In the game:
  `/edit`, `/delete`, `/react +1` (or `<3`, `lol`, `wow`, `sad`, `yay`) and
  `/pin`, each on the latest message. **`dm:<id>`** is the same for a
  conversation, except a DM can't be pinned.
  Links to posts and videos (X, Instagram, Threads, Bluesky, Mastodon,
  YouTube, TikTok, Reddit, Spotify, Vimeo, SoundCloud) get previews a
  moment after the message: `embeds` (`id`, `embeds`: `[{url, provider,
  title, author, text, thumb}]`), and every message's `embeds` from then
  on (`Sosh.Embeds`). The apps show them as cards; the game shows the
  link's app as a small coloured shape on the message's line.

Inside a server, the client also joins two channels for its universe:

- **`room:gx,gy`**: presence, movement, faces, poses, emotes and chat. The
  join reply says where you stand (`at`, and if that's on a ship, `on` its
  id and `local` where on it). Joining a universe you're not in
  is refused with `reason: "elsewhere"` and the `universe` you are in, and
  the client goes there. See `SoshWeb.RoomChannel`.
- **`actions:gx,gy`**: everything else. See `SoshWeb.ActionChannel` and
  `Sosh.Sim`. The join reply is the universe: crops, cows, `sheep`
  (`id`, `x`, `y`, `z`, `heading`, `woolly`), furniture, blueprints left
  from before recipes (`sites`), ships, helpers, who holds what (and
  whether it pins them), which sides lead to another universe (`open`),
  and what lies below (`kind`). `day` is the time of day: `at` milliseconds
  into one `length` long, counted on from there by the client. It also
  carries your `bag` and the
  `catalog`: items, furniture kinds (each with its `recipe` and whether
  it's a `station`), `recipes` (steps: `id`, `inputs`, `outputs`,
  `station` or nil for a hand step, `gesture`, whether it takes a
  `stroke`, and whether it goes `to_bag`), `stations` and `gestures`.
  - `get_chunks` returns 16×16×16 chunks, run-length encoded.
  - Cells are in the world, or, with `on` a ship's id, in that ship's own
    frame. Every action aimed at a cell takes `on`.
  - `dig_action`, `place_action` (`item`, `rot`), `plant_action` and
    `harvest_action` edit the world, and ships.
  - `craft_action` (`step`, `stroke` [[x, y], ...] drawn in the station's
    area, 0..1 each way) does a recipe step. Station steps need you in
    range of that kind of station by the server's own count (pushed as
    `stations` on `user:<id>`; nothing the client says counts), and a
    better stroke yields more of the step's batch, never less than half and
    never none.
    Furniture too big for a bag needs `how`: `place` builds it at
    `position` (`on`, `rot`, within reach), `carry` puts it in your arms.
    Replies `step`, `item`, `n`, `score`, `how` (`bag`, `place` or
    `carry`), `furniture` (its id) and `bag`; errors include
    `no_station_near`, `missing_ingredients`, `bag_full`,
    `place_or_carry`, `occupied` and `hands_full`.
  - `break_action` (`furniture`, an empty piece in reach or yours in your
    arms; `site`, a blueprint from before recipes; or neither, what you
    hold) breaks it for three quarters of its raw materials (a blueprint:
    everything put in it), into the bag or a sack at your feet. Replies
    `returned` [[item, n]], `sack` and `bag`.
  - `shear_action` (`sheep`) shears a sheep in reach: `wool` and `bag`. Its
    wool grows back after a while.
  - Holding furniture that takes more carriers than it has (a dresser,
    alone) pins you: `encumbered` (`user_id`, `pinned`, `on`, `at`) says
    where you're stuck, the server stands you still there with a `move`
    and ignores yours until a second carrier takes hold, or you put it
    down or break it (`encumbered` again, `pinned` false).
  - `build_action` and `deposit_action` are retired with scaffold
    blueprints (`bad_request`).
  - `pick_up_action` (`position`, `cow`, `furniture` or `player`, a user
    id) and `put_down_action` (`rot`) carry things; `call_helper_action`
    asks our golem for a hand. `golem_action` (`golem`, and `follow` or
    `pack`) tells it to follow or wait, or packs it up; its pockets are
    `stash_action`/`take_action` with its id as `furniture`. Someone carried sends `wiggle` (each move key
    press) and gets free after enough wiggles in quick succession.
  - `paint_action` (`furniture`, `media`: a picture's key, ours) paints a
    blank canvas for good. On `user:<id>`, `shelf` lists our pictures and
    `picture` (`key`) is one as the game paints it: `w`, `h`, `ms` a frame,
    `colors`, and `frames` of a letter a pixel (`0-9a-zA-Z-_`).
    With `live: true` instead it becomes a `portrait`, whose `live` is our
    handle: it shows us to whoever's in a call with us (below).
  - `door_action` (`furniture`) goes through a hyperdoor, or a room's way
    out (`hyperexit`), and replies where you land (`on`, `at`, `heading`).
    A hyperdoor leads into a pocket room: a ship with `pocket` (its
    owner's name) that never moves, parked far over the universe. The room
    is whoever went through first's and outlives its door: once the door
    is broken nobody gets in until its owner goes through a new hyperdoor,
    which leads back to it. Whatever you carry comes through with you (a
    cow, a player, furniture and the helper on its other end).
  - `stash_action` and `take_action` move stacks in and out of furniture.
  - `bag_action` sorts the bag: `move` [from, to] (onto a stack of the same
    thing as far as it goes, two bags of marbles pour together, anything
    else swaps), `split` [slot, n] (`n` off into the first empty slot) or
    `drop` slot (the whole stack, at our feet, or at `position` / `on`
    within reach: a bag of marbles as itself, anything else in a sack).
    The same is `bag` on `user:<id>` (drop only while in a universe) and
    `POST /api/me/bag`.
  - Marbles are the money. In the bag they're bags of them, the item
    `marbles:<n>` (up to 99,999 a bag, one bag a slot), placed and picked
    up like furniture (`marbles` in a `furniture` broadcast is how many);
    digging stone sometimes turns one up (`found`: `user_id`, `marbles`).
    The wallet holds them as a number, up to 999,999,999: the join reply's
    `wallet`, and `wallet_action` (as `wallet` on `user:<id>`) moves them.
    In the game: the bag panel's wallet row, or `/marbles [in | out n]`.
  - The wilderness (`scripts/wild.lua`; `Sosh.Wilderness`). `fall_action`
    (`at`, over nothing, `from`, where you last stood) falls out of a
    universe over wild land and replies `universe`, the wilderness you're in
    now: join it like any other (its `kind` is `wild`). Its join reply has
    `wild`: `foes`, everyone's `health`, `max`, `due_ms` until the great
    beast, and where the `balloon` is. There, `strike_action` (`foe`)
    replies `damage`, `hp`, `loot` (if that killed it) and `bag`;
    `catch_action` (`foe`, a frog) replies `bag`; a `frog` placed
    anywhere else is an aquarium with it in, but in the wilderness it hops
    off. `eat_action` (`item`) replies `hp` and `bag`; `escape_action`, by the
    balloon, replies the `universe` you're back in. Broadcasts: `foes`
    (rows), `foe`, `foe_strike` (it's drawing back), `foe_gone`, `health`,
    `beast` (`due_ms`, nil once it's here) and `fell` (`user_id`, `to`,
    `lost`): they died, and are back in `to`. Only chunks near someone
    exist; ask again for what `get_chunks` leaves out.
  - `helm_action` takes the helm we stand at or lets go; `steer` (`helm`
    [thrust, turn, lift], each -1..1) flies the ship.

  Every reply that changes your bag carries the new one. Broadcasts cover
  everything as it changes: `block_changed`, `crop`, `cows`, `sheep`
  (rows like `cows`), `wool` (`id`, `woolly`: shorn or grown back), `moo`,
  `carry` (with `pinned`), `encumbered`, `furniture`/`furniture_gone`,
  `site`/`site_gone`, `helpers`, `helper`/`helper_gone` (a golem woke or
  changed; packed, off with its owner, or `fell`),
  `ship` (a whole ship: pose, pilot, blocks; `pocket` and `door` for a
  room), `ship_block`, `ships` (poses and velocities, ten times a second),
  `travel` when a ship crosses into the next universe with its riders, and
  `evicted` (`ship`, `on`, `at`) when a room's door is broken with people
  inside.

  Furniture in the game: a `bed` is clicked to lie on (the `lie` animation,
  tipped along the bed; any move key gets up), a `door` is walked through
  and swings open for anyone near, and walking into a hyperdoor goes
  through it.

Movement is sent as motion, not a stream of positions. `move` carries where
the player stands (`at`), the velocity they're heading for in tiles a
second (`v`: full speed, which everyone ramps up to) and, when walking to a
clicked point, the destination (`to`). It goes out only when that motion
changes (start, stop, a turn of about 14°, a new destination, a wall), plus
once a second while moving to correct drift; the server passes that
heartbeat on only if it has drifted from what it predicted. That path has a
little weight (it speeds up over a fifth of a second and loses most of its
speed in a sharp turn); the character drawn on it is a free body chasing
it, which skids with dust when running into a turn past a right angle
(`Avatar:chase`), and only the path goes on the wire. Walking to a point,
the path slows into it, so the body stops there rather than running past
and turning back; a body settling back after a stop steps back without
turning round (`Avatar:turn`). Other clients
carry each avatar along its last motion and ease out any error. The server
predicts the same way (`Sosh.Lobby.position/2`) to push cows and check
reach. Walking is about 6 messages a second at worst, and nothing while
standing still. On a ship, `move` also carries `on` (its id) and `local`,
where on it you stand, with `v` and `to` in the ship's frame: the ship
carries everyone on it, so a rider standing still on a flying ship sends
nothing either, and every client places them by the same pose as the ship.

The world lives in Postgres. Each universe's islands are generated from
its seed (`universes` table), and only chunks someone has changed are
stored (`chunks`, one 4 KB row per chunk). The rest of a universe's state
(crops, furniture, blueprints, ships) is a JSON blob in `universes.state`.
It saves when the universe goes to sleep, every 30s while awake and on
shutdown; `Sosh.Sim.save({0, 0})` saves on demand, for example from
`iex -S mix phx.server`. Players' bags and whereabouts are in `players`. Movement runs on the engine's `now()` clock, so it's
the same speed at any frame rate (an engine without `now()` falls back to
counting frames). Heartbeats, reconnect backoff and other timers count
frames.

## Why the web freezes and the desktop doesn't

From 26 to 27 December 2026 every world froze on the web and Android a couple
of seconds after it opened: the scene drawn once, often under a purple sky, with
no buttons, and nothing in the console. The desktop app was fine throughout.
There were two causes.

The difference is where the game's Lua runs:

| | Lua | who answers when a call waits for the engine |
|---|---|---|
| Desktop | a thread of its own | another thread, while it waits |
| Web | a worker with one thread | that same worker, after the call returns |
| Android | the web version, in a web view | as on the web |

**1. `mod()` waited for itself.** The first `mod()` with a new name asks the
engine for a tile number for it and waited for the reply. In the worker, what
answers is read only once the game's script has finished its turn, so the wait
never ended: one core at 100% and no error. The lawn (`e4cae72`) was the first
thing to call `mod()` on entering a world. The build tool's preview calls it
too, so it could have done the same.

*The fix is in the engine:* on the web, `mod()` no longer waits for that reply,
which it never used. It's Petrichor64's own fix (`cfd02d5` on its `main`) put
alone on the 0.4 engine, as branch `fix/web-mod-0.4`. The kind of mistake
remains, though: other calls that wait (`hit.*`, `dtile()`, listed below) still
hang a web build like ours. Petrichor64's `main` answers many of them on the
web, but only in its `wasm-ultra` build on a cross-origin isolated page.

**2. The world was squeezed to a sliver.** The engine keeps the gui in the
window's shape at a minimum height or width, so a window 640 wide and 1 high
asks for a gui 153,600 pixels wide. GPUs stop at 8,192 or so, and the engine
didn't recover. The Android app slid the world down to nothing whenever Chat was
picked. Desktop hides the world without resizing it, so it never came up there.

*This one is a workaround:* the page keeps the game at least 200 pixels each way
(`client/web/index.html`), and the Android app no longer resizes the world as it
slides. The engine should limit the gui's size itself; as of 27 December 2026
its `main` still doesn't for a gui that isn't `crisp`, which is what ours is.

The purple is only the engine's clear colour, seen where there's no sky. The
engine stretches or wipes the sky when the window changes size, and the game now
paints it again (`draw()` in `main.lua`).

**So:** try anything that calls the engine in a new way in a browser, inside a
world, as well as on the desktop. If the web freezes with no error, suspect a
call that waits.

## Engine constraints worth knowing

- **Web worker sync:** on the web, Lua runs in a worker and only an entity's
  transform (position/rotation/scale) syncs after the frame it was created. So
  a face change swaps the face entity rather than retexturing it.
- **Rigged models:** the engine skins a glTF model and plays its clips
  (`ent:anim`) and bone overrides (`ent:bone`), but wants it Z-up and ignores
  vertex colours. `tools/gen_character.py` makes the player that way from
  numbers measured off the owner's sketch: one unbroken skin with its weights
  blended across the joints, clothes cut from the same faces, and a face that's
  only a picture. To add one: `faces/<name>.png`, the name in `Sosh.Character`'s
  `@faces`, `just assets`.
- **Models sit on a grid of 1/16 block:** the engine rounds every vertex to it,
  so something finer is made larger and drawn smaller. The player is 16 times
  its size (`RIG.unit`) and its entity's `scale` a 16th; what's `lot`ted to it
  takes that scale on. `scale` can only be set: reading it is an error.
- **No exponent literals:** silt can't parse `1e9`, so write the number out.
- **`mod()` on the web** needs an engine with its fix, which the pin has
  (see [Why the web freezes and the desktop doesn't](#why-the-web-freezes-and-the-desktop-doesnt)).
  A model made with it can't be placed as a tile there; `make()` works.
- **silt miscompile:** a table constructor containing a local, assigned to a
  field or index inside a loop, miscompiles. The scripts always build it into
  a `local` first (petrichor64 `SILT-BUGS.md` #5).
- **`now()`:** the engine's clock (seconds since start) is new on
  petrichor64-ws `feat/skinning`; silt's own `clock()` panics on the web.
- **No model tiles on the web:** the tile world lives in the Lua worker,
  which only learns texture names, so `tile("pot", …)` draws a cube with
  the pot's texture there. Model blocks are entities in their cell
  (`Blocks.is_model`).
- **Smooth ground:** the land's own blocks (grass, dirt, paths, cliff, moss,
  sand, meadow: `SMOOTH` in `blocks.lua`) are a `tileset` with the smooth look
  (`world.lua`), so steps and edges turn into slopes. Only the look changes:
  walking, rays and the server still use whole blocks. Without `tileset()` in
  the engine the ground stays cubes.
- **The lawn** (`scripts/lawn.lua`): low curved steps and ridges in the turf,
  tufts, ferns, flowers, grass fraying over paths and shores, reeds, lily pads
  and waterfalls. None of it is blocks: it's worked out from the blocks and
  noise by place, so it's the same for everyone and dresses old islands and the
  wilderness too. One `mod()` mesh per 16x16 column, made again shortly after
  its blocks change, one a frame (about 5 ms each on a desktop).
  `Lawn.lift(x, y, z)` is how far feet are drawn up on it.
- **Light** (`scripts/light.lua`): the engine has one sun (`lum`), a shadow map
  (`shdw`) and haze (`fog`), all in linear light; a colour over 1 is read as
  out of 255. The shadow map is coarse on purpose: a finer one shows the gaps
  between the lawn's pieces.
- **Load order:** script load order isn't guaranteed, so top level only
  defines things and everything runs from `main()`.
- **JSON nulls vanish:** the decoder drops nulls from arrays and closes the
  gap, so a Phoenix broadcast `[null, null, topic, event, payload]` arrives
  three long. `phx.lua` reads frames from the end, and the server sends
  empty bag and furniture slots as `[]`, not null.
- **Entity tile grids:** a ship is one entity whose tiles (`ent:tile`)
  move and turn with it. On the web an entity's tiles only reach the
  renderer in the frame it's made, so a ship whose blocks change is made
  again. `hit.grid` (and every `hit.*`) waits on a reply the worker never
  gets, like `dtile`, so ships' collisions are worked out by the server and
  players' footing on them by `Avatar.footing`.
- **No anonymous functions:** `local f = function() … end` inside a
  function panics silt's compiler (`SILT-BUGS.md` #10); only named
  functions.
- **No `dtile()` on the web:** there it waits on a reply the worker never
  gets and hangs the VM (and with no arguments it drops only one chunk
  anyway). `Blocks.clear` clears tiles one by one.
