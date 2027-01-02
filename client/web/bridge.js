// The web page around the game: what the game can't do from inside the
// engine. Lua can only reach out through `conn`, so the VM worker gets a
// socket that leads here instead of the network (bridge-worker.js: a `conn`
// to /sosh-bridge, over a BroadcastChannel this page names). The game
// (client/scripts/web.lua) sends its wishes on it as `sosh;key=value;...`:
//
//   play=<key>,x,y,w,h   run that shared cart (/play/<key>) in a sandboxed
//                        frame over that part of the canvas (fractions of
//                        it): the game leaves room for it in its chat
//   ticket=<t>           the open chat's share ticket (Sosh.Media.ticket):
//                        a picture dropped on the page, pasted, or picked
//                        goes there. Only lets us post pictures to that one
//                        chat for an hour; the page never sees the session
//   pick=<n>             opens the file picker each time n goes up (the
//                        game's attach button)
//   screen=<name>        the game's screen, set as <html data-sosh-screen>
//                        (in the Android app it says only this)
//
// It is also the page's side of the crafting book (the game's blueprints book):
//
//   soshCall(name, ...args)   the page (or the app, through evaluateJavascript)
//                             calls a global function of the cart by name
//                             (`<petrichor-64>`'s `el.call`): book_open(),
//                             book_close(), book_search(text), book_show(item),
//                             book_mode(on). A global, so it works from the
//                             browser's console too. Calls made before the
//                             element is defined are kept here, then the
//                             element and the engine keep them until the cart
//                             has loaded
//   the cart's `call` events  (the cart calling back: `book` with "open" or
//                             "closed", `book_step` with (recipe, spread)) go
//                             to `SoshHost.call(name, argsJson)` when the app
//                             put a `SoshHost` object on window (Android's
//                             WebView does); in a browser there is none
//   sosh-book                 in the user agent (the app's book screen) puts
//                             the game in book mode: book_mode(true), once, at
//                             load. The marker is read here, not in Lua; the
//                             socket never needs it, and with no
//                             `sosh-enter/<id>` no world is entered
//
// The page is sosh's own (client/web/index.html): one <petrichor-64> filling
// the window. Its `title` events (the game's attr{title}) become
// document.title, which the element leaves alone.
//
// The cart's own page fences it off from sosh (play.js and its policy); the
// frame's sandbox adds no popups, no top-level navigation, no forms.
(function () {
  const PREFIX = "sosh;";
  const ACCEPT = "image/png,image/jpeg,image/gif,image/webp,.png,.jpg,.jpeg,.gif,.webp";
  let canvas = null;
  let state = {};
  let frame = null;
  let frameKey = null;
  let ticket = null;

  function parse(alt) {
    const out = {};
    if (!alt || !alt.startsWith(PREFIX)) return out;
    for (const part of alt.slice(PREFIX.length).split(";")) {
      const i = part.indexOf("=");
      if (i > 0) out[part.slice(0, i)] = part.slice(i + 1);
    }
    return out;
  }

  // the worker the engine spawns learns which channel is ours from its URL
  const id = Math.random().toString(36).slice(2) + Date.now().toString(36);
  const channel = new BroadcastChannel("sosh-bridge-" + id);
  channel.onmessage = (e) => {
    if (e.data && e.data.to === "page") apply(String(e.data.text));
  };
  const RealWorker = window.Worker;
  window.Worker = class extends RealWorker {
    constructor(url, opts) {
      const u = new URL(String(url), location.href);
      if (u.pathname === "/worker.js" && u.origin === location.origin) u.searchParams.set("bridge", id);
      super(u.pathname === "/worker.js" ? u.pathname + u.search : url, opts);
    }
  };

  function apply(text) {
    const s = parse(text);
    // which screen the game is on, for whoever holds the page (the
    // Android app's spinner waits for "world")
    if (s.screen) document.documentElement.dataset.soshScreen = s.screen;
    ticket = s.ticket || null;
    play(s.play);
    if (s.pick !== undefined && state.pick !== undefined && s.pick !== state.pick) pick();
    state = s;
  }

  // -- a shared cart over the chat

  function play(spec) {
    if (!spec) {
      if (frame) frame.remove();
      frame = null;
      frameKey = null;
      return;
    }
    const [key, x, y, w, h] = spec.split(",");
    if (!/^[A-Za-z0-9_-]+$/.test(key)) return;
    if (frameKey !== key) {
      if (frame) frame.remove();
      frame = document.createElement("iframe");
      frame.src = "/play/" + key;
      frame.title = "a shared game";
      frame.setAttribute("sandbox", "allow-scripts allow-same-origin allow-pointer-lock");
      frame.setAttribute("allow", "autoplay; gamepad");
      frame.setAttribute("referrerpolicy", "no-referrer");
      Object.assign(frame.style, {
        position: "fixed",
        border: "0",
        borderRadius: "6px",
        background: "#241E4E",
        zIndex: "10",
      });
      document.body.appendChild(frame);
      frameKey = key;
    }
    frame.dataset.rect = [x, y, w, h].join(",");
    place();
  }

  function place() {
    if (!frame || !canvas) return;
    const [x, y, w, h] = frame.dataset.rect.split(",").map(Number);
    const r = canvas.getBoundingClientRect();
    frame.style.left = r.left + x * r.width + "px";
    frame.style.top = r.top + y * r.height + "px";
    frame.style.width = w * r.width + "px";
    frame.style.height = h * r.height + "px";
  }
  window.addEventListener("resize", place);

  // -- a call over the game
  //
  // The game hands us a ticket (`host.call("call_open", ticket)`, calls.lua)
  // and the call's own page (/call, call.js) goes in a frame of ours that can
  // be moved and made big. It tells us when it's joined or left, and sends the
  // small frames the game asked for (`call_want`), which go on to the game.
  // In the Android app the call is the app's, so none of this happens there.

  let call = null;

  function openCall(t) {
    if (call) {
      call.box.classList.remove("small");
      return;
    }
    if (!/^[A-Za-z0-9_.\-=]+$/.test(t)) return;
    const box = document.createElement("div");
    box.id = "sosh-call";
    const bar = document.createElement("div");
    const size = document.createElement("button");
    const shut = document.createElement("button");
    const f = document.createElement("iframe");
    bar.className = "bar";
    bar.textContent = "call";
    size.textContent = "small";
    shut.textContent = "close";
    size.type = shut.type = "button";
    f.title = "call";
    f.allow = "camera; microphone; autoplay";
    f.src = "/call#" + t;
    size.onclick = () => {
      size.textContent = box.classList.toggle("small") ? "big" : "small";
    };
    shut.onclick = closeCall;
    bar.append(size, shut);
    box.append(bar, f);
    for (const e of ["keydown", "keyup", "wheel", "mousedown", "touchstart"]) box.addEventListener(e, (x) => x.stopPropagation());
    // dragged by its bar, and never off the window
    bar.onpointerdown = (e) => {
      if (e.target !== bar) return;
      const r = box.getBoundingClientRect();
      const dx = e.clientX - r.left;
      const dy = e.clientY - r.top;
      bar.setPointerCapture(e.pointerId);
      bar.onpointermove = (m) => {
        box.style.left = Math.max(0, Math.min(innerWidth - r.width, m.clientX - dx)) + "px";
        box.style.top = Math.max(0, Math.min(innerHeight - 40, m.clientY - dy)) + "px";
      };
      bar.onpointerup = bar.onpointercancel = () => (bar.onpointermove = null);
    };
    document.body.appendChild(box);
    call = { box, f };
  }

  function closeCall() {
    if (!call) return;
    call.box.remove();
    call = null;
    soshCall("call_state", "left");
  }

  window.addEventListener("message", (e) => {
    if (!call || e.origin !== location.origin || e.source !== call.f.contentWindow) return;
    const m = e.data && e.data.soshCall;
    if (!m) return;
    if (m.say === "joined" || m.say === "left") soshCall("call_state", m.say);
    else if (m.say === "frame") soshCall("call_frame", String(m.handle), m.w, m.h, String(m.px));
  });

  // What the game calls that's for this page, not an app around it.
  function wished(name, args) {
    if (name === "call_open") openCall(String(args[0] || ""));
    else if (name === "call_want" && call) {
      const want = String(args[0] || "").split(",").filter(Boolean);
      call.f.contentWindow.postMessage({ soshWant: want }, location.origin);
    }
  }

  // -- sharing pictures and carts into the open chat

  function pick() {
    const input = document.createElement("input");
    input.type = "file";
    input.accept = ACCEPT;
    input.multiple = true;
    input.onchange = () => {
      for (const f of input.files) upload(f);
    };
    input.click();
  }

  async function upload(file) {
    if (!ticket) {
      toast("Open a chat to share a picture there.");
      return;
    }
    if (file.size > 8 * 1024 * 1024) {
      toast("That's over 8 MB.");
      return;
    }
    const url = "/api/media/shared?ticket=" + encodeURIComponent(ticket) + "&name=" + encodeURIComponent(file.name || "picture");
    try {
      const r = await fetch(url, { method: "POST", body: file, headers: { "content-type": "application/octet-stream" } });
      if (!r.ok) {
        const why = (await r.json().catch(() => ({}))).error;
        toast(
          {
            bad_media: "Only png, jpeg, gif and webp pictures (and games).",
            too_big: "That's over 8 MB.",
            rate_limited: "Too many at once: wait a little.",
            expired: "Sharing timed out: reopen the chat.",
          }[why] || "Couldn't share that.",
        );
      }
    } catch (e) {
      toast("Couldn't share that: offline?");
    }
  }

  // right-drag turns the camera (tools.lua), so no menu over the game
  window.addEventListener("contextmenu", (e) => {
    if (e.target && e.target.closest && e.target.closest("petrichor-64, canvas")) e.preventDefault();
  });
  window.addEventListener("paste", (e) => {
    const files = [...(e.clipboardData ? e.clipboardData.files : [])];
    if (files.length && ticket) {
      e.preventDefault();
      files.forEach(upload);
    }
  });
  window.addEventListener("dragover", (e) => {
    if (ticket && e.dataTransfer && [...e.dataTransfer.types].includes("Files")) e.preventDefault();
  });
  window.addEventListener("drop", (e) => {
    if (!ticket || !e.dataTransfer || !e.dataTransfer.files.length) return;
    e.preventDefault();
    [...e.dataTransfer.files].forEach(upload);
  });

  let toastEl = null;
  function toast(text) {
    if (!toastEl) {
      toastEl = document.createElement("div");
      Object.assign(toastEl.style, {
        position: "fixed",
        left: "50%",
        bottom: "24px",
        transform: "translateX(-50%)",
        background: "#FFF4D6",
        color: "#4A3B2A",
        border: "2px solid #C9A86A",
        borderRadius: "14px",
        padding: "10px 16px",
        font: "600 14px system-ui, sans-serif",
        zIndex: "20",
        pointerEvents: "none",
      });
      document.body.appendChild(toastEl);
    }
    toastEl.textContent = text;
    toastEl.style.display = "block";
    clearTimeout(toast.t);
    toast.t = setTimeout(() => (toastEl.style.display = "none"), 3500);
  }

  // -- the element: the game's title, the book's calls to the cart and its
  // calls to the app

  // The page (index.html) has the element from the start; it's defined (has
  // `call`) once its module has run, which is after this classic script.
  const host = document.querySelector("petrichor-64");
  const queued = [];
  let defined = false;

  function soshCall(name, ...args) {
    if (defined) return host.call(String(name), ...args);
    queued.push([String(name), ...args]);
    if (queued.length > 256) queued.shift();
    return true;
  }
  window.soshCall = soshCall;

  if (host) {
    // the element leaves document.title alone
    host.addEventListener("title", (e) => {
      if (typeof e.detail === "string" && e.detail) document.title = e.detail;
    });
    host.addEventListener("call", (e) => {
      const d = e.detail || {};
      const h = window.SoshHost;
      if (!h || typeof h.call !== "function") return wished(String(d.name), d.args || []);
      try {
        h.call(String(d.name), JSON.stringify(d.args || []));
      } catch (err) {}
    });
    customElements.whenDefined("petrichor-64").then(() => {
      defined = true;
      while (queued.length) host.call(...queued.shift());
    });
  }

  // The book-only screen. Asked once: the element keeps calls until the
  // engine is up, and the engine keeps them until the cart has loaded and
  // run main() (Petrichor64's guide/call.md), so they can't come too early.
  // book_mode(true) opens the book too.
  if (/\bsosh-book\b/.test(navigator.userAgent)) soshCall("book_mode", true);

  // the engine adds its canvas (inside the element) after this runs
  function scan() {
    const c = (host && host.querySelector("canvas")) || document.querySelector("canvas");
    if (!c || c === canvas) return;
    canvas = c;
    new ResizeObserver(place).observe(canvas);
    place();
  }
  scan();
  new MutationObserver(scan).observe(document.documentElement, { childList: true, subtree: true });
})();
