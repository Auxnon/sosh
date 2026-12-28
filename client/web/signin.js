// Signing in on the web: a page over the game that looks and works as the
// apps' sign-in does (android AuthScreen.kt, desktop ui/auth.rs), talking to
// the same API. Once someone's in, the game is given the session
// (`web_sign_in`, client/scripts/account.lua) and this gets out of the way;
// when the game goes back to its "auth" screen (signed out there, or the
// session died) it comes back.
//
// The session stays in an HttpOnly cookie (/web/session), so the next visit
// goes straight in. Google's part is SoshWeb.GoogleController's.
//
// Not in the Android app's web views: those are signed in by user agent, or
// are only the book.
(function () {
  if (/\bsosh-(token|enter|book)\b/.test(navigator.userAgent)) return;

  const VERIFIER = "sosh-google-verifier";
  const root = document.documentElement;
  // the game leaves the sign-in screen to us
  window.soshCall("web_signin_here", true);

  const FIELDS = {
    email: { label: "Email", type: "email", autocomplete: "username", inputmode: "email", maxlength: 160 },
    handle: { label: "Handle: what everyone sees", type: "text", autocomplete: "nickname", maxlength: 16, clean: (v) => v.replace(/[^A-Za-z0-9_]/g, "") },
    code: { label: "6-digit code", type: "text", autocomplete: "one-time-code", inputmode: "numeric", maxlength: 6, clean: (v) => v.replace(/\D/g, "") },
    password: { label: "Password", type: "password", autocomplete: "current-password", maxlength: 200 },
  };
  const SIGN_IN = ["Sign in", "login"];
  // `google` is the step after Google, for someone new
  const MODES = {
    login: { title: "Sign in", go: "Sign in", fields: ["email", "password"], links: [["New here?", "register"], ["Forgot?", "forgot"]], google: true },
    register: { title: "Make an account", go: "Sign up", fields: ["email", "handle", "password"], links: [SIGN_IN, ["Have a code?", "confirm"]], google: true },
    confirm: { title: "Check your email", go: "Confirm", fields: ["email", "code"], links: [SIGN_IN, ["Send again", "resend"]] },
    forgot: { title: "Forgot your password", go: "Email me a code", fields: ["email"], links: [SIGN_IN] },
    reset: { title: "Set a new password", go: "Set password", fields: ["email", "code", "password"], links: [SIGN_IN] },
    google: { title: "Pick a handle", go: "Start playing", fields: ["handle"], links: [["Not now", "login"]] },
  };
  const WHY = {
    bad_login: "Wrong email or password.",
    unconfirmed: "Confirm your email first: we sent a new code.",
    bad_code: "That code didn't work.",
    rate_limited: "Too many tries. Wait a few minutes.",
    google_failed: "Google sign-in didn't work. Try it again.",
    google_cancelled: "Google sign-in was cancelled.",
    google_unverified: "Google hasn't verified that email address.",
    email_in_use: "That email already has an account here: sign in with its password.",
    offline: "Can't reach the server.",
  };

  const el = document.createElement("main");
  el.id = "signin";
  el.innerHTML = `
    <svg class="logo" viewBox="0 0 132 140" aria-hidden="true">
      <path fill="#3b3380" d="M66 6 122 36V100L66 134 10 100V36Z"/>
      <path fill="#2e2768" d="M10 36 66 66V134L10 100Z"/>
      <path fill="#5a50b8" stroke="#8b82d8" stroke-width="2" stroke-linejoin="round" d="M66 6 122 36 66 66 10 36Z"/>
      <path fill="#b07a45" d="M40 40H92L82 58H50Z"/>
      <ellipse fill="#7ccb5a" cx="66" cy="38" rx="30" ry="12"/>
      <path fill="#7a5230" d="M54 28h4v8h-4z"/>
      <circle fill="#4fa83a" cx="56" cy="26" r="9"/>
      <rect fill="#fff4d6" x="72" y="26" width="8" height="10" rx="3"/>
    </svg>
    <h1>sosh</h1>
    <p class="tag">islands in the sky</p>
    <p class="wait" role="status">Finding your island...</p>
    <form class="card" hidden novalidate>
      <h2></h2>
      <p class="about" hidden></p>
      <div class="fields" style="display:contents"></div>
      <p class="note" role="alert" hidden></p>
      <button class="big go" type="submit"></button>
      <div class="or" hidden>or</div>
      <button class="big google" type="button" hidden>
        <svg width="20" height="20" viewBox="0 0 48 48" aria-hidden="true"><path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z"/><path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z"/><path fill="#FBBC05" d="M10.53 28.59A14.5 14.5 0 0 1 9.77 24c0-1.6.27-3.14.76-4.59l-7.98-6.19A23.9 23.9 0 0 0 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z"/><path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z"/></svg>
        Continue with Google
      </button>
      <div class="links"></div>
    </form>
    <p class="foot"><a href="/download">Get the app</a> · <a href="/privacy">Privacy</a></p>`;
  document.body.appendChild(el);
  const $ = (s) => el.querySelector(s);
  const card = $(".card");
  const note = $(".note");

  // what's typed here isn't the game's
  for (const t of ["keydown", "keyup", "keypress", "paste", "wheel", "pointerdown", "mousedown", "touchstart"])
    el.addEventListener(t, (e) => e.stopPropagation());

  const values = { email: "", handle: "", code: "", password: "" };
  let mode = "login";
  let busy = false;
  let google = false; // is it set up on this server?
  let handoff = null; // { code, verifier }: from Google, waiting for a handle

  function say(text, ok) {
    note.textContent = text || "";
    note.className = "note " + (ok ? "ok" : "bad");
    note.hidden = !text;
  }

  function show(next, about) {
    mode = next;
    const m = MODES[mode];
    $("h2").textContent = m.title;
    $(".about").textContent = about || "";
    $(".about").hidden = !about;
    $(".go").textContent = m.go;
    $(".or").hidden = $(".google").hidden = !(m.google && google);
    $(".fields").replaceChildren(
      ...m.fields.map((name) => {
        const f = FIELDS[name];
        const label = document.createElement("label");
        const input = document.createElement("input");
        const fresh = name === "password" && mode !== "login";
        label.textContent = fresh ? "Password (10+ characters)" : f.label;
        input.name = name;
        input.type = f.type;
        input.autocomplete = fresh ? "new-password" : f.autocomplete;
        input.maxLength = f.maxlength;
        if (f.inputmode) input.inputMode = f.inputmode;
        if (name === "code") input.className = "code";
        input.autocapitalize = "none";
        input.spellcheck = false;
        input.value = values[name];
        input.addEventListener("input", () => {
          if (f.clean && f.clean(input.value) !== input.value) input.value = f.clean(input.value);
          values[name] = input.value;
        });
        label.appendChild(input);
        return label;
      }),
    );
    $(".links").replaceChildren(
      ...m.links.map(([text, to]) => {
        const b = document.createElement("button");
        b.type = "button";
        b.className = "link";
        b.textContent = text;
        b.onclick = () => (to === "resend" ? resend() : (say(""), show(to)));
        return b;
      }),
    );
    $(".wait").hidden = true;
    card.hidden = false;
    el.hidden = false;
    el.classList.remove("leaving");
    const first = [...card.querySelectorAll("input")].find((i) => !i.value);
    if (first) first.focus({ preventScroll: true });
  }

  async function api(path, body, method) {
    let r;
    try {
      r = await fetch(path, {
        method: method || (body ? "POST" : "GET"),
        headers: body ? { "content-type": "application/json" } : {},
        body: body ? JSON.stringify(body) : undefined,
        cache: "no-store",
      });
    } catch (e) {
      throw { reason: "offline" };
    }
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw { reason: j.error || "failed", errors: j.errors };
    return j;
  }

  function why(e) {
    if (e.reason === "invalid" && e.errors) {
      const [field, says] = Object.entries(e.errors)[0] || [];
      if (field) return field[0].toUpperCase() + field.slice(1) + " " + [].concat(says)[0] + ".";
    }
    return WHY[e.reason] || "That didn't work. Try again.";
  }

  // one thing at a time, with the button held down meanwhile
  async function during(work) {
    if (busy) return;
    busy = true;
    for (const b of card.querySelectorAll(".big")) b.disabled = true;
    say("");
    try {
      await work();
    } catch (e) {
      if (e.reason === "unconfirmed") show("confirm");
      if (e.reason === "google_failed" && mode === "google") show("login");
      if (!e.reason) console.error(e);
      say(why(e));
    } finally {
      busy = false;
      for (const b of card.querySelectorAll(".big")) b.disabled = false;
    }
  }

  card.addEventListener("submit", (e) => {
    e.preventDefault();
    const { email, handle, code, password } = values;
    during(async () => {
      if (mode === "login") await enter(await api("/api/auth/login", { email, password }));
      else if (mode === "register") {
        const r = await api("/api/auth/register", { email, handle, password });
        if (r.token) return enter(r);
        show("confirm", "We emailed a code to " + email.trim() + ".");
      } else if (mode === "confirm") await enter(await api("/api/auth/confirm", { email, code }));
      else if (mode === "forgot") {
        await api("/api/auth/forgot", { email });
        values.code = values.password = "";
        show("reset", "If that's an account, a code is on its way.");
      } else if (mode === "reset") await enter(await api("/api/auth/reset", { email, code, password }));
      else if (mode === "google") await enter(await api("/api/auth/google", { ...handoff, handle }));
    });
  });

  function resend() {
    during(async () => {
      await api("/api/auth/resend", { email: values.email });
      say("Sent again: look for the newest one.", true);
    });
  }

  // -- Google

  const b64 = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

  $(".google").onclick = () =>
    during(async () => {
      const verifier = b64(crypto.getRandomValues(new Uint8Array(32)));
      const challenge = b64(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
      sessionStorage.setItem(VERIFIER, verifier);
      location.href = "/auth/google?client=web&challenge=" + challenge;
    });

  // back from Google, with an answer in the fragment?
  async function fromGoogle() {
    const m = /^#google(_error)?=(.+)$/.exec(location.hash);
    if (!m) return false;
    history.replaceState(null, "", location.pathname + location.search);
    const verifier = sessionStorage.getItem(VERIFIER);
    sessionStorage.removeItem(VERIFIER);
    if (m[1] || !verifier) throw { reason: m[1] ? m[2] : "google_failed" };
    const r = await api("/api/auth/google", { code: m[2], verifier });
    if (r.status === "handle") {
      handoff = { code: m[2], verifier };
      values.handle = r.suggestion || "";
      show("google", "You're new here! " + r.email + " is your sign-in; this is the name everyone sees.");
    } else await enter(r);
    return true;
  }

  // -- in, and out again

  let inside = false; // has the game got past its sign-in screen since?

  async function enter(session, kept) {
    if (!kept) await api("/web/session", { token: session.token }).catch(() => {}); // (then it's only for this visit)
    values.password = values.code = "";
    handoff = null;
    inside = false;
    // only the page's own box is on screen till the game has moved on
    card.hidden = true;
    $(".wait").textContent = "Finding your island...";
    $(".wait").hidden = false;
    window.soshCall("web_sign_in", session.token, session.user.id, session.user.handle);
  }

  function screenChanged() {
    const s = root.dataset.soshScreen;
    if (!s) return;
    if (s !== "auth") {
      if (inside) return;
      inside = true;
      el.classList.add("leaving");
      setTimeout(() => {
        if (!inside) return;
        el.hidden = true;
        const c = document.querySelector("canvas");
        if (c) c.focus();
      }, 250);
    } else if (inside) {
      inside = false;
      api("/web/session", null, "DELETE").catch(() => {});
      say("");
      show("login");
    }
  }
  new MutationObserver(screenChanged).observe(root, { attributes: true, attributeFilter: ["data-sosh-screen"] });

  (async () => {
    const options = api("/api/auth/options").then((o) => (google = !!o.google && !!(window.crypto && crypto.subtle)), () => {});
    try {
      if (await fromGoogle()) return;
      const s = await api("/web/session");
      if (s.user) return enter(s, true);
      await options;
      show("login");
    } catch (e) {
      await options;
      show("login");
      say(why(e));
    }
  })();
})();
