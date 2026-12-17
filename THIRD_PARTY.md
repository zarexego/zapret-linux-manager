# Third-party components

This project orchestrates existing DPI-bypass tooling. The files under `engine/`
are vendored third-party components; they are not covered by this project's
MIT `LICENSE` unless stated otherwise.

## zapret (`engine/zapret-latest/`, `engine/nfqws`)

- Upstream: https://github.com/bol-van/zapret
- License: MIT (see `engine/zapret-latest/LICENSE.txt`)
- Copyright: bol-van (2016-2026), Flowseal (2024-2026)
- `engine/nfqws` is a prebuilt statically linked **x86-64 Linux** binary.
  No upstream source is included in this repository; rebuild it from upstream
  for other architectures.

## Strategies (`engine/zapret-latest/*.bat`)

- Source: https://github.com/Flowseal/zapret-discord-youtube
- License: MIT (covered by `engine/zapret-latest/LICENSE.txt`)

## Linux wrapper (`engine/service.sh`, `engine/src/`, `engine/user-lists/`)

- Source: https://github.com/Sergeydigl3/zapret-discord-youtube-linux
- Pinned commit: `69db771` (vendored copy under `engine/`)
- License: **not explicitly stated** in the upstream repository at vendoring
  time. Before redistributing publicly, either obtain permission from the
  upstream author, replace this wrapper with our own, or distribute the
  wrapper as a separate download step.

## Cloudflare WARP (optional)

- `warp-cli` / `warp-svc` from Cloudflare (`cloudflare-warp-bin`) are external
  dependencies and are not bundled. Use is subject to Cloudflare's terms.
