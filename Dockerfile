# Steam Headless 2 + BC-250 (AMD Cyan Skillfish / RADV GFX1013) tuning.
#
# The upstream image is used unmodified; every change is copied over it from
# rootfs/ so the deltas stay reviewable:
#   * gamescope launcher wrapper without --force-grab-cursor
#   * systemd drop-in that points the gaming-mode unit at that wrapper
#   * first-boot seeding of ~/.config/sunshine/{sunshine.conf,apps.json}
#   * "long press Select -> Quick Access Menu" added to Steam's default
#     controller layouts (re-applied on every boot, Steam updates overwrite them)
#   * GPU utilisation exporter, because the BC-250 driver does not support
#     gpu_busy_percent and Steam's performance overlay reads exactly that file
#   * CPU clock publisher, because the BC-250 kernel has no cpufreq driver and
#     the overlay reads cpu*/cpufreq/scaling_cur_freq
#   * Moonlight-driven display modes: Sunshine's global prep command applies the
#     client's resolution/refresh to KWin and relaunches gamescope so the game
#     renders at that mode instead of being scaled
#   * Decky Loader v3.3.1, pinned by checksum and seeded into the Steam home on
#     every boot (Steam's CEF debug port and the plugin loader service)
#   * Fantastic BC250 Decky plugin, seeded on first boot; it talks to the host
#     bc250fc fan arbiter through /run/bc250-fan instead of writing sysfs
# Pinned by digest: the tag is mutable, and the deltas below assume this exact
# filesystem layout (systemd units in /usr/lib/systemd/system, Steam under
# /home/steamheadless). Bump both tag and digest together.
ARG BASE_IMAGE=josh5/steam-headless:2@sha256:c60f4d7243a4d94515f722441fff90b752413bf6a45bb221c9a4ed55bc4d9108
ARG FEDORA_BUILDER_IMAGE=fedora:44@sha256:43b29f65a41eb9c35e1cd5323e3bdf3b655c2357a9f4f1ff2f9c2798e5045d80

# gamescope 3.16.29 with the nested-pointer backport (gamescope PR #2583).
# Steam Big Picture sets STEAM_TOUCH_CLICK_MODE=4 after controller input; the
# stock nested backend routes absolute pointer motion through the touch path,
# which drops it and leaves the cursor frozen and hidden. Build the patched
# package in a throwaway stage; the final image only gets the RPM. Build
# against a clean Fedora 44 so the -devel packages are not blocked by the base
# image's dnf versionlock (which pins Mesa/pipewire for the runtime).
FROM ${FEDORA_BUILDER_IMAGE} AS gamescope-builder
COPY gamescope/ /tmp/gamescope/
RUN set -eux; \
    dnf -y install dnf-plugins-core rpm-build rpmdevtools; \
    dnf -y builddep /tmp/gamescope/fedora/gamescope.spec; \
    OUTDIR=/tmp/gamescope-out bash /tmp/gamescope/build.sh

# Mesa 26.2.0-rc3 with the BC-250 GFX1013 identity/compute-queue patch. The
# Fedora 44 base's Mesa 26.2.3 still hides the ACE queue and misclassifies the
# chip; the r2 kernel already carries the matching V33 lifecycle patches.
# Build only RADV and select it for gamescope/Steam via VK_DRIVER_FILES.
FROM ${FEDORA_BUILDER_IMAGE} AS mesa-builder
ARG MESA_VERSION=26.2.0-rc3
ARG MESA_SHA256=f733c005660d342a51c6727d1ad481f43d05b4c601ac72247fa641e1d73a8ad1
COPY mesa/ /tmp/mesa/
RUN set -eux; \
    dnf -y install --setopt=install_weak_deps=False \
        curl xz tar patch gcc gcc-c++ make pkgconf-pkg-config \
        meson ninja-build bison flex python3-mako python3-pyyaml python3-packaging glslang \
        libdrm-devel libxcb-devel libX11-devel libxshmfence-devel \
        libXrandr-devel wayland-devel wayland-protocols-devel \
        expat-devel zlib-devel libzstd-devel elfutils-libelf-devel openssl \
        spirv-tools-devel; \
    dnf clean all
RUN set -eux; \
    curl -fL --retry 3 --connect-timeout 20 \
        -o /tmp/mesa.tar.xz "https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz"; \
    echo "${MESA_SHA256}  /tmp/mesa.tar.xz" | sha256sum -c -; \
    mkdir -p /tmp/mesa-src; \
    tar -C /tmp/mesa-src -xf /tmp/mesa.tar.xz; \
    cd "/tmp/mesa-src/mesa-${MESA_VERSION}"; \
    while IFS= read -r patch_name; do \
        case "${patch_name}" in ''|'#'*) continue ;; esac; \
        patch -p1 -s < "/tmp/mesa/${patch_name}"; \
    done < /tmp/mesa/series; \
    meson setup /tmp/mesa-build "/tmp/mesa-src/mesa-${MESA_VERSION}" \
        -Dvulkan-drivers=amd -Dgallium-drivers= -Dplatforms=x11,wayland \
        -Dglx=disabled -Dllvm=disabled -Dvideo-codecs= \
        -Dprefix=/opt/bc250-gfx1013 -Dlibdir=lib64 -Dbuildtype=release; \
    ninja -C /tmp/mesa-build; \
    DESTDIR=/tmp/mesa-root ninja -C /tmp/mesa-build install; \
    test -f /tmp/mesa-root/opt/bc250-gfx1013/lib64/libvulkan_radeon.so; \
    test -f /tmp/mesa-root/opt/bc250-gfx1013/share/vulkan/icd.d/radeon_icd.x86_64.json

# Fedora 44 ships GLFW built Wayland-only. MangoHud's mangoapp (the Steam
# performance overlay used by gamescope --mangoapp) forces X11 and dies with
# "Glfw Error 65550: X11: Platform not initialized"; its gamescopereaper then
# restarts it forever and no overlay is drawn. Build GLFW 3.4 with the X11
# backend and replace the Fedora package's shared library in the final image.
FROM ${FEDORA_BUILDER_IMAGE} AS glfw-builder
ARG GLFW_VERSION=3.4
ARG GLFW_SHA256=c038d34200234d071fae9345bc455e4a8f2f544ab60150765d7704e08f3dac01
RUN set -eux; \
    dnf -y install --setopt=install_weak_deps=False \
        curl tar xz gcc gcc-c++ make cmake pkgconf-pkg-config \
        libX11-devel libXrandr-devel libXinerama-devel libXcursor-devel \
        libXi-devel libXext-devel; \
    dnf clean all
RUN set -eux; \
    curl -fL --retry 3 --connect-timeout 20 \
        -o /tmp/glfw.tar.gz "https://github.com/glfw/glfw/archive/refs/tags/${GLFW_VERSION}.tar.gz"; \
    echo "${GLFW_SHA256}  /tmp/glfw.tar.gz" | sha256sum -c -; \
    mkdir -p /tmp/glfw-src; \
    tar -C /tmp/glfw-src -xf /tmp/glfw.tar.gz; \
    cmake -S "/tmp/glfw-src/glfw-${GLFW_VERSION}" -B /tmp/glfw-build \
        -DBUILD_SHARED_LIBS=ON -DGLFW_BUILD_X11=ON -DGLFW_BUILD_WAYLAND=OFF \
        -DGLFW_BUILD_DOCS=OFF -DGLFW_BUILD_TESTS=OFF -DGLFW_BUILD_EXAMPLES=OFF \
        -DCMAKE_INSTALL_PREFIX=/opt/glfw-x11 -DCMAKE_INSTALL_LIBDIR=lib; \
    cmake --build /tmp/glfw-build -j"$(nproc)"; \
    cmake --install /tmp/glfw-build; \
    test -f /opt/glfw-x11/lib/libglfw.so.3.4

FROM ${BASE_IMAGE}

USER root

# Replace the stock gamescope-3.16.29-1.sh3.fc44 with the patched rebuild.
COPY --from=gamescope-builder /tmp/gamescope-out/ /tmp/gamescope-out/
RUN set -eux; \
    rpm -Uvh --replacepkgs --force /tmp/gamescope-out/gamescope-3.16.29-2.sh3.fc44.x86_64.rpm; \
    rm -rf /tmp/gamescope-out; \
    rpm -q gamescope | grep -qx 'gamescope-3.16.29-2.sh3.fc44.x86_64'

# Pinned Decky Loader release. Bump the version and checksum together.
ARG DECKY_LOADER_VERSION=v3.3.1
ARG DECKY_LOADER_SHA256=7bb73b0502c49e7194f34f9ce4ddb6777764e9277d7a5e54665f66460d50c315
# Override to a local mirror when GitHub is slow; the checksum still applies.
ARG DECKY_LOADER_URL=

# Ship Decky's PluginLoader in the image instead of downloading it at first
# boot. The release asset is architecture-specific; this deployment is x86_64.
RUN set -eux; \
    install -d -m 0755 /opt/decky-loader; \
    url="${DECKY_LOADER_URL:-https://github.com/SteamDeckHomebrew/decky-loader/releases/download/${DECKY_LOADER_VERSION}/PluginLoader}"; \
    curl --fail --location --ipv4 --retry 3 --retry-delay 2 \
        --connect-timeout 20 --max-time 1800 \
        "${url}" --output /opt/decky-loader/PluginLoader; \
    echo "${DECKY_LOADER_SHA256}  /opt/decky-loader/PluginLoader" | sha256sum -c -; \
    chmod 0755 /opt/decky-loader/PluginLoader; \
    printf '%s\n' "${DECKY_LOADER_VERSION}" >/opt/decky-loader/VERSION; \
    chmod 0644 /opt/decky-loader/VERSION

# Keep the curated rootfs and plugin copy after the pinned Decky download so
# content-only changes do not invalidate the 33 MB PluginLoader layer.
COPY rootfs/ /
COPY plugins/ /opt/decky-loader/plugins/
COPY --from=mesa-builder /tmp/mesa-root/opt/bc250-gfx1013 /opt/bc250-gfx1013
COPY --from=glfw-builder /opt/glfw-x11/lib/libglfw.so.3* /usr/lib64/

# The base image's GLFW is Wayland-only; replace it with the X11-aware build
# and verify that mangoapp resolves the new library.
RUN set -eux; \
    ln -sf libglfw.so.3.4 /usr/lib64/libglfw.so.3; \
    ldconfig; \
    ldd /usr/sbin/mangoapp | grep -Eq 'libglfw.so.3 => /(usr/)?lib64/libglfw.so.3'; \
    ! ldd /usr/sbin/mangoapp | grep 'not found'

# Fail the image build if the patched RADV is missing or has an unresolved
# dependency in the Fedora 44 runtime.
RUN set -eux; \
    test -r /opt/bc250-gfx1013/lib64/libvulkan_radeon.so; \
    test -r /opt/bc250-gfx1013/share/vulkan/icd.d/radeon_icd.x86_64.json; \
    ! ldd /opt/bc250-gfx1013/lib64/libvulkan_radeon.so | grep 'not found'

ARG IMAGE_VERSION=1.7.5
ARG GIT_REVISION=unknown

LABEL org.opencontainers.image.title="Steam Headless BC-250" \
      org.opencontainers.image.description="Thin Steam Headless 2 layer for the AMD BC-250 (Cyan Skillfish / RADV GFX1013)" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.revision="${GIT_REVISION}" \
      org.opencontainers.image.source="https://github.com/Naster17/bc250-sh2" \
      org.opencontainers.image.licenses="MIT" \
      decky-loader.version="${DECKY_LOADER_VERSION}"

RUN set -eux; \
    chmod 0755 /usr/local/bin/gamescope-no-force-grab \
               /usr/local/bin/steam-controller-patch \
               /usr/local/bin/steam-gpu-load \
               /usr/local/bin/steam-cpu-freq \
               /usr/local/bin/steam-display-request \
               /usr/local/bin/steam-display-syncd \
               /usr/local/bin/decky-loader-seed \
               /usr/local/sh-init.d/10-seed-sunshine-config.sh \
               /usr/local/sh-init.d/20-patch-steam-controller-base.sh \
               /usr/local/sh-init.d/30-manage-sunshine-display-prep.sh \
               /opt/decky-loader/plugins/fantastic-bc250/bin/backend; \
    chmod 0644 /opt/decky-loader/plugins/fantastic-bc250/plugin.json \
               /opt/decky-loader/plugins/fantastic-bc250/main.py \
               /opt/decky-loader/plugins/fantastic-bc250/dist/index.js \
               /opt/decky-loader/plugins/fantastic-bc250/LICENSE; \
    python3 -m json.tool /opt/decky-loader/plugins/fantastic-bc250/plugin.json >/dev/null; \
    chmod 0644 /etc/systemd/system/steam-headless-gamescope.service.d/50-no-force-grab-cursor.conf \
               /etc/systemd/system/steam-headless-gamescope.service.d/60-bc250-gfx1013-mesa.conf \
               /etc/systemd/system/steam-headless-steam.service.d/60-bc250-gfx1013-mesa.conf \
               /etc/systemd/system/steam-display-syncd.service \
               /etc/systemd/system/decky-loader-seed.service \
               /etc/systemd/system/plugin_loader.service \
               /etc/systemd/system/plugin_loader.service.d/10-tmpdir.conf \
               /opt/decky-loader/LICENSE \
               /usr/share/steam-headless-custom/sunshine.conf \
               /usr/share/steam-headless-custom/apps.json; \
    bash -n /usr/local/bin/gamescope-no-force-grab; \
    bash -n /usr/local/bin/steam-cpu-freq; \
    bash -n /usr/local/bin/steam-display-request; \
    bash -n /usr/local/bin/steam-display-syncd; \
    bash -n /usr/local/bin/decky-loader-seed; \
    bash -n /usr/local/sh-init.d/10-seed-sunshine-config.sh; \
    bash -n /usr/local/sh-init.d/20-patch-steam-controller-base.sh; \
    bash -n /usr/local/sh-init.d/30-manage-sunshine-display-prep.sh; \
    PYTHONPYCACHEPREFIX=/tmp/pycache python3 -m py_compile \
                          /usr/local/bin/steam-controller-patch \
                          /usr/local/bin/steam-gpu-load; \
    rm -rf /tmp/pycache /usr/local/bin/__pycache__; \
    mkdir -p /etc/systemd/system/multi-user.target.wants; \
    ln -sf /etc/systemd/system/steam-gpu-load.service \
           /etc/systemd/system/multi-user.target.wants/steam-gpu-load.service; \
    ln -sf /etc/systemd/system/steam-cpu-freq.service \
           /etc/systemd/system/multi-user.target.wants/steam-cpu-freq.service; \
    ln -sf /etc/systemd/system/steam-display-syncd.service \
           /etc/systemd/system/multi-user.target.wants/steam-display-syncd.service; \
    ln -sf /etc/systemd/system/decky-loader-seed.service \
           /etc/systemd/system/multi-user.target.wants/decky-loader-seed.service; \
    ln -sf /etc/systemd/system/plugin_loader.service \
           /etc/systemd/system/multi-user.target.wants/plugin_loader.service

# The image runs systemd as PID 1 with the stock entrypoint; keep it.
