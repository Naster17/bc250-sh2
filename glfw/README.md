# GLFW 3.4 with the X11 backend

Fedora 44's `glfw` package is built Wayland-only. MangoHud's `mangoapp`,
which gamescope starts with `--mangoapp`, forces the X11 platform; with the
stock library it exits with:

```
Glfw Error 65550: X11: Platform not initialized
```

`gamescopereaper` then restarts it forever and the Steam performance overlay
never appears. The `glfw-builder` stage builds GLFW 3.4 with the X11 backend
and a shared library, and the final image replaces the Fedora package's
`/usr/lib64/libglfw.so.3.4`.

- Source: https://github.com/glfw/glfw/archive/refs/tags/3.4.tar.gz
- SHA-256: `c038d34200234d071fae9345bc455e4a8f2f544ab60150765d7704e08f3dac01`
- Build prefix: `/opt/glfw-x11`
- CMake: `-DBUILD_SHARED_LIBS=ON -DGLFW_BUILD_X11=ON -DGLFW_BUILD_WAYLAND=OFF`
- Installed: `/usr/lib64/libglfw.so.3.4` (plus the `libglfw.so.3` symlink)
- License: Zlib

The build is pinned by checksum. The final image resolves
`libglfw.so.3` from `/usr/lib64` when loading `/usr/sbin/mangoapp` and fails
the build if the library has unresolved dependencies.

This change is independent of the RADV/Mesa fix; the GPU hang test does not
depend on it.
