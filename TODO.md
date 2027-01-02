# TODO

Open questions and things waiting on an answer or a check. Answer inline, or
strike what's settled.

## World controls redesign

The proposal, with a demo: https://claude.ai/artifact/9D9tKycMCbPtMWzTRXvaZW
(tap does the obvious thing, press and hold opens a radial menu of the rest,
the always-there buttons move out of the engine into the apps). Nothing of it
is built. To decide first:

- [ ] How long does a hold take to open the menu? (Suggested: 300 ms. Shorter
      opens it by accident, longer makes every hold feel slow.)
- [ ] Does a tap on the ground walk, or repeat the last thing you did?
      (Suggested: walk. Repeating is quicker for a long dig, but it's a mode
      to remember again.)
- [ ] Where does the menu open on a phone: under the finger, or beside it so
      the thumb doesn't cover it?
- [ ] How does the camera turn while you're aiming: two fingers only, or also
      a drag that starts on the sky?

## Calls (voice and video)

Built: straight between people (WebRTC), no media server. Phoenix channels
only introduce them. Before every call, a plain warning that the others can
see your IP address, which has to be agreed to. (`client/web/call.js`,
`Sosh.Calls`)

- [ ] The warning comes up every time, since who's in a call changes. Or
      should it remember, for DMs say?
- [ ] Any member of a server can join its call, ten strangers on an open one
      included. Should owners be able to turn calls off?
- [ ] 8 people and 6 cameras at most: everyone sends to everyone.
- [ ] Only DMs ring; a server's call just lights its button.
- [ ] The desktop app opens calls in the browser, so portraits stay blank in
      its world. A call of its own means a WebRTC stack, camera, codecs and
      echo cancelling in Rust (str0m, cpal, opus, openh264).
- [ ] Android stops the microphone soon after the app goes to the background.
      Carrying on needs a foreground service with a notification.
- [ ] Portraits are 60x45 in 64 colours, about six frames a second between
      all of them.
- [ ] On the web each portrait frame sends the engine's whole texture sheet
      to the GPU again. Petrichor64's main already sends only what changed;
      sosh gets it when its engine pin moves.
- [ ] TURN, a relay for pairs that can't connect directly. Left out for now:
      such a call fails and says so. When it's wanted: coturn on the live
      server, short-lived passes handed only to signed-in people joining a
      call, a speed cap, a monthly cut-off and a billing alert. Count how many
      calls fail first. It would also allow a "hide my IP" setting.

## Golems

Built, with guesses to confirm. (`server/native/universe/src/sim/golems.rs`)

- [ ] Clay comes out of one dug dirt in four, ore out of one stone in eight.
- [ ] Three each in one place. Health 40, 60, 180 and 260, pockets 2, 6, 4 and
      8, for clay, porcelain, stone and metal.
- [ ] A fallen golem loses each part one time in ten.
- [ ] They don't fight; they draw the animals off you. Should stone and metal
      ones hit back?
- [ ] If you die in the wilderness, a golem following you comes home too, but
      puts down what it was carrying, or it'd be a way to keep what you found.
- [ ] They can't board airships yet: they wait ashore, and catch up when you
      land or cross into another universe.
- [ ] Porter and Hob are gone. Wick stays by the balloon, still a person.

## Paintings

Built, with guesses to confirm. (`client/scripts/paint.lua`)

- [ ] 4 posts and 2 cloth, at the bench. Breaking gives three quarters back
      as wood and wool.
- [ ] Anyone in reach can paint a blank canvas, with their own pictures only.
- [ ] Pictures show at 60 pixels across, in 64 colours; a gif keeps 12 frames.
- [ ] A painting keeps its picture if the chat message it came from is deleted.
- [ ] Nothing reports or hides a picture yet, other than breaking it.

## The wilderness

Built, with a guess wherever the idea left room. Each guess is easy to change;
the place to do it is in brackets.

- [ ] There's no separate hotbar, so "the first 3 items on your hotbar" is the
      bag's first three pockets (gold); bound things are purple. Right?
      (`KEPT_SLOTS` in items.rs)
- [ ] Dying costs only what you found: what you brought in comes home, even
      from other pockets. Or should brought things be at risk too?
      (`after_death` in items.rs)
- [ ] What's bound to you: hyperdoors and pinned signs. Anything else? (`BOUND`)
- [ ] "Rarely real [swords?] around can be dropped" was read as: a sword is a
      rare drop, and can only be found, never made. Clubs and spears are made
      (the book). (loot tables in sim/wilds.rs)
- [ ] When a fall isn't with a friend or strangers, three in ten land in one
      left standing, if there is one. (`@leftover` in wilderness.ex)
- [ ] Closing the game in there leaves you in it. If it's gone when you're
      back, that counts as dying. It's now left alone for 24 hours; each day
      it stands empty after that it has an even chance of going.
      (`@stands_ms` in wilderness.ex)
- [ ] The wallet, presents and hyperdoors don't work in there, or anything
      found could be sent home without the balloon.
- [ ] The numbers: 100 health, mending 2 a second after 6 quiet seconds; the
      beast has 700 and hits for 60, a sword hits for 8. (sim/wilds.rs)
- [ ] Digging a trunk fells the whole tree. Small animals keep 9 blocks from
      the balloon; the beast doesn't.
- [ ] The camera looks down more steeply in the wilderness only; islands keep
      the old angle. Steeper there too? (`WILD_ALT` in wild.lua, `CAM` in
      main.lua)
- [ ] A caught frog brings its own aquarium: placing it outside the
      wilderness is all it takes. Or should the aquarium be crafted first?
- [ ] Rocks and mushrooms only grow in the wilderness; on the islands they're
      brought or, rocks, made from stone.
- [ ] Others don't see you swing yet, nor the weapon in your hand.

## The new land

- [ ] Universes people have built in keep their old land (it still gets the
      new turf, flowers and fringes). `Sosh.Universes.regrow!({gx, gy})` gives
      one the new land but wipes everything built there. Any you'd want done?
- [ ] The turf's low steps are only drawn: feet, cows and the like ride up on
      them, but they don't block or slow anyone. Right?
- [ ] Themes: meadow, oak grove, cherry blossom, autumn maples, mossy crags,
      giant toadstools. Others? (`Theme` in isles.rs)

## To check on a device

- [ ] A call between two real homes, and one with a phone on mobile data (the
      likeliest not to connect without TURN). Only tried between two browsers
      on one machine, with made-up cameras.
- [ ] Calls in the Android app: the permission questions, the speaker, echo,
      and the small box over the world. It's built but not run on a phone.

- [ ] The new land and lawn on the web and on a phone: how smoothly it runs,
      above all just after arriving. Only seen in the desktop app.

- [ ] The wilderness on the web and on a phone: mist and sky change going in
      and out, tapping the drop beside an island's edge offers the jump. It's
      only been seen in the desktop app.

- [ ] Android: touch works in the world with the APK of 47ea58a, and the
      drawer still doesn't slide out over it.
- [ ] The book no longer shakes as the camera moves (1789ad1). If it does, the
      camera can be held until the end of the frame in Petrichor64 instead.
