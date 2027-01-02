// A voice and video call, straight between the people in it (WebRTC).
//
// The server (Sosh.Calls, SoshWeb.CallChannel) only says who's there and
// passes their introductions along; sound and pictures never touch it. So
// everyone in a call can see everyone else's IP address, and nothing here
// looks for a way out, nor does the server tell anyone we're here, till the
// warning in call.html has been agreed to. It's asked every time: who's in a
// call changes.
//
// The page comes with a ticket after the `#` (`call_ticket` on user:<id>):
// good for this one chat's calls, as this one person, for a few hours. It's
// taken off the address at once.
//
// Everyone sends to everyone. Whoever came last makes the offer, with a
// place for one sound and one picture each way; turning the microphone or
// camera on only puts something in that place, so nothing's negotiated twice.
// Pairs who can't reach each other directly are told so (no relay: TODO.md).
//
// Who's around the page, if anyone, hears of it by `tell`: the web page with
// the game in it (bridge.js, by postMessage) or the Android app
// (`SoshCall.say(json)`): {say: "joined" | "left" | "frame", ...}. They can
// ask for small frames of somebody ({want: [handles]}), for the live
// paintings in the world (client/scripts/paint.lua).
(function () {
  const $ = (id) => document.getElementById(id);
  const framed = window.parent !== window;
  const KEY = "sosh-call-ticket";

  // -- the ticket

  let ticket = location.hash.slice(1);
  try {
    if (ticket) sessionStorage.setItem(KEY, ticket);
    else ticket = sessionStorage.getItem(KEY) || "";
  } catch (e) {}
  if (location.hash) history.replaceState(null, "", location.pathname);

  function tell(msg) {
    if (framed) window.parent.postMessage({ soshCall: msg }, location.origin);
    else if (window.SoshCall && typeof window.SoshCall.say === "function") window.SoshCall.say(JSON.stringify(msg));
  }

  // -- a Phoenix socket with one channel on it

  let ws = null;
  let topic = null;
  let ref = 0;
  let beat = 0;
  const waiting = new Map();

  function push(event, payload, on) {
    const r = String(++ref);
    const done = new Promise((ok, no) => waiting.set(r, { ok, no }));
    // most pushes want no answer: a refusal of those isn't an accident
    done.catch(() => {});
    if (ws && ws.readyState === 1) ws.send(JSON.stringify(["1", r, on || topic, event, payload]));
    return done;
  }

  function connect(place) {
    topic = "call:" + place;
    return new Promise((ok, no) => {
      const u = new URL("/socket/websocket", location.href);
      u.protocol = u.protocol === "https:" ? "wss:" : "ws:";
      u.search = "?vsn=2.0.0&call_token=" + encodeURIComponent(ticket);
      const s = new WebSocket(u);
      ws = s;
      s.onopen = () => push("phx_join", {}).then(ok, no);
      s.onclose = () => {
        clearInterval(beat);
        no({ reason: "offline" });
        if (ws === s) lost();
      };
      s.onmessage = (e) => {
        const [, r, t, event, payload] = JSON.parse(e.data);
        if (event === "phx_reply") {
          const w = waiting.get(r);
          waiting.delete(r);
          if (w) payload.status === "ok" ? w.ok(payload.response) : w.no(payload.response || {});
        } else if (t === topic) heard(event, payload);
      };
      clearInterval(beat);
      beat = setInterval(() => {
        if (s.readyState === 1) s.send(JSON.stringify([null, String(++ref), "phoenix", "heartbeat", {}]));
      }, 30000);
    });
  }

  function hang() {
    const s = ws;
    ws = null;
    clearInterval(beat);
    if (s) s.close();
  }

  // The place is in the ticket (signed, not secret): {user id, "dm:3"}, in
  // Erlang's own format, where the place is plain to read.
  function placeOf(t) {
    try {
      const body = atob(t.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"));
      const m = /(server|dm):\d+/.exec(body);
      return m && m[0];
    } catch (e) {
      return null;
    }
  }

  // -- the door: what joining gives away

  const WHY = {
    full: "This call is full.",
    calls_off: "The owner has turned calls off here.",
    forbidden: "You can't join this call any more.",
    offline: "Can't reach the server.",
    signed_out: "You're signed out: open the call again.",
  };
  let ice = [];
  let me = null; // {id, handle}
  let most = 8;

  function show(id) {
    for (const m of ["door", "call", "over"]) $(m).hidden = m !== id;
  }

  function over(title, about, again) {
    $("over").querySelector("h1").textContent = title;
    $("over").querySelector("p").textContent = about || "";
    $("again").hidden = !again;
    show("over");
  }

  function names(list) {
    const n = [...new Set(list)];
    if (n.length <= 1) return n.join("");
    return n.slice(0, -1).join(", ") + " and " + n[n.length - 1];
  }

  async function door() {
    const place = placeOf(ticket);
    if (!place) return over("No call here", "Open it from a chat in sosh.");
    try {
      const r = await connect(place);
      ice = r.ice;
      most = r.most;
      me = { id: null, handle: r.handle };
      document.title = r.title + " - sosh call";
      title = r.title;
      atDoor(r.people.map((p) => p.handle));
      show("door");
      // (nothing's focused: that would scroll the warning away)
      scrollTo(0, 0);
    } catch (e) {
      hang();
      over("Can't join", WHY[e.reason] || "That call couldn't be opened.", true);
    }
  }

  let title = "";
  function atDoor(handles) {
    const here = names(handles);
    $("who").textContent = here ? "In the call with " + title + " now: " + here + "." : "Nobody's in the call with " + title + " yet.";
  }

  $("no").onclick = () => leave("You didn't join", "Nobody was told you were here.");
  $("yes").onclick = async () => {
    if (!window.RTCPeerConnection) return why("This browser can't do calls.");
    $("yes").disabled = true;
    try {
      const r = await push("enter", { agreed: true });
      me.id = r.id;
      show("call");
      tile(me.id, me.handle, true);
      for (const p of r.people) meet(p, true);
      count();
      tell({ say: "joined" });
    } catch (e) {
      why(WHY[e.reason] || "That didn't work: try again.");
    }
    $("yes").disabled = false;
  };

  function why(text) {
    $("why").textContent = text;
    $("why").hidden = !text;
  }

  // -- the others

  const peers = new Map(); // id -> peer
  const mine = { mic: null, cam: null, facing: "user" }; // our tracks

  function meet(p, calling) {
    if (peers.has(p.id)) return;
    const pc = new RTCPeerConnection({ iceServers: ice });
    const t = tile(p.id, p.handle, false);
    const peer = { id: p.id, handle: p.handle, pc, t, calling, tries: 0, early: [], mic: p.mic, cam: p.cam, chain: Promise.resolve() };
    peers.set(p.id, peer);
    const stream = new MediaStream();
    t.video.srcObject = stream;
    pc.ontrack = (e) => {
      stream.addTrack(e.track);
      t.video.play().catch(() => note("Tap to hear the call."));
      if (e.track.kind === "audio") listen(peer, new MediaStream([e.track]));
    };
    pc.onicecandidate = (e) => signal(peer, { ice: e.candidate });
    pc.onconnectionstatechange = () => changed(peer);
    if (calling) {
      pc.addTransceiver("audio", { direction: "sendrecv" });
      pc.addTransceiver("video", { direction: "sendrecv" });
      offer(peer, false);
    }
    dress(peer);
    say(peer, "connecting...");
  }

  function signal(peer, data) {
    push("signal", { to: peer.id, data: JSON.stringify(data) });
  }

  async function offer(peer, restart) {
    try {
      await fill(peer);
      await peer.pc.setLocalDescription(await peer.pc.createOffer({ iceRestart: restart }));
      signal(peer, { sdp: peer.pc.localDescription });
    } catch (e) {
      if (peers.has(peer.id)) say(peer, "couldn't connect");
    }
  }

  // Ours into the places made for it, and no more than the line can carry:
  // everything goes out once for each of the others.
  async function fill(peer) {
    for (const tr of peer.pc.getTransceivers()) {
      const kind = tr.receiver.track.kind;
      if (tr.direction !== "sendrecv" && !tr.stopped) tr.direction = "sendrecv";
      await tr.sender.replaceTrack(kind === "audio" ? mine.mic : mine.cam);
    }
  }

  function limit() {
    const n = peers.size;
    const most = n <= 1 ? 900_000 : n <= 3 ? 400_000 : 200_000;
    for (const p of peers.values())
      for (const s of p.pc.getSenders()) {
        if (!s.track || s.track.kind !== "video") continue;
        const q = s.getParameters();
        if (!q.encodings || !q.encodings.length || q.encodings[0].maxBitrate === most) continue;
        q.encodings[0].maxBitrate = most;
        s.setParameters(q).catch(() => {});
      }
  }

  // Introductions are dealt with in the order they came, one at a time.
  function introduced(from, data) {
    const peer = peers.get(from);
    if (!peer) return;
    let d;
    try {
      d = JSON.parse(data);
    } catch (e) {
      return;
    }
    peer.chain = peer.chain.then(() => take(peer, d)).catch(() => {});
  }

  async function take(peer, d) {
    const pc = peer.pc;
    if (d.sdp) {
      // only whoever's calling offers, only the other answers
      if ((d.sdp.type === "offer") === peer.calling) return;
      await pc.setRemoteDescription(d.sdp);
      if (d.sdp.type === "offer") {
        await fill(peer);
        await pc.setLocalDescription(await pc.createAnswer());
        signal(peer, { sdp: pc.localDescription });
      }
      for (const c of peer.early.splice(0)) await pc.addIceCandidate(c).catch(() => {});
    } else if ("ice" in d) {
      if (!pc.remoteDescription) peer.early.push(d.ice);
      else await pc.addIceCandidate(d.ice);
    }
  }

  function changed(peer) {
    const s = peer.pc.connectionState;
    if (s === "connected") {
      peer.tries = 0;
      say(peer, "");
      limit();
    } else if (s === "disconnected") {
      say(peer, "reconnecting...");
    } else if (s === "failed") {
      if (peer.calling && peer.tries++ < 2) {
        say(peer, "reconnecting...");
        offer(peer, true);
      } else if (!peer.calling && peer.tries++ < 2) {
        say(peer, "reconnecting...");
      } else {
        say(peer, "can't reach them directly");
        note("You and " + peer.handle + " can't connect directly: one of your networks doesn't allow it.");
      }
    }
  }

  function gone(id) {
    const p = peers.get(id);
    if (!p) return;
    peers.delete(id);
    p.pc.close();
    if (p.ears) p.ears.disconnect();
    p.t.el.remove();
    count();
    limit();
  }

  function heard(event, p) {
    if (event === "entered") {
      meet(p, false);
      count();
    } else if (event === "waiting") atDoor(p.people);
    else if (event === "left") gone(p.id);
    else if (event === "signal") introduced(p.from, p.data);
    else if (event === "state") {
      const q = peers.get(p.id);
      if (!q) return;
      q.mic = p.mic;
      q.cam = p.cam;
      dress(q);
    } else if (event === "ended") leave("The call's over", WHY[p.reason] || "You're not in that chat any more.", true);
  }

  // -- tiles

  function tile(id, handle, own) {
    const el = document.createElement("div");
    el.className = "tile" + (own ? " me" : "");
    const face = document.createElement("div");
    face.className = "face";
    face.textContent = handle.slice(0, 1);
    const video = document.createElement("video");
    video.autoplay = video.playsInline = true;
    video.muted = own;
    const name = document.createElement("div");
    name.className = "name";
    name.textContent = own ? handle + " (you)" : handle;
    const sayEl = document.createElement("div");
    sayEl.className = "say";
    el.append(face, video, name, sayEl);
    $("tiles").appendChild(el);
    const t = { el, video, name, say: sayEl, handle };
    if (own) me.t = t;
    return t;
  }

  function count() {
    $("tiles").dataset.n = Math.min(peers.size + 1, 8);
  }

  function say(peer, text) {
    peer.t.say.textContent = text;
  }

  function dress(p) {
    p.t.el.classList.toggle("seen", !!p.cam);
    p.t.name.textContent = p.handle + (p.mic ? "" : " - muted");
  }

  let noteTimer = 0;
  function note(text) {
    $("note").textContent = text;
    $("note").hidden = false;
    clearTimeout(noteTimer);
    noteTimer = setTimeout(() => ($("note").hidden = true), 7000);
  }
  // a browser may hold sound back till the page is touched
  document.addEventListener("pointerdown", () => {
    for (const p of peers.values()) p.t.video.play().catch(() => {});
    if (audio && audio.state === "suspended") audio.resume();
  });

  // who's talking: a green edge
  let audio = null;
  function listen(peer, stream) {
    try {
      audio = audio || new AudioContext();
      const a = audio.createAnalyser();
      a.fftSize = 512;
      audio.createMediaStreamSource(stream).connect(a);
      peer.ears = a;
    } catch (e) {}
  }
  const buf = new Uint8Array(512);
  setInterval(() => {
    for (const p of peers.values()) {
      if (!p.ears) continue;
      p.ears.getByteTimeDomainData(buf);
      let top = 0;
      for (const v of buf) top = Math.max(top, Math.abs(v - 128));
      p.t.el.classList.toggle("talking", p.mic && top > 6);
    }
  }, 200);

  // -- our microphone and camera

  const NO = {
    NotAllowedError: "isn't allowed: let this page use it in your settings.",
    NotFoundError: "wasn't found.",
    NotReadableError: "is in use by something else.",
  };

  async function get(what, name) {
    if (!navigator.mediaDevices) {
      note("This page needs https to use your " + name + ".");
      return null;
    }
    try {
      const s = await navigator.mediaDevices.getUserMedia(what);
      return s.getTracks()[0];
    } catch (e) {
      note("Your " + name + " " + (NO[e.name] || "couldn't be turned on."));
      return null;
    }
  }

  function buttons() {
    $("mic").textContent = mine.mic ? "mic on" : "mic off";
    $("cam").textContent = mine.cam ? "camera on" : "camera off";
    $("mic").setAttribute("aria-pressed", String(!!mine.mic));
    $("cam").setAttribute("aria-pressed", String(!!mine.cam));
  }

  async function changedMine() {
    buttons();
    if (me.t) {
      me.t.video.srcObject = mine.cam ? new MediaStream([mine.cam]) : null;
      me.t.el.classList.toggle("seen", !!mine.cam);
      me.t.el.classList.toggle("back", mine.facing !== "user");
    }
    push("state", { mic: !!mine.mic, cam: !!mine.cam });
    for (const p of peers.values()) {
      // one whose introduction isn't done is given it then
      if (p.pc.remoteDescription) await fill(p).catch(() => {});
    }
    limit();
  }

  // One at a time: a second press while the first asks is dropped. If the
  // call was left meanwhile, whatever was turned on is turned off again.
  function toggling(button, work) {
    let busy = false;
    button.onclick = async () => {
      if (busy) return;
      busy = true;
      try {
        await work();
      } finally {
        busy = false;
      }
    };
  }

  function keep(kind, track) {
    if (!track) return;
    if (!me.id) return track.stop();
    mine[kind] = track;
    // unplugged, or taken back by the system
    track.onended = () => {
      if (mine[kind] !== track) return;
      mine[kind] = null;
      changedMine();
    };
  }

  toggling($("mic"), async () => {
    if (mine.mic) {
      mine.mic.stop();
      mine.mic = null;
    } else keep("mic", await get({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } }, "microphone"));
    await changedMine();
  });

  async function camera() {
    return get({ video: { width: { ideal: 640 }, height: { ideal: 360 }, frameRate: { max: 24 }, facingMode: mine.facing } }, "camera");
  }

  toggling($("cam"), async () => {
    if (mine.cam) {
      mine.cam.stop();
      mine.cam = null;
    } else {
      const on = [...peers.values()].filter((p) => p.cam).length;
      if (on >= 6) return note("Six cameras is as many as a call can carry.");
      keep("cam", await camera());
      const all = navigator.mediaDevices ? await navigator.mediaDevices.enumerateDevices() : [];
      $("flip").hidden = !mine.cam || all.filter((d) => d.kind === "videoinput").length < 2;
    }
    if (!mine.cam) $("flip").hidden = true;
    await changedMine();
  });

  toggling($("flip"), async () => {
    if (!mine.cam) return;
    mine.cam.stop();
    mine.cam = null;
    mine.facing = mine.facing === "user" ? "environment" : "user";
    keep("cam", await camera());
    await changedMine();
  });

  // -- leaving

  function clear() {
    for (const k of ["mic", "cam"]) {
      if (mine[k]) mine[k].stop();
      mine[k] = null;
    }
    for (const id of [...peers.keys()]) gone(id);
    $("tiles").replaceChildren();
    $("flip").hidden = true;
    if (me) me.id = null;
    buttons();
  }

  function leave(title, about, ended) {
    hang();
    clear();
    over(title || "You left the call", about || (framed ? "" : "You can close this page."), !ended);
    tell({ say: "left" });
  }
  $("leave").onclick = () => leave();
  $("again").onclick = () => {
    why("");
    door();
  };
  window.addEventListener("pagehide", () => {
    hang();
    clear();
  });

  // The line to the server went. What's between us and the others doesn't
  // need it, but nobody could come or go: come in afresh.
  function lost() {
    if ($("over").hidden === false) return;
    const was = me && me.id;
    clear();
    over(was ? "The call dropped" : "Can't join", WHY.offline, true);
    tell({ say: "left" });
  }

  // -- frames for the world's live paintings: 60 by 45, in 64 set colours
  // (four steps each of red, green and blue), a letter a pixel

  const W = 60;
  const H = 45;
  const LETTERS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_";
  const DITHER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
  let want = [];
  let pad = null;

  function frame(t) {
    const v = t.video;
    if (!v.videoWidth || !t.el.classList.contains("seen")) return null;
    if (!pad) {
      const c = document.createElement("canvas");
      c.width = W;
      c.height = H;
      pad = c.getContext("2d", { willReadFrequently: true });
    }
    const k = Math.max(W / v.videoWidth, H / v.videoHeight);
    const w = v.videoWidth * k;
    const h = v.videoHeight * k;
    pad.drawImage(v, (W - w) / 2, (H - h) / 2, w, h);
    const px = pad.getImageData(0, 0, W, H).data;
    let out = "";
    for (let i = 0, n = 0; i < px.length; i += 4, n++) {
      const d = ((DITHER[(((n / W) | 0) % 4) * 4 + (n % W) % 4] + 0.5) / 16 - 0.5) * 60;
      const q = (x) => Math.max(0, Math.min(3, Math.round((x + d) / 85)));
      out += LETTERS[q(px[i]) * 16 + q(px[i + 1]) * 4 + q(px[i + 2])];
    }
    return out;
  }

  let turn = 0;
  setInterval(() => {
    if (!me || !me.id || !want.length) return;
    // one of them at a time, round and round
    const all = [me.t && { handle: me.handle, t: me.t }, ...[...peers.values()].map((p) => ({ handle: p.handle, t: p.t }))].filter(
      (p) => p && want.includes(p.handle),
    );
    if (!all.length) return;
    const p = all[turn++ % all.length];
    const px = frame(p.t);
    tell({ say: "frame", handle: p.handle, w: px ? W : 0, h: px ? H : 0, px: px || "" });
  }, 160);

  function asked(list) {
    want = Array.isArray(list) ? list.filter((h) => typeof h === "string").slice(0, 8) : [];
  }
  window.addEventListener("message", (e) => {
    if (e.origin === location.origin && e.source === window.parent && e.data && e.data.soshWant) asked(e.data.soshWant);
  });
  // (the Android app's way in)
  window.soshWant = asked;

  buttons();
  door();
})();
