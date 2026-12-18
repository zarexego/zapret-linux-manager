# Third-party components

This project orchestrates existing DPI-bypass tooling. Our own code is
distributed under the MIT `LICENSE`. The vendored third-party components under
`engine/` retain their own MIT license.

## Our code (MIT)

- `zapretctl`, `tune.sh`, `install.sh`, `uninstall.sh`
- `engine/service.sh` — self-contained nfqws/nftables launcher written for this
  project (no code from other Linux wrappers is vendored)
- `engine/ggc.sh` — GGC-ipset generator/synchronizer
- `engine/watchdog.sh` — service/watchdog health checks and recovery
- `engine/user-lists/` — user-maintained domain and ipset lists
  (`ipset-ggc-user.txt`, `ggc-hosts.txt`, etc.)

Generated runtime files are not part of the source distribution and are
ignored by git: `engine/user-lists/ipset-ggc-auto.txt`,
`engine/zapret-latest/lists/ipset-ggc.txt`, `engine/zapret-latest/conf.env`,
`engine/state/`, and runtime-synchronized list copies.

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

## Custom strategies

`engine/custom-strategies/` is not shipped in this repository. Users may add
their own `.bat` strategies there; those files are not covered by this
project's MIT license and remain the responsibility of their authors.

## Cloudflare WARP (optional)

- `warp-cli` / `warp-svc` from Cloudflare (`cloudflare-warp-bin`) are external
  dependencies and are not bundled. Use is subject to Cloudflare's terms.
