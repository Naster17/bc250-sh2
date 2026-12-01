#!/usr/bin/env bash
# Build the Fedora 44 gamescope 3.16.29 RPM with the nested-pointer backport,
# the Steam Headless --wayland-display option, and the nested primary-node fix.
#
# Runs inside the gamescope-builder Docker stage. The base image ships
# gamescope-3.16.29-1.sh3.fc44 from Steam Headless' own package set; this
# rebuild uses the Fedora 44 dist-git spec at the same version, adds PR #2583
# backported to 3.16.29 plus --wayland-display, and bumps the release so the RPM
# replaces the stock package. Only the Wayland and SDL nested pointer paths
# change; real touch input keeps using the touch-click-mode path. The
# primary-node check is limited to session-based DRM backends, matching the
# stock package's nested Wayland behavior.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="${WORKDIR:-/tmp/gamescope-build}"
out="${OUTDIR:-${work}/out}"

rm -rf "${work}"
mkdir -p "${work}/rpmbuild"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS} "${out}"

cp -a "${here}/fedora/." "${work}/"
cp "${here}/0001-wlserver-nested-pointer-motion.patch" "${work}/"
cp "${here}/0002-wayland-display.patch" "${work}/"
cp "${here}/0003-nested-no-primary-node.patch" "${work}/"

cd "${work}"

fetch() {
    curl --fail --location --retry 3 --retry-delay 2 \
        --connect-timeout 20 --max-time 600 "$@"
}

fetch -o gamescope-3.16.29.tar.gz \
    "https://github.com/ValveSoftware/gamescope/archive/3.16.29/gamescope-3.16.29.tar.gz"
fetch -o reshade-696b14c.tar.gz \
    "https://github.com/misyltoad/reshade/archive/696b14cd6006ae9ca174e6164450619ace043283/reshade-696b14c.tar.gz"
fetch -o vkroots-5106d8a.tar.gz \
    "https://github.com/misyltoad/vkroots/archive/5106d8a0df95de66cc58dc1ea37e69c99afc9540/vkroots-5106d8a.tar.gz"

sha512sum -c sources

# Keep 3.16.29 (the base image's version) but make the EVR newer than
# 3.16.29-1.sh3.fc44 so dnf/rpm treats this as an upgrade.
sed -i 's/^Release:.*/Release:        2.sh3.fc44/' gamescope.spec
sed -i '/^Patch:          Use-system-stb-glm.patch$/a Patch:          0001-wlserver-nested-pointer-motion.patch' gamescope.spec
sed -i '/^Patch:          0001-wlserver-nested-pointer-motion.patch$/a Patch:          0002-wayland-display.patch' gamescope.spec
sed -i '/^Patch:          0002-wayland-display.patch$/a Patch:          0003-nested-no-primary-node.patch' gamescope.spec
sed -i '/^%autochangelog$/d' gamescope.spec
cat >> gamescope.spec <<'EOF'

%changelog
* Tue Dec 01 2026 bc250-sh2 <bc250-sh2@localhost> - 3.16.29-2.sh3.fc44
- Backport ValveSoftware/gamescope PR #2583: route absolute nested pointer
  motion through wlserver_mousemotion_absolute() instead of the touch path.
  Steam Big Picture sets STEAM_TOUCH_CLICK_MODE=4 after controller input,
  which previously dropped all pointer motion in nested gamescope.
- Add --wayland-display so the Steam Headless launcher can pin the
  compositor socket name instead of relying on gamescope-N.
- Only require a DRM primary node for session-based backends. The BC-250's
  Vulkan device exposes a render node but no primary node in the container;
  the nested Wayland backend does not scan out and must not reject it.
EOF

rpmbuild -bb \
    --define "_topdir ${work}/rpmbuild" \
    --define "_sourcedir ${work}" \
    gamescope.spec

rpm="$(find "${work}/rpmbuild/RPMS" -name 'gamescope-3.16.29-2.sh3.fc44.*.rpm' -print -quit)"
[[ -n "${rpm}" ]] || {
    echo "error: gamescope RPM was not produced" >&2
    exit 1
}
cp "${rpm}" "${out}/"
echo "built ${out}/$(basename "${rpm}")"
