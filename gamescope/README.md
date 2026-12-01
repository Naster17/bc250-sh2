# gamescope 3.16.29 with the nested-pointer backport and `--wayland-display`

The base image ships `gamescope-3.16.29-1.sh3.fc44` from Steam Headless'
package set. Nested gamescope (gamescope inside KWin, as in `gaming` mode)
forwards absolute host pointer motion through `wlserver_touchmotion()`, which
applies `STEAM_TOUCH_CLICK_MODE`. Steam Big Picture sets that property to `4`
(Passthrough) after controller input, so pointer motion is silently dropped:
the cursor stops moving and stays hidden while buttons and the wheel keep
working at the stale position. This is upstream
[gamescope#2582](https://github.com/ValveSoftware/gamescope/issues/2582),
fixed by [PR #2583](https://github.com/ValveSoftware/gamescope/pull/2583).

This directory carries a minimal backport of that PR for 3.16.29. The Dockerfile
builds it in a throwaway `fedora:44` stage (pinned by digest) from the Fedora 44
dist-git spec at the same version, so the resulting RPM links against the same
Fedora 44 runtime sonames as the base image. The base image itself is not used
as the builder: its dnf versionlock pins Mesa and pipewire for the runtime and
makes their `-devel` counterparts uninstallable. The final image only receives
the rebuilt RPM; the builder stage is discarded.

Steam Headless' launcher also passes `--wayland-display wayland-gamescope-0`
and waits for that socket before starting Steam. The Fedora package does not
carry that option, so the rebuild restores it in
`0002-wayland-display.patch`. Without it gamescope exits with
`unrecognized option '--wayland-display'` and gaming mode never starts.

The Fedora build also rejects the BC-250's Vulkan device with
`physical device has no primary node`. The nested Wayland backend composites
into KWin and only needs the render node; a primary node is only required for
session-based DRM scanout. `0003-nested-no-primary-node.patch` limits the check
to session-based backends, matching the stock package.

| Path | Purpose |
|---|---|
| `0001-wlserver-nested-pointer-motion.patch` | PR #2583 backported to 3.16.29: add `wlserver_mousemotion_absolute()` and use it in the Wayland and SDL nested backends. |
| `0002-wayland-display.patch` | Add `--wayland-display NAME`: pin the Wayland socket gamescope exposes to clients instead of auto-selecting `gamescope-N`. |
| `0003-nested-no-primary-node.patch` | Require a DRM primary node only for session-based (DRM) backends; nested Wayland/SDL/headless only need the render node. |
| `fedora/gamescope.spec` | Fedora 44 dist-git spec at `gamescope-3.16.29-1.fc44` (commit `a846be4`), unchanged except for the build-time release/changelog edit in `build.sh`. |
| `fedora/*.patch`, `fedora/stb.pc` | The Fedora patches and `stb.pc` source referenced by that spec. |
| `fedora/sources` | SHA-512 checksums for the three upstream tarballs. |
| `build.sh` | Downloads and verifies the tarballs, adds all three patches to the spec, bumps the release to `2.sh3.fc44`, and runs `rpmbuild`. |

Real touch input is unchanged: it still goes through `wlserver_touchmotion()`.
Only absolute pointer motion from a nested backend bypasses the touch click
mode.

## Verification

After `make build && make up`:

```bash
docker exec steam-headless rpm -q gamescope
# gamescope-3.16.29-2.sh3.fc44.x86_64

docker exec steam-headless rpm -q --changelog gamescope | sed -n '1,12p'
# shows the PR #2583 backport and --wayland-display entries

docker exec steam-headless /usr/bin/gamescope --help 2>&1 | grep -- --wayland-display
#   --wayland-display              name of the compositor socket for clients

docker exec steam-headless journalctl -u steam-headless-gamescope -n 30 --no-pager \
  | grep 'Post-Initted Wayland backend'
# proves the nested Wayland backend got past the DRM primary-node check

make verify   # fails if the release is not 2.sh3.fc44
```

The RPM can be rebuilt without touching the final image:

```bash
docker build --target gamescope-builder -t gamescope-builder .
docker run --rm gamescope-builder ls -l /tmp/gamescope-out
```
