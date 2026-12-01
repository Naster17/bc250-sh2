# bc250-sh2 — Steam Headless 2 for BC-250

Thin, reproducible layer on top of `josh5/steam-headless:2` that turns the
container into a SteamOS-like game console for an **AMD BC-250 (Cyan Skillfish,
RADV GFX1013)** host: gamescope + Steam gamepad UI, software encoding, no VAAPI.

Upstream image is **not** patched in place — everything we change lives under
`rootfs/` (files copied over the stock filesystem) and `plugins/` (the default
Decky plugin).

```mermaid
flowchart LR
    C[Moonlight / SHUI client] -->|TCP 47984-47990, UDP 47998-48010| S[Sunshine + SHUI :8483]
    S -->|capture=kwin, software x264| K
    subgraph K[KWin virtual output — client mode]
        G[gamescope] -->|gamepad UI| ST[Steam -gamepadui]
    end
```

## Contents

- [What this image adds](#what-this-image-adds)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Verify](#verify)
- [Session modes](#session-modes)
- [Operating notes](#operating-notes)
- [Dynamic per-client display mode](#dynamic-per-client-display-mode)
- [Decky Loader](#decky-loader)
- [Fan control](#fan-control)
- [Custom boot / suspend animations](#custom-boot--suspend-animations)
- [Repository layout](#repository-layout)
- [Documentation](#documentation)
- [License / credits](#license--credits)

## What this image adds

| Path | Purpose |
|---|---|
| `rootfs/usr/local/bin/gamescope-no-force-grab` | Runs the stock gamescope launcher with `--force-grab-cursor` removed. That flag means *"always use relative mouse mode"*, which puts a second blinking cursor in the screen centre and makes every click land there instead of on the visible cursor. |
| `rootfs/etc/systemd/system/steam-headless-gamescope.service.d/50-no-force-grab-cursor.conf` | Drop-in that only overrides `ExecStart`; all other directives still come from the upstream unit. |
| `gamescope/` + `Dockerfile` builder stage | **Patched gamescope `3.16.29-2.sh3.fc44`.** Backports upstream [PR #2583](https://github.com/ValveSoftware/gamescope/pull/2583): absolute pointer motion from the nested backend no longer goes through `wlserver_touchmotion()`. Steam Big Picture sets `STEAM_TOUCH_CLICK_MODE=4` (passthrough) after controller input, and the stock code then dropped the motion, freezing and hiding the cursor while buttons still worked. Also restores `--wayland-display`, which the Steam Headless launcher passes but the Fedora package lacks, and limits the DRM primary-node check to session backends so the BC-250's render-only device works in nested Wayland. Built from the Fedora 44 spec in a throwaway stage; see [gamescope/README.md](gamescope/README.md). |
| `mesa/` + `Dockerfile` builder stage | **Patched RADV for the BC-250.** Builds Mesa 26.2.0-rc3 with the GFX1013 identity/compute-queue patch; the gamescope and Steam units select it with `VK_DRIVER_FILES`. Fedora's Mesa 26.2.3 remains installed for everything else. See [mesa/README.md](mesa/README.md). |
| `glfw/` + `Dockerfile` builder stage | **GLFW 3.4 with the X11 backend.** Fedora 44's GLFW is Wayland-only; MangoHud's `mangoapp` forces X11 and crash-loops, so the Steam performance overlay never appears. The builder replaces `/usr/lib64/libglfw.so.3.4`; see [glfw/README.md](glfw/README.md). |
| `rootfs/usr/local/sh-init.d/10-seed-sunshine-config.sh` | On boot, seeds `~/.config/sunshine/{sunshine.conf,apps.json}` from the defaults below, only if absent. |
| `rootfs/usr/share/steam-headless-custom/sunshine.conf` | `encoder = software`, `capture = kwin`, `upnp = disabled`, plus the managed `global_prep_cmd` that applies each Moonlight client's requested display mode. |
| `rootfs/usr/share/steam-headless-custom/apps.json` | Two stream-only tiles: `Desktop` and `Steam \| Game Mode` (no `cmd`, so nothing spawns a second Steam). |
| `rootfs/usr/local/bin/steam-display-request` + `rootfs/usr/local/bin/steam-display-syncd` + `rootfs/etc/systemd/system/steam-display-syncd.service` | **Dynamic per-client display mode.** Sunshine runs the unprivileged request helper at stream start; the root daemon applies `SUNSHINE_CLIENT_WIDTH/HEIGHT/FPS` to the KWin virtual output and, in gaming mode, relaunches gamescope and Steam with the same output size and refresh. Moonlight's 720p60, 1080p90 or 1280x800 request therefore changes what the game actually renders, not just what Sunshine scales. |
| `rootfs/usr/local/bin/steam-controller-patch` + `rootfs/usr/local/sh-init.d/20-patch-steam-controller-base.sh` | Adds a **500 ms long-press on Select → Quick Access Menu** (`controller_action system_key_1`, the right-hand panel with Performance/Friends) to the default Big Picture, Desktop and per-game Xbox layouts. Useful when the controller's Guide button is unreliable, since Steam's own chords all require Guide. Every patched file keeps its exact original byte size — Steam verifies `controller_base` against its depot manifest and re-extracts mismatching files. Re-applied on every boot, because a Steam client update restores the stock files. |
| `rootfs/opt/decky-loader/LICENSE` + `rootfs/usr/local/bin/decky-loader-seed` + `rootfs/etc/systemd/system/{decky-loader-seed,plugin_loader}.service` | **Decky Loader `v3.3.1`.** The pinned release is baked into `/opt/decky-loader`, seeded into `~/homebrew` on first boot, and started by `plugin_loader.service` as root. The seed also writes Steam's `.cef-enable-remote-debugging` marker before the session starts, so Decky can inject its QAM menu. See [docs/decky-loader.md](docs/decky-loader.md). |
| `plugins/fantastic-bc250` | **Fantastic BC250**, our default Decky fan plugin. A GPL-3.0 fork of NGnius/Fantastic with the Steam Deck `jupiter` backend replaced by a BC-250 bridge. Baked into `/opt/decky-loader/plugins`, seeded into `~/homebrew/plugins` on first boot, and disabled by default so the host curve remains authoritative. See [docs/fan-control.md](docs/fan-control.md). |
| `rootfs/usr/local/bin/steam-gpu-load` + `rootfs/etc/systemd/system/steam-gpu-load.service` | Publishes GPU utilisation. The BC-250 driver answers `gpu_busy_percent` with `EOPNOTSUPP`, and the `gpu_metrics` table reports `0xFFFF` for `average_gfx_activity`, which MangoHud divides by 100 and renders as `655%`. The daemon rewrites both nodes inside the container from the driver's own centipercent value, falling back to per-`drm-client-id` `drm-engine-gfx` deltas. |
| `rootfs/usr/local/bin/steam-cpu-freq` + `rootfs/etc/systemd/system/steam-cpu-freq.service` | Publishes the CPU clock. The BC-250 kernel registers no cpufreq driver, so `cpu*/cpufreq/scaling_cur_freq` does not exist and the overlay shows a constant. The service shadows each `cpuN` directory with a view that adds those files, fed from `/proc/cpuinfo`. |

Runtime knobs live in `docker-compose.yml`:

| Env | Value | Why |
|---|---|---|
| `STEAM_HEADLESS_SESSION_MODE` | `gaming` | boot straight into gamescope + gamepad UI |
| `STEAM_HEADLESS_DYNAMIC_DISPLAY` | `true` | apply each Moonlight client's resolution/refresh to KWin and gamescope; `false` keeps one fixed mode |
| `SHUI_ENCODER` | `software` | GFX1013 has no working VAAPI; SHUI otherwise crash-loops on `vah264enc` |
| `SUNSHINE_ENABLE_AUTO_CONFIG` | `false` | auto-config rewrites `encoder = vaapi` and re-adds the display-mode prep on every boot |
| `SUNSHINE_ENABLE_AUTO_DISPLAY_MODE` | `false` | keeps upstream's prep/undo out of the config; dynamic display is driven by our own managed prep command |

## Requirements

- Linux host, cgroup v2, Docker ≥ 24 with compose v2
- `/dev/dri/renderD128`, `/dev/uinput`, `/dev/uhid`, `/dev/fuse`
- host networking (Moonlight discovery + WebRTC need it)
- the BC-250 `nct6687` fan driver and a host fan daemon; `make bootstrap`
  installs the pinned [`bc250fc`](https://github.com/Naster17/bc250fc) stack
  with `doas`/`sudo` when it is missing

## Quick start

```bash
git clone https://github.com/Naster17/bc250-sh2.git
cd bc250-sh2
make bootstrap
```

`make bootstrap` is the supported fresh-host path. It creates a user-writable
`.env` (`$HOME/steam-headless`, current UID/GID and timezone), loads the input
modules, installs the pinned host fan daemon if needed, builds the image,
starts the container and waits for the healthcheck. It asks for `doas`/`sudo`
only for host modules and the fan service. If Docker itself is not installed,
install Docker ≥ 24 and the compose v2 plugin first.

Open `https://<host>:8483`, sign in as `steamheadless` with the temporary
password from `docker compose logs` (first boot), set the permanent one, then
connect a Moonlight client and pick a tile.

For an existing checkout, `make up` creates the `.env` and host directories if
they are missing; `make host-fan` installs only the host fan arbiter.

### Deploy from a workstation

`make deploy` pushes the current HEAD and runs `git pull --ff-only && make bootstrap` on the host. Set `DEPLOY_HOST` and `DEPLOY_DIR` in `.env`, or pass
them on the command line:

```bash
make deploy DEPLOY_HOST=user@host DEPLOY_DIR=~/bc250-sh2
```

The working tree must be clean, and the host checkout must be on the same branch
and have push access.

## Verify

```bash
make verify     # container, units, session mode, cursor flag, overlay, patched RADV, display daemon, portal, GameStream
make health     # raw steam-headless-healthcheck output
```

Raw checks, if you prefer:

```bash
docker exec steam-headless /usr/local/bin/steam-headless-healthcheck   # health=healthy checks=33
docker exec steam-headless cat /run/steam-headless/session/state.json  # currentMode: gaming
docker exec steam-headless ss -lnt | grep -E '47984|47989|47990|48010'
docker exec steam-headless pgrep -a mangoapp                  # one process; no restart loop
docker exec steam-headless ldd /usr/sbin/mangoapp | grep glfw # libglfw.so.3 => /usr/lib64/...
docker exec steam-headless env \
  VK_DRIVER_FILES=/opt/bc250-gfx1013/share/vulkan/icd.d/radeon_icd.x86_64.json \
  vulkaninfo --summary 2>/dev/null | grep -E 'deviceName|driverInfo'
# deviceName = AMD BC-250 (RADV GFX1013)
# driverInfo = Mesa 26.2.0-rc3
```

## Session modes

The container boots into the mode selected by `STEAM_HEADLESS_SESSION_MODE`
(this deployment: `gaming`). The two targets are mutually exclusive:

| Mode | What runs on the virtual display | Use it for |
|---|---|---|
| `gaming` | KWin → gamescope → Steam Gamepad UI | playing, Moonlight streaming, couch/console use |
| `desktop` | KWin → KDE Plasma | installing apps and launchers, adding non-Steam shortcuts, browser/maintenance |

Switch the live session — CLI only, there is no SHUI toggle:

```bash
# Gamescope + Steam Gamepad UI
docker exec steam-headless steam-headless-session-mode gaming

# KDE Plasma desktop
docker exec steam-headless steam-headless-session-mode desktop
```

The repo wrappers switch and then print the resulting state:

```bash
make mode-gaming     # -> {"currentMode":"gaming","state":"ready",...}
make mode-desktop    # -> {"currentMode":"desktop","state":"ready",...}
```

Check the current mode at any time:

```bash
docker exec steam-headless cat /run/steam-headless/session/state.json
```

Notes:

- Switching restarts Steam, so an active Moonlight stream drops. Reconnect once
  `state` is `ready`.
- Use `desktop` to install launchers and add non-Steam shortcuts through the
  Steam UI; the Gamepad UI has no shortcut editor. Launch games from the
  Gamepad UI in `gaming`.
- The [per-client display mode](#dynamic-per-client-display-mode) works in both:
  in `gaming` it also relaunches gamescope at the client's resolution/refresh;
  in `desktop` only the KWin output changes.
- To change the boot mode, edit `STEAM_HEADLESS_SESSION_MODE` in
  `docker-compose.yml` and recreate the container.

## Operating notes

- **Software encoding only.** One stream ≈ one CPU core. Lower the client
  resolution/FPS before blaming the network.
- **Sunshine is single-session.** A client that aborts mid-handshake leaves the
  "app running" flag set: later attempts fail with `Error 400` or
  `RTSP error 111`. Reset with
  `docker exec steam-headless systemctl restart steam-headless-sunshine`.
- **Session switching** is CLI-only (no SHUI toggle, and a Sunshine app cannot do
  it — it runs unprivileged). Commands, mode differences and the state check:
  [Session modes](#session-modes). It restarts Steam, so an active stream drops.
- **Only Steam and its children** inherit the gamescope environment. Apps started
  by Sunshine or by SHUI land on KWin and are invisible in gaming mode — install
  them as non-Steam shortcuts inside Steam instead. See
  [docs/steam-shortcuts.md](docs/steam-shortcuts.md) for the binary
  `shortcuts.vdf` rules, or
  [docs/prism-launcher.md](docs/prism-launcher.md) for the Prism 9.x example.
- **Image tags:** `make build` keeps `steam-headless-bc250:2` for compose and
  adds `steam-headless-bc250:1.7.4` for rollback. The image carries OCI
  `version` and `revision` labels.
- Boot-time config seeding never overwrites an existing
  `~/.config/sunshine/sunshine.conf` or `apps.json`.
- **Controller:** holding `Select` for 500 ms opens Steam's Quick Access Menu
  on any controller whose Guide button is flaky; a short `Select` press still goes
  to the game. The binding lives in Steam's default layouts, so it applies to the
  gamepad UI, the desktop and games alike — see
  [docs/controller.md](docs/controller.md).
  For Minecraft controller support in the NeoForge instance, see
  [docs/minecraft-controller.md](docs/minecraft-controller.md).

## Dynamic per-client display mode

The virtual display is no longer fixed. When a Moonlight client starts a
stream, Sunshine runs a global prep command carrying that client's requested
resolution and FPS. A small root daemon applies the mode to KWin and, in gaming
mode, relaunches gamescope and Steam with the same output size and refresh. The
game renders at the client's mode; Sunshine is no longer upscaling a fixed
1080p desktop.

```mermaid
sequenceDiagram
    participant M as Moonlight
    participant S as Sunshine
    participant R as steam-display-request
    participant D as steam-display-syncd (root)
    participant K as KWin + gamescope
    M->>S: connect, request 1280x720 @ 60
    S->>R: global_prep_cmd with SUNSHINE_CLIENT_*
    R->>D: request file (nonce, width, height, refresh)
    D->>K: kscreen-doctor 1280x720@60
    D->>K: restart gamescope + Steam at 1280x720@60
    D-->>R: ok
    R-->>S: prep complete
    S->>M: stream 1280x720 @ 60, native render
```

What happens on a connection:

| Situation | Behaviour |
|---|---|
| Mode differs from the current desktop/gamescope mode | KWin switches, Steam stops, gamescope relaunches at the new size/refresh, Steam starts again |
| Same mode as the running session | Nothing restarts — reconnecting does not close a running game |
| Desktop mode (`steam-headless-session-mode desktop`) | Only the KWin output changes; Plasma apps resize immediately |
| Daemon or mode helper fails | Stream still starts (the prep command is fail-soft); Sunshine scales the previous mode. Check the daemon journal |

Practical notes:

- The first frame after a mode change arrives a few seconds later (typically
  5–20 s: Steam is stopped gracefully, gamescope is relaunched and Steam starts
  again). Moonlight shows its normal "Starting…" state during this.
- Changing the mode closes a game that is already running. That is inherent:
  gamescope's output size and refresh are fixed when it starts, so a native
  render at a different mode requires a new gamescope.
- KDE persists the selected mode, so the last mode is also what the next
  container boot restores. The next client request replaces it.
- The helper seeds common 16:9, 16:10, ultrawide and MacBook modes and adds a
  custom KWin mode for anything else within 320–7680 × 200–4320 and 24–240 Hz.
  A Steam Deck `1280x800@60` request therefore renders in 16:10, without
  letterboxing.
- Software encoding still sets the ceiling: 1080p90 is roughly one CPU core on
  this APU, and 1080p120 or 4K is a CPU problem rather than a display-mode
  problem. 720p60 and 1080p60/90 are the useful range on the BC-250.

Disable it without removing the image features by setting
`STEAM_HEADLESS_DYNAMIC_DISPLAY=false` in `.env` and recreating the container;
the boot hook then removes the managed prep command.

Inspect or debug:

```bash
docker exec steam-headless cat /run/steam-headless/dynamic-display   # enabled|disabled
docker exec steam-headless grep global_prep_cmd \
  /home/steamheadless/.config/sunshine/sunshine.conf
docker exec steam-headless journalctl -u steam-display-syncd -f
docker exec steam-headless journalctl -u steam-headless-sunshine -f  # "Executing Do Cmd"
```

## Decky Loader

Decky Loader `v3.3.1` is pinned into the image under `/opt/decky-loader`. On
every boot, `decky-loader-seed.service` runs before the session and copies the
loader into `~/homebrew` only when no install exists; it also writes Steam's
`.cef-enable-remote-debugging` marker. `plugin_loader.service` then runs as
root on `127.0.0.1:1337` and injects Decky into the gamepad UI through Steam's
CEF endpoint on `127.0.0.1:8080`.

Open the Quick Access Menu (long-press `Select`, or Steam's Guide chord) and
select the Decky plug icon. The store icon installs plugins; internet access is
required. Existing `~/homebrew` state is never overwritten by a container
recreate, so Decky's own updater stays authoritative once it has run.

Full details: [docs/decky-loader.md](docs/decky-loader.md).

The image also seeds **Fantastic BC250** into `~/homebrew/plugins` on first
boot. It is disabled by default; enable the custom fan curve in the Decky QAM
when you want the plugin to own CPU_FAN1. The host `bc250-fan-curve` daemon
remains the only writer of `pwm2`, and its heartbeat fail-safe returns to the
host curve if the plugin or container stops. See
[docs/fan-control.md](docs/fan-control.md).

## Fan control

The host [`bc250fc`](https://github.com/Naster17/bc250fc) `bc250-fan-curve`
daemon (installed by `make bootstrap`/`make host-fan`) is the only writer of CPU_FAN1 (`nct6686/pwm2`). The container bind
mounts `/run/bc250-fan` read-write and both the `doas fan` CLI and the
**Fantastic BC250** Decky plugin send requests through
`/run/bc250-fan/control`:

- `source=cli` is sticky until `doas fan auto`; the CLI also writes
  `/run/bc250-fan/cli`, which the daemon checks before the Decky heartbeat;
- `source=decky` is a 5-second heartbeat;
- stale/missing/`auto` records return to the host GPU-edge curve;
- `doas fan 100` / `fan auto` outrank the plugin; the plugin backend yields and
  disables itself. Moving the panel slider or changing the curve then claims
  control back, so the last writer wins.

The container never writes sysfs. Full protocol, host install and
troubleshooting: [docs/fan-control.md](docs/fan-control.md).

## Custom boot / suspend animations

Personal media is deliberately **not** in this repository. Steam reads custom
startup movies from a directory inside the home volume, and every `.webm` there
shows up under *Settings → Customization → Startup movie*:

```bash
# host path (SH2_DIR/data/home is mounted at /home/steamheadless)
$SH2_DIR/data/home/.local/share/Steam/config/uioverrides/movies/
```

Drop the files in as the `steamheadless` user (uid 1000) and restart Steam once so
the list and thumbnails refresh. SteamOS names its suspend clips
`deck-suspend-animation.webm` (out of game) and
`deck-suspend-animation-from-throbber.webm` (while a game runs); the boot clip is
whatever file you select in the customization page.

## Repository layout

```
Dockerfile
docker-compose.yml
Makefile                  # up/build/logs/mode-*/reset-sunshine/backup/verify
.env.example              # copy to .env
.dockerignore             # keep VCS, docs and local data out of the build context
LICENSE                   # MIT for this layer; upstream projects keep theirs
mesa/                     # Mesa 26.2.0-rc3 + GFX1013 RADV patch (builder input)
glfw/                     # GLFW 3.4 X11 backend for mangoapp (builder input)
scripts/health.sh         # read-only readiness check (make verify)
scripts/prepare-host.sh   # host directories and metric seeds (make dirs)
docs/README.md            # documentation index
docs/site.md              # this deployment's host, paths, SteamID
docs/operations.md        # deploy, host layout, ports, session modes, daily ops, backup
docs/controller.md        # Select long-press → Quick Access Menu
docs/decky-loader.md      # Decky v3.3.1: boot seed, QAM, updates, troubleshooting
docs/fan-control.md       # host fan arbiter + default Fantastic BC250 plugin
plugins/fantastic-bc250/  # default Decky plugin, source and built backend
docs/metrics.md           # BC-250 GPU/CPU telemetry
docs/troubleshooting.md   # symptom → fix
docs/steam-shortcuts.md   # binary shortcuts.vdf, appid, verification
docs/prism-launcher.md    # Prism 9.x, offline account, Steam shortcut
docs/minecraft-controller.md  # Controlify + YACL, Steam Input layout
CHANGELOG.md
rootfs/
  etc/systemd/system/
    steam-headless-gamescope.service.d/50-no-force-grab-cursor.conf
    steam-headless-gamescope.service.d/60-bc250-gfx1013-mesa.conf
    steam-headless-steam.service.d/60-bc250-gfx1013-mesa.conf
    steam-gpu-load.service
    steam-cpu-freq.service
    steam-display-syncd.service
    decky-loader-seed.service
    plugin_loader.service
    plugin_loader.service.d/10-tmpdir.conf
  opt/decky-loader/LICENSE         # PluginLoader is downloaded at build time
  usr/local/bin/
    decky-loader-seed
    gamescope-no-force-grab
    steam-controller-patch
    steam-cpu-freq
    steam-display-request
    steam-display-syncd
    steam-gpu-load
  usr/local/sh-init.d/{10-seed-sunshine-config.sh,20-patch-steam-controller-base.sh,30-manage-sunshine-display-prep.sh}
  usr/share/steam-headless-custom/{sunshine.conf,apps.json}
```

## Documentation

The [docs index](docs/README.md) lists the topic pages. The
[operations manual](docs/operations.md) covers deploy, host layout, ports,
session modes, daily operations and recovery; controller, Decky Loader, metrics
and troubleshooting have their own pages. This deployment's host, paths and
SteamID are in [docs/site.md](docs/site.md).

## License / credits

Built on [`josh5/steam-headless`](https://github.com/Steam-Headless/docker-steam-headless),
[gamescope](https://github.com/ValveSoftware/gamescope) and Mesa. The GFX1013
RADV patch is from
[`DryhoppedIPA/bc250-gfx1013-fix`](https://github.com/DryhoppedIPA/bc250-gfx1013-fix)
(MIT); Mesa is MIT; GLFW is Zlib. This repository only carries the deltas listed above. Decky Loader is bundled from
[`SteamDeckHomebrew/decky-loader`](https://github.com/SteamDeckHomebrew/decky-loader)
under GPL-2.0; its license is installed at `/opt/decky-loader/LICENSE`. The layer in this repository is MIT-licensed;
see [`LICENSE`](LICENSE). The upstream projects keep their own licenses.
