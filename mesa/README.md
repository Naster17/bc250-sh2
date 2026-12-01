# BC-250 GFX1013 RADV (Mesa 26.2.0-rc3)

The Fedora 44 base image ships Mesa `26.2.3-1.fc44`. Stock RADV still
misclassifies GFX1013 and hides its ACE compute queue. The BC-250 kernel in
this deployment already carries the V33 compute-queue lifecycle patches
(`bc250_flush_pasid_kiq`, `bc250_flush_by_runlist`), so the image can ship the
matching Mesa half.

## Inputs

| Input | Value |
|---|---|
| Mesa source | `https://archive.mesa3d.org/mesa-26.2.0-rc3.tar.xz` |
| Mesa SHA-256 | `f733c005660d342a51c6727d1ad481f43d05b4c601ac72247fa641e1d73a8ad1` |
| Patch source | [DryhoppedIPA/bc250-gfx1013-fix](https://github.com/DryhoppedIPA/bc250-gfx1013-fix) |
| Tested commit | `5bb0dac39d094fe9cbd10d2b34868837125d9c39` |
| Applied patch | `0001-gfx1013-compute-queue-fix.patch` |
| Prefix | `/opt/bc250-gfx1013` |
| Selected by | `VK_DRIVER_FILES` in the gamescope and Steam systemd drop-ins |

`0002`/`0003` are intentionally not applied. Upstream documents native mesh/task
shaders as capable of hanging the GPU; only the identity/exposure/dispatch patch
is shipped.

## What the patch does

- Reports the correct GFX10.1 IP minor version instead of treating GFX1013 as
  RDNA2.
- Exposes the dedicated ACE compute queue (the kernel half repairs its
  lifecycle).
- Uses the existing Iceland/Tonga thread-dimension dispatch workaround for the
  GFX1013 cold-boot `PARTIAL_TG_EN` mis-execute.

## Build

The `mesa-builder` stage in the Dockerfile builds only RADV:

```sh
meson setup build src \
  -Dvulkan-drivers=amd -Dgallium-drivers= -Dplatforms=x11,wayland \
  -Dglx=disabled -Dllvm=disabled -Dvideo-codecs= \
  -Dprefix=/opt/bc250-gfx1013 -Dlibdir=lib64 -Dbuildtype=release
ninja -C build
DESTDIR=/tmp/mesa-root ninja -C build install
```

The final image keeps Fedora's Mesa 26.2.3 for everything else; only the
gamescope and Steam services are pointed at the patched RADV.

## Safety

Do not use this Mesa half on a stock GFX1013 kernel. The ACE queue lifecycle is
broken there; the V33 kernel patches are required. The `r2` kernel used by this
deployment contains them. If the host is booted into the ROCm `r3` trial
(`modprobe.blacklist=amdgpu`), this driver is irrelevant: the GPU is not bound.

## License

The Mesa patch is MIT; Mesa itself is MIT. The patch is vendored from the
`bc250-gfx1013-fix` repository at the tested commit above.
