# The production image: the Phoenix release serving the web game.
#
#   podman build -t sosh .            (from the repo root)
#
# Three stages: the Petrichor64 web engine and the packed game (Rust, wasm),
# the Elixir release (with the Rust NIF), and a slim runtime. The engine is
# fetched from GitHub at P64_REF, the commit the client is known to work with,
# and its Lua, silt-lua, at SILT_REF (the engine asks for silt-lua's main,
# which moves on without it). Keep both in step with
# .github/workflows/release.yml and desktop/Cargo.lock.

ARG P64_REPO=https://github.com/Auxnon/Petrichor64.git
ARG P64_REF=e55d3b7da3492fe6ba48017888575cefa26ed0cf
ARG SILT_REF=20cfec2edbb2b62f0f7801594e964625c7cae207

# --- 1. web engine + game.game.png ------------------------------------------
# trixie: trunk's prebuilt arm64 wasm-bindgen needs glibc 2.38+ (bookworm has 2.36)
FROM docker.io/library/rust:1-trixie AS web
RUN apt-get update && apt-get install -y --no-install-recommends \
      pkg-config libasound2-dev libudev-dev perl \
 && rm -rf /var/lib/apt/lists/*
RUN rustup target add wasm32-unknown-unknown \
 && cargo install --locked wasm-pack trunk
# (declared after the tools, so a new engine commit doesn't rebuild them)
ARG P64_REPO
ARG P64_REF
ARG SILT_REF
WORKDIR /p64
RUN git init -q . && git remote add origin "$P64_REPO" \
 && git fetch -q --depth 1 origin "$P64_REF" && git checkout -q FETCH_HEAD \
 && sed -i "/^silt-lua/s/branch=\"main\"/rev=\"$SILT_REF\"/" Cargo.toml && grep -q "^silt-lua.*$SILT_REF" Cargo.toml
# the browser build: the synth worklet, then the engine
RUN wasm-pack build synth --release --target web --out-dir ../web/synth \
      -- --no-default-features --features worklet \
 && trunk build --release
# a native chor just to pack the game (the web build always has websockets);
# its clipboard links xcb
RUN apt-get update && apt-get install -y --no-install-recommends \
      libxcb1-dev libxcb-render0-dev libxcb-shape0-dev libxcb-xfixes0-dev \
 && rm -rf /var/lib/apt/lists/* \
 && cargo build --release --bin chor
COPY client /client
COPY android/app/src/main/res/font /fonts
RUN mkdir -p /static/fonts && cp web/dist/* /static/ && cp /fonts/*.ttf /static/fonts/ \
 && cp /client/web/index.html /client/web/gamepad.js /client/web/recover.js /client/web/bridge.js /client/web/bridge-worker.js /client/web/play.js /client/web/signin.js /client/web/signin.css /client/web/call.html /client/web/call.js /client/web/call.css /client/web/privacy.html /client/web/download.html /client/web/engine.json /static/ \
 && perl -0pi -e 's#^#import "/bridge-worker.js";\n# unless /bridge-worker/' /static/worker.js \
 && target/release/chor pack /client /static/game.game.png

# --- 2. the release ----------------------------------------------------------
FROM docker.io/library/elixir:1.18 AS build
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal \
 && mix local.hex --force && mix local.rebar --force
ENV PATH=/root/.cargo/bin:$PATH MIX_ENV=prod
WORKDIR /app
COPY server/mix.exs server/mix.lock ./
RUN mix deps.get --only prod && mkdir config
COPY server/config/config.exs server/config/prod.exs config/
RUN mix deps.compile
COPY server/Cargo.toml server/Cargo.lock ./
COPY server/native native
COPY server/lib lib
COPY server/priv priv
COPY server/rel rel
COPY --from=web /static/ priv/static/
COPY server/config/runtime.exs config/
RUN mix compile && mix phx.digest && mix release

# --- 3. runtime --------------------------------------------------------------
# Same Debian as the elixir image above (trixie today), or the release's ERTS
# won't find the libraries it was built against.
FROM docker.io/library/debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
      libstdc++6 openssl libncurses6 locales ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && sed -i '/en_US.UTF-8/s/^# //' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 MIX_ENV=prod PHX_HOST=sosh.makeavoy.com PORT=4000
RUN useradd --system --create-home --home-dir /app sosh
WORKDIR /app
COPY --from=build --chown=sosh:sosh /app/_build/prod/rel/sosh ./
USER sosh
EXPOSE 4000
# DATABASE_URL and SECRET_KEY_BASE are required; see deploy/README.md.
CMD ["/app/bin/server"]
