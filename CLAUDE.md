# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

The live client is the Petrichor64 game in `client/` (desktop and web), plus the Android app in `android/` and the desktop app in `desktop/` (egui on wgpu, styled like the Android app; see its README); `front/` is the older Svelte client.

Sosh is a social application with a 3D interactive world. It combines Phoenix/Elixir backend with Phoenix Channels for real-time communication, Rust NIFs for performance-critical game logic, and a Svelte 5 + Three.js frontend for 3D rendering.

## Architecture

### Backend (server/)
- **Phoenix Framework (Elixir)**: Web server and real-time communication
- **Phoenix Channels**: WebSocket-based real-time messaging via `ChatTestWeb.RoomChannel`
- **Rust NIFs**: Performance-critical universe/entity simulation in `server/native/universe/`
  - Compiled via Rustler to native code callable from Elixir
  - `ChatTest.Universe` module provides the Elixir interface
  - Entity system with UUID-based identification and Vec3 positioning

### Frontend (front/)
- **Svelte 5**: Component framework using modern runes API
- **Three.js**: 3D rendering engine
- **Vite (Rolldown)**: Build tool (using rolldown-vite variant)
- **Tailwind CSS 4**: Styling via @tailwindcss/vite plugin

### Key Integration Points
1. **3D World State**: Shared between `ThreeCanvas.svelte` and `ChatPane.svelte` via `World.ts` exports (`player`, `cameraRef`)
2. **Phoenix Channels**: Real-time communication for player movement, chat messages, and entity updates
3. **Rust NIFs**: Called from Elixir to handle universe state (entity creation, movement, state queries)
4. **3D Chat Bubbles**: Messages are projected from 3D world space to screen coordinates in real-time

## Development Commands

### Backend (from server/)
```bash
# Install dependencies
mix deps.get

# Compile Rust NIFs (happens automatically with deps.compile)
mix deps.compile rustler

# Start development server
mix phx.server

# Run in interactive mode
iex -S mix phx.server

# Run tests
mix test

# Setup entire project (deps + assets)
mix setup
```

### Frontend (from front/)
```bash
# Install dependencies
npm install

# Start development server (proxies to Phoenix backend)
npm run dev

# Build for production
npm run build

# Type checking
npm run check

# Preview production build
npm run preview
```

### Full Stack Development
1. Start backend: `cd server && mix phx.server` (runs on port 4000)
2. Start frontend: `cd front && npm run dev` (Vite dev server)
3. Frontend connects to backend via WebSocket at `ws://localhost:4000/socket`

## Code Organization

### Backend Structure
- `lib/sosh/`: Core domain logic
  - `universes.ex`: the grid of universes (`universes` table); `sim.ex`: one process per universe running its Rust universe
  - `universe.ex`: Elixir interface to the Rust NIF functions; `world.ex`: block ids and saved chunks in Postgres
  - `players.ex`: players by name: their bag, which universe they're in, their recipes in progress and the stations they're in range of (`players` table)
  - `lobby.ex`: who is where right now; `application.ex`: OTP application supervisor tree
- `lib/sosh_web/`: Web layer
  - `channels/room_channel.ex`: a universe's people (presence, movement, chat); `channels/action_channel.ex`: everything done in it
  - `router.ex`: Phoenix routes (catch-all serves frontend)
  - `endpoint.ex`: Phoenix endpoint configuration
- `native/universe/`: Rust NIF implementation
  - `src/lib.rs`: NIF function exports
  - `src/sim.rs`: one universe: crops, cows and sheep, carrying (and being pinned under it), furniture, crafting and breaking, old blueprints, airships, helpers and golems (`sim/golems.rs`), sleeping (tests in `src/sim/tests.rs`)
  - `src/terrain.rs` (blocks and floating islands), `src/items.rs` (bags and stacks), `src/furniture.rs` (kinds, footprints, old blueprints), `src/recipes.rs` (steps, stations, gestures and stroke scoring, salvage), `src/ships.rs` (airships)

### Frontend Structure
- `src/App.svelte`: Root component, composes ThreeCanvas and ChatPane
- `src/lib/World.ts`: Shared global state (player Group, camera reference)
- `src/lib/ThreeCanvas.svelte`: 3D scene, player rendering, click-to-move, OrbitControls
- `src/lib/ChatPane.svelte`: Floating chat bubbles with 3D→2D projection
- `src/lib/ChatInput.svelte`: Chat input UI component

## Important Implementation Details

### 3D World Coordinate System
- Player is a Three.js Group containing cone body + sphere head + eyes
- Click-to-move: Raycasts against ground plane, queues movement waypoints
- Movement: Linear interpolation at fixed speed, automatic rotation toward target
- Y-up coordinate system (Three.js default)

### Phoenix Channel Protocol
- The socket signs in with a session token (`token` param, or `sosh-token/<t>` in the user agent for the Android app's web view); signed out it can only join `auth:lobby`
- Channels: `auth:lobby`, `user:<id>` (your own), `server:<id>` and `dm:<id>` (chat), and `"room:gx,gy"` / `"actions:gx,gy"` for universe `{gx, gy}`; the player's name in the world is their account's handle. See `client/README.md` for the events
- Each connection gets a UUID (`socket.assigns.user_id`): who it is in a universe (the same account can connect twice)

### Accounts and the social side
- `Sosh.Accounts`: email + handle + password. 6-digit emailed codes confirm the address and reset passwords (dev: logged, and in `/dev/mailbox`). Session tokens are random, only SHA-256 digests are stored, and sessions last 60 days. Passwords are Argon2id in the Rust NIF (`native/universe/src/secret.rs`, on the dirty CPU schedulers). `Sosh.RateLimit` limits sign-in and code guesses
- "Continue with Google" is plain OpenID Connect (`Sosh.Accounts.Google`, `SoshWeb.GoogleController`; on when `GOOGLE_CLIENT_ID`/`_SECRET` are set): one browser flow for the web, Android (`sosh://signed-in`) and desktop (a port on 127.0.0.1), handed back as a code only the client that began it can use (PKCE-like verifier). Users with only Google have no password (`hashed_password` nil)
- The web page signs in outside the game (`client/web/signin.js`) and keeps its session token in the `HttpOnly` cookie (`/web/session`)
- `Sosh.Servers`: servers are universes. Ten are seeded (`seed/0`, a 5x2 block of the grid), all open and owned by no one; `give/2` hands one to someone. Policies: open, friends (the owner's friends skip approval), approval. Roles member < moderator < admin < owner, each with cumulative permissions (`perms/1`). Entering a universe needs membership; arriving by airship joins you where you'd be let straight in (`land/2`), and sets you down back home elsewhere. `create/2` (`POST /api/servers`, `server_create`) makes someone a world of their own on the nearest free cell beside another, up to `SOSH_WORLDS_EACH` each and `SOSH_WORLDS_ALL` in all
- `Sosh.Friends`, `Sosh.Chat` (server chats and DMs). A message can carry items for its @: they're taken from the author's bag (`bag_take` NIF, all or nothing), only the recipient can open it (`bag_give`), and it settles once with a conditional update
- `Sosh.Media`: pictures (png, jpeg, gif, webp) and Petrichor64 carts shared in chat. They're kept in Postgres (`media`) and recognised by their bytes, never by name or declared type. A PNG with a zip after IEND is a cart. Upload with `POST /api/media` (raw body), attach with a message's `media` (key), served at `/media/<key>` (sandboxed, nosniff). A cart runs at `/play/<key>` (`SoshWeb.PlayController`), whose CSP lets it reach only the engine and that cart. Share tickets (`Sosh.Media.ticket`) let the web page around the game post pictures into one chat without the session (`POST /api/media/shared`)
- Messages can be edited (by their author), deleted (author or `:manage_messages`), reacted to (a fixed set: `Sosh.Chat.reactions/0`) and, in a server, pinned: `Sosh.Chat.pin/2` puts `sign:<pin id>` in the pinner's bag, placed like furniture (the `sign` kind; the pin id is `Furniture::note` in the sim) and shown to anyone near it (`Sosh.Signs` dresses furniture broadcasts with the message, cached in ETS)
- Hyperdoors lead into pocket rooms (`Sim::use_door`, `door_action`): a `Ship` with a `Pocket` (owner's handle, door) that never flies, parked at z 1000 out of reach, its shell undiggable. The room is whoever went through first's; breaking or pocketing its door shuts it (everyone inside is `evicted`) until the owner goes through a new hyperdoor. Cows set down in a room wander it (`Cow::pen`); helpers carrying with someone come along and go straight home after
- Marbles are the money: `marbles:<n>` bag items (`items::marbles_in`, up to `MARBLE_BAG_MAX` a bag, one a slot, placed as `marbles` furniture whose `note` is the count) and a wallet that's just a number on the player (`Sosh.Players.deposit/2`, `withdraw/2`, capped at `wallet_max/0`). Digging stone sometimes finds some (`Sim::find_marbles`, `found`). Bags change in one step in `Sosh.Players` (`change_bag/2`, which the sim's bag actions go through) so nothing a universe does can overwrite a wallet move
- The bag sorts in `Sosh.Me.bag_op/2` (`items::arrange` and `items::split`, through `change_bag`); dropping a stack (`Sim::drop_stack`) sets it down whole where aimed or at the player's feet, falling to the ground: a bag of marbles as itself, anything else in a sack
- Players can carry each other (`Held::Player`, `pick_up_action` with `player`); the carried one sends `wiggle` and gets free after `WIGGLES_FREE` quick ones
- `Sosh.Embeds`: link previews for chat. After a post or edit the first three links a provider recognises (X, Instagram, Threads, Bluesky, Mastodon on listed instances, YouTube, TikTok, Reddit, Spotify, Vimeo, SoundCloud) are looked up in the background through the providers' public endpoints only (oEmbed, Mastodon's API, OpenGraph for Instagram/Threads unless `META_OEMBED_TOKEN`), never private hosts, no redirects; kept in `messages.embeds`, announced as `embeds`; preview pictures are stored as media (`Sosh.Media.keep/3`). An embed's `video` is true for a video (YouTube, TikTok, Vimeo, Instagram reels, and posts whose picture is a video's: X through its syndication API, Bluesky through its public AppView, Reddit's JSON, Mastodon, OpenGraph `og:video`); clients put a play mark on it and open the link, nothing plays in sosh. Tests never touch the network (`config :sosh, Sosh.Embeds, fetch: false, sync: true`)
- `Sosh.Clients`: apps send `X-Sosh-Client: android/<v>` or `desktop/<v>`; older than `SOSH_MIN_ANDROID`/`SOSH_MIN_DESKTOP` gets `426 update_required` on every API route (`SoshWeb.Api.ClientPlug`)
- On the web the game's Lua is in one worker: an engine native that waits for a reply from the main thread hangs it for good, though it works on the desktop. Anything that uses a new native has to be tried in a browser, in a world, not only with the desktop app. The Android app's log (`GameLog`, `LogScreen`, from the drawer) shows the page's console
- The engine number: `client/web/engine.json`'s `needs` is compared by the desktop app (engine built in) with the one it was built with; higher on the server, the world and book ask for an update (`GameCart::Outdated`). `deploy/check-engine` (first thing in `release.yml`) fails when the engine's pins move without that file's `checked`
- `Sosh.Maps`: each universe's map, a rough isometric picture of its blocks and airships (`native/universe/src/map.rs`, made a PNG with `:zlib`), redrawn when the universe saves, kept in `universes.map` and served at `/map/<gx>,<gy>` (drawn on first ask). A server's `map` is that path: the apps' banner for it
- `Sosh.Character`: what someone looks like (`users.character`), cleaned on every save; the parts are made by `client/tools/gen_character.py` (one skinned body, clothes cut from it), and `face` names a picture in `client/faces/` (also packed into the Android app)
- The JSON API is `/api` (`lib/sosh_web/api/`, Bearer token); the Android app (`android/`) and the desktop app (`desktop/`), see their READMEs, use it plus the channels

### Universes and the Rust NIF
- The world is a grid of universes, `{gx, gy}`, each 96x96 blocks of floating islands over the sea or wild land. Channels are per universe: `room:gx,gy` and `actions:gx,gy`. A player is in one at a time (`Sosh.Players`, by name); joining another is refused with `reason: "elsewhere"`.
- The land is grown from the universe's seed each time it starts, and only changed chunks are saved, so changing how it grows would move the ground under what people built. `universes.land` says which way: 1 is round grassy islands (`terrain.rs`), 2 (`Sosh.Universes.land/0`, what new ones get) is `isles.rs`: tiles with corner levels, paths and streams laid by wave function collapse, themes (meadow, grove, blossom, autumn, crag, hollow), ponds, cliffs. A land-1 universe with no saved chunks and an untouched sim is moved to the newest as it starts (`Sosh.Sim.build/1`); others stay, unless `Sosh.Universes.regrow!({gx, gy})` wipes one by hand. To change generation visibly, add a land version
- What's drawn on the ground beyond blocks (turf steps, tufts, fringes, falls) is the client's alone: `client/scripts/lawn.lua`
- Each universe is a Rust `Sim` (`native/universe/src/sim.rs`) owned by a `Sosh.Sim` GenServer (registered in `Sosh.Sims`, started under `Sosh.SimSup`). The universe owns its blocks; `Sosh.World` only loads and saves the changed chunks.
- Awake, a universe ticks every 100ms with positions from `Sosh.Lobby` and broadcasts on `actions:gx,gy`. Empty for 10s, it saves and sleeps: only ambient systems run (ships home, a ship rebuilt if none, helpers and cows home); growth (crops, wool) catches up on the world ticks it missed when it wakes.
- Its state (crops, furniture, blueprints, ships, world tick) is saved as JSON in `universes.state`; cows and sheep respawn on start.
- The time of day (`Sosh.Daylight`): a day is 15 minutes, the same in every universe, worked out from the clock when someone joins (`day` in the `actions:` reply), so nothing ticks or is saved for it. The client counts on from there and lights the world by it (`client/scripts/light.lua`)
- Airships are block grids with a pose (`ships.rs`): cells are in the world or in a ship's frame (`on`, the ship id; 0 is the world), so blocks, furniture and blueprints can go aboard. Whoever stands at the helm steers (`helm_action`, `steer`); ships collide with islands and each other; players on deck report `on` and `local` in their moves (`Sosh.Lobby.frame/2`).
- Airships fly off a universe's edge into the neighbour on that side (if the grid has one), taking everyone and everything aboard: the sim emits `departed` with the cargo, `Sosh.Sim` hands it to the neighbour and broadcasts `travel`.
- Crafting is recipe steps (`recipes.rs`, the catalog's `recipes`): inputs to an output at a station kind (`veneer`, `bench`, `spinning_wheel`, `loom`, `kiln`, `rune_table`) or by hand. Each tick the sim works out the station kinds within reach of each player (twice that in a pocket room); `Sosh.Sim` records changes on the player (`Sosh.Players.set_stations/3`, pushed on `user:<id>`, never broadcast), and again on a player's first tick after (re)joining. `craft_action` goes by that record only, scores the client's stroke (a better one yields more, half at worst of a batch: the gesture steps make 4 planks from 4 wood, 4 posts from 2 planks, 2 yarn from 4 wool, 2 cloth from 4 yarn, 2 runes from 2 stone) and changes the bag through `change_bag`; furniture too big for a bag is placed (`how: "place"`, reach-checked) or carried (`"carry"`). Hand steps also work outside a world (`craft` on `user:<id>`, `Sosh.Me.craft/2`)
- Holding furniture with fewer carriers than it takes pins the holder (`Sim::pinned`, `encumbered`): `Sosh.Sim` stands them still in `Sosh.Lobby` (`pinned: true`) and `Sosh.Lobby.move/2` refuses their moves until they're free. `break_action` breaks held or empty furniture in reach for three quarters of its raw materials (`recipes::salvage`), or an old blueprint for all put in it
- The wilderness (`Sosh.Wilderness`, `native/universe/src/wild.rs`, `sim/wilds.rs`, `client/scripts/wild.lua`): falling off an island in a universe of kind `"land"` (`fall_action`, checked by `over_nothing`) lands you in one. Each is a universe of kind `"wild"` far off the grid (`Universes.wild?/1`), with no server, map or neighbours; its forest is made by wave function collapse, region by region from the seed, as people walk into it, and only changed chunks are saved. Falling within 30s of someone from the same universe joins them, one time in ten it's strangers' instead; empty, it's saved and stopped, and each 24h it stands empty (`@stands_ms`) it has an even chance of being deleted; till then someone may find it. Trees (a trunk column whose top block, `CROWNS`, names its kind), bushes, logs, mushrooms, rocks and sails are blocks the client draws as models (`client/scripts/woods.lua`). Frogs by the ponds are caught (`catch_action`): placed outside they're an aquarium, inside they hop off. Elk, boars, serpents, and after six minutes (`BEAST_MS`) the great beast. `strike_action`, `eat_action`; `escape_action` by the balloon takes you back with everything; dying (`died`, broadcast `fell`) takes you back without what you found, but for the bag's first `KEPT_SLOTS` slots and `BOUND` items (`items::after_death`; the apps repeat both for their colours). `players.wild` holds where someone fell from and the bag they had; the wallet, presents and new hyperdoors are shut there, so nothing found gets out another way
- Golems (`sim/golems.rs`, `client/scripts/golems.lua`) replace the old porters: helpers with an owner (by name), a material (`KINDS`: clay, porcelain, stone, metal), health and pockets. A `golem_*` item placed wakes one; `golem_action` bids it follow or wait, or packs it up; `stash_action`/`take_action` work its pockets (ids are shared with furniture); only its owner can do any of it, or call it to carry (`call_helper_action`). Clay ones have no rune and lapse now and then. They're saved with the universe (`Saved::golems`); one that follows goes with its owner to another universe as JSON on the player (`players.golems`: put there when the old universe lets go of them, `Sim.release`, taken by the new one on `Sim.keeper`). Animals in the wilderness attack them; a fallen one leaves its load and about nine tenths of its ingredients; if its owner dies there, it drops its load before following them home. Clay turns up in dug dirt and ore in dug stone; the kiln and rune table are stations
- Paintings (`client/scripts/paint.lua`, kind `painting`): made blank at the bench, given one of your own pictures once (`paint_action`, by media key) and never changed after: the medium's id is the furniture's `note` and its item `painting:<id>`, and only breaking it undoes it. `Sosh.Signs` dresses the id as `picture` (`key`, `w`, `h`, `animated`; ids can be guessed, so they never fetch anything). The game can't open a picture, so `picture.rs` shrinks it (60 px, 64 colours, up to 12 frames, limits on what a decoder may use), kept in `media.small`, sent as letters (`picture` on `user:<id>`) and painted into a pooled texture. `shelf` lists your pictures; a `:shelf` ticket, or the apps on `host.call("pick_picture")`, keep a new one without posting it. Wall or easel is the client's choice, by the block behind
- Calls (`Sosh.Calls`, `SoshWeb.CallChannel`, `client/web/call.js`): voice and video per server chat or DM, straight between people by WebRTC, no relay (TURN is in TODO.md). One page, `/call`, is every client's call (frame on the web, web view on Android, browser from the desktop); it holds a ticket (`call_ticket` on `user:<id>`, `call_token` on the socket), never the session. Everyone in a call can see everyone's IP address: the warning is shown before every join, `enter` is refused without `agreed: true`, and no peer connection is made nor anyone told before it. Keep that so. Microphone and camera start off. A server's owner can turn its calls off (`servers.calls`, `Sosh.Calls.may_join/2`, `calls` on `server:<id>`), which ends one going on
- Portraits (kind `portrait`, item `portrait:<user id>`) are canvases that show their painter live: the frames come from the viewer's own call page (`frame` -> `call_frame` -> `Paint.live_frame`), never the server
- Scaffold blueprints are retired: nothing lays one out any more (no `start_site`/`deposit`); old ones still load, show (`sites`) and can be broken or dug. Sheep (`Sheep`, wandering like cows) are shorn for wool (`shear_action`), which regrows on world ticks
- Saved state that no longer parses (an older ship, say) is dropped entry by entry, not wholesale (`readable` in `sim.rs`): keep it that way when changing what's saved.
- Rust tests: `cargo test` in `server/native/universe/`. Editing Rust while `mix phx.server` runs reloads the NIF and can take the app down; restart it

### Svelte 5 Patterns
- Uses modern runes API ($state, $derived, etc.)
- `bind:this` for canvas element reference
- Mount/destroy lifecycle for Three.js setup/cleanup
- Reactive stores replaced with exported globals in World.ts

## Testing Notes
- Mix tests are in `server/test/`; run them in the dev image like `just serve` does (mount the source with `:z`, not `:Z`, or the running server loses its folder)
- The Android app's tests (`just android-test`) run its network code against a running `just serve`
- No frontend tests currently configured
- Rust can be tested with `cargo test` in `server/native/universe/`

## Known Patterns
- Frontend served as catch-all route from Phoenix (`get "/*path"`)
- Static assets from Vite build copied to `server/priv/static/`
- Phoenix LiveDashboard available at `/dev/dashboard` in dev mode
- Archive folders contain old Svelte and React frontends (not active)
