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

## To check on a device

- [ ] Android: touch works in the world with the APK of 47ea58a, and the
      drawer still doesn't slide out over it.
- [ ] The book no longer shakes as the camera moves (1789ad1). If it does, the
      camera can be held until the end of the frame in Petrichor64 instead.
