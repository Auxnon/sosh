# The test server (sosh-test.makeavoy.com): a handoff for an agent

You're on the owner's own NixOS machine, the one that serves makeavoy.com,
with root (sudo). The goal: a second sosh at https://sosh-test.makeavoy.com
for trying unreleased builds. The live one, https://sosh.makeavoy.com, runs
on Google Cloud (`deploy/gcp/README.md`). It isn't on this machine: leave it,
its DNS record and its secrets alone.

This adds to `deploy/AGENT.md`, the runbook for sosh on this machine. Its
rules hold here too (above all: never delete, overwrite or print
`/var/lib/sosh/env`, and never touch `/var/lib/sosh/postgres`). This file
only says what's different.

```
apps, browser ─▶ Cloudflare (proxied) ─▶ site-delta :443 ─▶ 127.0.0.1:4000 sosh ─▶ sosh-db
```

## Where things stood on 2026-12-27

- `sosh-test.makeavoy.com` resolves, through Cloudflare, and reaches
  site-delta, but shows the makeavoy.com page: site-delta only passes the
  exact name `sosh.makeavoy.com` on to sosh. Step 2 fixes that.
- This machine ran sosh before the live one moved, as `sosh.makeavoy.com`.
  Whether it's still installed or running wasn't checked. Step 1 finds out.
- The apps' server picker lists the address already ("sosh test"). It asks
  `/api/client` first, and says "There's no sosh at ..." until this is done.

## 1. sosh, under its new name

Look first (`deploy/AGENT.md` step 1). If sosh was never installed here, do
its steps 2 to 5. Either way the service needs the test name, in the NixOS
configuration:

```nix
services.sosh = {
  enable = true;
  environmentFile = "/var/lib/sosh/env";
  host = "sosh-test.makeavoy.com";      # links, websocket origins, Google's way back
  environment.MAIL_FROM_NAME = "sosh test";
};
```

If there's a database from before, ask the owner whether to keep it before
going on. Keeping it is fine: migrations run on start.

Then bring the checkout and the image up to date:

```sh
sudo git -C /srv/sosh pull --ff-only
# with a flake config: `nix flake update sosh` in /etc/nixos (the input may have another name)
sudo nixos-rebuild test
sudo sosh-deploy build main     # what's on main, built here: 15 to 40 minutes, ~4 GB RAM, ~15 GB disk
# or, quicker: sudo sosh-deploy release   (0.3.0 or newer)
curl -s http://127.0.0.1:4000/api/client        # {"ok":true,...}
```

## 2. site-delta: pass the name on

In github.com/Auxnon/site-delta, `src/main.rs`, the `match` on the host name
in `main` sends `SOSH_HOST` to `sosh_proxy`. Send the test name there too:

```rust
SOSH_HOST | "sosh-test.makeavoy.com" => Ok(sosh_proxy(client, peer, request).await.into_response()),
```

`sosh_proxy` fills in a missing `Host` header with `SOSH_HOST`; give it the
name that was asked for instead. Don't use `proxy_serve`, which the other
subdomains go through, without checking that it carries websockets and sets
`x-real-ip` from `CF-Connecting-IP`: sosh's sign-in limits go by that, and
without it everyone shares one.

Both names now reach the sosh on this machine. That's harmless, as DNS sends
`sosh.makeavoy.com` to Google Cloud.

Commit it on a branch and ask the owner before merging. Then rebuild and
restart as site-delta's `DEPLOY.md` says ("Updating"). It serves makeavoy.com
and petrichor64.app too: check both afterwards, and use its "Rolling back" if
either breaks.

The certificate has to cover the name: `*.makeavoy.com` does.

## 3. Signing in

The secrets stay on this machine. Don't copy any from the live server, and
don't have the owner paste one into a chat: they edit `/var/lib/sosh/env`
themselves, then `sudo systemctl restart podman-sosh`.

- **Email**: without `SMTP_HOST`, codes are only written to the log
  (`journalctl -u podman-sosh | grep -A8 Subject`). For a private test server
  that may be what the owner wants, since nobody else can finish signing up.
  To send real ones, they add the `SMTP_*` lines from `deploy/env.example`.
- **Google**: the button is hidden without keys. For it, the owner makes a
  second **Web application** client in the same Google Cloud project, with
  the redirect URI `https://sosh-test.makeavoy.com/auth/google/callback`, and
  puts its id and secret in the env file.
- Leave `SOSH_MIN_ANDROID` and `SOSH_MIN_DESKTOP` unset here, unless the
  update screen is what's being tested.

Accounts and worlds are separate from the live server's: everyone signs up
again here.

## 4. Check it

From outside this machine:

```sh
H=sosh-test.makeavoy.com
curl -s https://$H/api/client                                                  # {"ok":true,...}
curl -s https://$H/api/auth/options                                            # {"google":...}
curl -s -o /dev/null -w '%{http_code} %{content_type}\n' https://$H/game.game.png   # 200 image/png
curl -s -m 5 -o /dev/null -w '%{http_code}\n' --http1.1 \
  -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
  -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H "Origin: https://$H" \
  "https://$H/socket/websocket?vsn=2.0.0"                                      # 101
curl -s https://sosh.makeavoy.com/api/client                                   # the live one, still fine
```

Then sign up in a browser, enter the world, and walk about. In an app:
**Switch** in the drawer, or the server button under the sign-in card, then
"sosh test". When it all passes, `sudo nixos-rebuild switch`.

## From then on

`sudo sosh-deploy build <branch>` puts any branch here. The world and the
game come from the server, so the apps show the new build the next time they
load it. Only changes to the apps' own screens, or (on the desktop) to the
Petrichor64 engine, need a new app.

Report back: the commit running, the results of step 4, the site-delta
branch, and what the owner still has to do.
