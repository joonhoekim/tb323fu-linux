# packaging/libcamera: tb323fu-libcamera (experimental)

A Debian/Ubuntu package that puts the patched libcamera of [`userspace/libcamera`](../../userspace/libcamera/README.md)
under PipeWire, beside the distribution's own libcamera. NixOS does not need it (`services.tb323fu.camera.libcamera`).
No other package pulls it in.

The packages for Ubuntu 26.04 and Debian 13 are files of the
[Open Device Helper releases](https://github.com/joonhoekim/tb323fu-linux/releases) from 0.4.12 on. The guided
installer leaves this package out. Follow the [manual installation steps](../../docs/install-manual.md#optional-camera-package)
with just the `ubuntu26.04` file on Ubuntu or the `deb13` file on Debian. Debian 13 needs PipeWire 1.6 from
`trixie-backports`. Both files provide the same package, so give apt the exact filename and log in again afterwards.

To build it, on an arm64 machine or container of the target release, as root, from the repository root:

```sh
TB323FU_VERSION=0.4.12 DEB_SUFFIX=ubuntu26.04 DEB_CODENAME=resolute sh packaging/libcamera/build-deb.sh OUTDIR
```

Debian 13: `DEB_SUFFIX=deb13 DEB_CODENAME=trixie`. The script enables trixie-backports, because the package needs
PipeWire 1.6. `install-test.sh PACKAGE` installs the result, checks it and removes it again.

## What it contains

| Path | What |
|---|---|
| `/usr/lib/tb323fu-libcamera/` | libcamera 0.8.0 with the patches, its `cam`, and the tuning files of `ipa-patched` |
| `/usr/lib/tb323fu-libcamera/spa-0.2/` | PipeWire's libcamera plugin, built against it from the PipeWire source of the distribution |
| `/usr/lib/systemd/user/{pipewire,wireplumber}.service.d/tb323fu-libcamera.conf` | `SPA_PLUGIN_DIR`, with this plugin before the distribution's |

It replaces no file. After installing or removing it, log in again or run
`systemctl --user daemon-reload && systemctl --user restart pipewire wireplumber`.

Programs that use libcamera without PipeWire (the distribution's `cam`, GStreamer's `libcamerasrc`) keep the
distribution's. After an upgrade of PipeWire to another series (1.6 to 1.8) the package has to be built again; its
dependency holds back such an upgrade.

## Status

Ubuntu 26.04, 2026-12-16: checked in a container on the tablet (kernel-t71) with the real cameras. Both deliver
pictures through PipeWire with the brightness and colors of the NixOS build. The noise between two pictures drops from
5.1 to 0.2 (rear) and from 4.5 to 0.3 (front) against the distribution's libcamera 0.7.0.

Debian 13 with PipeWire from trixie-backports, 2026-12-16: checked the same way, with the same brightness and colors.

Ubuntu was also booted with systemd in that container: in the session of a normal user, the user services take the
drop-ins and load the patched libcamera, and both cameras deliver 30 pictures a second with the right colors from the
first one.

Booted Ubuntu 26.04 desktop, 2026-12-16: GNOME Snapshot 50.0 opens both cameras with the right brightness and colors, the
rear camera focuses, and switching cameras and opening the application again work. Photos that Snapshot saves lie on
their side, although its preview is upright: it does not use the rotation of the camera when it saves. A Debian desktop was
not checked.
