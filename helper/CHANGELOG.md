# Open Device Helper changelog

## Unreleased

## 0.4.15 — 2026-12-28

- **Charging.** Setting a charge limit manually overrides the current "full by" window, even after
  switching Bypass on and off. The next scheduled day is unchanged. The helper retries failed attempts
  to restore your limit after scheduled charging or a charger stall.
- **Diagnostics** now include the last wake interrupt and its name when available. Reports redact
  IPv6 addresses and Wi-Fi network names.
- **Graphics driver updates and rollbacks** refresh the login environment so it selects only the Mesa
  drivers included in the active release.
- **Double-tap to wake** now finds the touchscreen even when its SPI bus number changes.
- **System checks** verify that the kernel's module index lists the AW882xx speaker driver and that
  the module file exists.
- **`tb323fu-ctl`** no longer crashes when a command such as `head` stops reading its output early.

Platform files:

- **GNOME automatic rotation** now works when the sensor service starts late or restarts after resume.
- **Speaker protection** now tries to restore attenuation on the second amplifier even if the first
  mixer write fails.
- **`tb323fu-check`** reports haptic inputs and lid switch support. It marks unavailable service and
  disk checks as skipped.
- **Arch Linux ARM** packages now build from the Git tag matching `pkgver`.

## 0.4.14 — 2026-12-22

- **Updates** brings helper, kernel and graphics driver updates together. Check for helper updates and read
  release notes even when NixOS or a package manager handles installation.
- **Android** now includes the emergency volume key shortcut. `--page emergency-key` still works.

## 0.4.13 — 2026-12-22

- **The quick-settings extension now supports GNOME Shell 51.**
- **NixOS runs the new helper after a system switch.** A D-Bus call during the switch could start the old version
  again, which then kept running until the next boot.

Platform files:

- **Automatic rotation after resume.** On NixOS with Subline, the desktop could request the accelerometer
  before the sensor service had its D-Bus name. The platform sleep hook now waits up to three seconds for it.
- **Switching back to Android.** `back-to-android` now stops before rebooting if writing, syncing or
  verifying the Android boot image fails.

## 0.4.12 — 2026-12-16

- **Debian and Ubuntu: a package with the patched libcamera**, `tb323fu-libcamera`
  ([`packaging/libcamera`](../packaging/libcamera/README.md), experimental): the camera improvements that NixOS got in
  0.4.11. It is installed beside the distribution's libcamera and needs PipeWire 1.6 (Debian 13: from backports).
- **About and `tb323fu-ctl camera` show which libcamera the cameras use:** the patched one, the patched one from the
  next login, or the distribution's.

## 0.4.11 — 2026-12-16

- **Double tap to wake:** a switch for waking the tablet with a double tap on the dark screen (Display page,
  `tb323fu-ctl touch tap-to-wake on|off`, `[touch] tap_to_wake`). Off by default; shown on kernels that have the
  gesture (kernel-t71 and later). Enabling applies from the next time the display goes off.

Platform files:

- **Camera tuning for libcamera 0.8:** 0.8 looks for the tuning files in `ipa/softisp` instead of `ipa/simple`, so it
  used neither. Both folders are installed now, and the files for 0.8 have color matrices: colors were pale without.
- **NixOS: a better camera.** The module builds PipeWire and WirePlumber against libcamera 0.8.0 with the patches of
  [`userspace/libcamera`](../userspace/libcamera/README.md) (`services.tb323fu.camera.libcamera`, on by default). The
  exposure settles within half a second instead of four to more than ten, the rear camera focuses by itself in under a
  second, the colors are right from the first picture, and there is noise reduction and lens shading correction. The
  rear lens is powered only while the camera streams. `services.tb323fu.camera.mainsFrequency = 50` for 50 Hz lighting.
  The tuning files for this libcamera are in `ipa-patched`; an unpatched one refuses them.
- **NixOS: WirePlumber and PipeWire see the camera tuning.** The variable that names its folder was only set for login
  shells, so camera apps ran without it.
- **Sensors after boot on every distribution:** iio-sensor-proxy is started again when it exits, as it does when it
  starts before the sensor hub is up. The restart was only in the optional Debian/Ubuntu/Fedora drop-in, so on NixOS
  (and other roots without it) the accelerometer was missing after most boots until the proxy was restarted by hand.
- **NixOS: the sensor stream stops during sleep.** The module links the `tb323fu-sensors` sleep hook into
  `/etc/systemd/system-sleep`, the only place NixOS' systemd-sleep reads. Without it, auto-rotation kept the sensor
  hub streaming through s2idle and the SoC out of its deepest idle state.
- **NixOS: sensors keep working after a restart of the proxy.** The module builds iio-sensor-proxy with the patch the
  Debian and Ubuntu roots already use: a client that claimed a sensor while the proxy was starting (auto-rotation
  after every resume, now that the sleep hook runs) got its first value and then no updates.
- **USB port switching needs libgpiod, now pulled in.** `tb323fu-usb-port` (bottom/side port routing, and the
  boot-time recovery when the USB gadget stays "not attached" with a PC connected) uses `gpiodetect`/`gpioset`.
  Only the Fedora root installed them: on Ubuntu, Debian, Arch and NixOS the service and the udev rule exited without
  doing anything. The Debian package depends on `gpiod`, the Arch package on `libgpiod`, the Ubuntu/Debian and Arch
  builders install it, and the NixOS module puts it on the tools' PATH. Without it the script now says so in the
  journal instead of exiting silently.

## 0.4.10 — 2026-11-22

- **Going to Android leaves the Linux root clean:** `back-to-android` reboots through `systemctl reboot --force`
  from a running root, which remounts the root read-only first. With `reboot -f` the root needed journal recovery on
  the next start, and the initramfs then could not read the state root, so `boot next` and `boot default` were
  ignored after a trip to Android.
- `back-to-android` detaches the USB gadget before it reboots, so a root shell on the USB serial port (developer
  access) no longer delays the reboot by up to 15 s.
- **Systems:** a root partition that is not ext4 (empty, or formatted with another file system) is listed as such,
  with a note that roots must be ext4, instead of "unclean shutdown?".

## 0.4.9 — 2026-11-19

Platform files only; the helper itself is unchanged.

- **DisplayPort audio:** the ALSA UCM profile has a USB-C DisplayPort/HDMI output (MultiMedia3, `hw:CARD,2`), and
  the audio topology adds the DisplayPort path next to the speakers. It shows up as an output in the sound settings
  while a display is connected. Needs kernel t62 (patch 0207). Based on [#49](https://github.com/joonhoekim/tb323fu-linux/pull/49)
  by @vitalo233.
- **A fixed permanent Wi-Fi address:** `tb323fu-gen-ids` also writes the interface's address as `ath12k.macaddr`,
  so the address that network profiles are matched against no longer changes at every boot
  ([#56](https://github.com/joonhoekim/tb323fu-linux/issues/56)). Needs kernel t62 (patch 0210) and takes effect
  from the next boot.
- `tb323fu-dsp.service` runs its script from `/usr/libexec/tb323fu/tb323fu-dsp`
  ([#50](https://github.com/joonhoekim/tb323fu-linux/pull/50), @vitalo233).

## 0.4.8 — 2026-11-06

- **The LED ring goes dark while the screen is off:** a new setting, on by default. The LED chip runs the ring's
  effects by itself, so before the ring stayed lit with the screen off and through suspend. The charge indicator and
  the charge colors (when they take over) still show, and notification pulses still blink.
  `tb323fu-ctl ledring off-with-screen on|off`, settings app Lights & Vibration → LED Ring, `ledring.off_with_screen`
  in `helper.toml`, D-Bus `OffWithScreen`.

## 0.4.7 — 2026-11-06

- **LED ring modes Chase and Rainbow:** one dot with a short tail in the ring color, or the nine colors Lenovo's
  Android uses, turning around the ring. The LED chip runs them through the kernel driver's `rotation` (kernel t59,
  patch 0154), so they cost no CPU and keep running while the screen is off. `Speed` is the time of one turn
  (1000..20000 ms). The charge colors take over in these modes too. On an older kernel the two modes are refused.
  `tb323fu-ctl ledring chase|rainbow`, settings app Lights & Vibration → LED Ring. Based on
  [#34](https://github.com/joonhoekim/tb323fu-linux/pull/34) by @vitalo233.
- The default ring brightness is 128 (was 40). From kernel t59 the brightness also sets the LED current, up to
  30 mA at 255, so the ring is much brighter at the same value than before; a value saved in the settings is kept.

## 0.4.6 — 2026-11-04

- **Compressed swap in RAM, on by default:** the root images had no swap, so a working set larger than the RAM got
  programs killed. `tb323fu-platform` now sets up zram at every start (`tb323fu-zram.service`: zstd, as large as the
  RAM, priority 100, `vm.swappiness=100`, `vm.page-cluster=0`); an existing zram swap (Fedora's zram-generator) is
  left alone. `/etc/tb323fu/zram.conf` (`ENABLED`, `SIZE`, `ALGORITHM`). Package upgrades enable it too.
- The helper switches it: `tb323fu-ctl memory zram [status] | on | off | size MIB|ram`, settings `memory.zram` and
  `memory.zram_size_mib`, D-Bus object `Memory`, polkit action `memory`, settings app Performance → Memory.
  NixOS: `services.tb323fu.zram.enable` (default on) and `zram.memoryPercent`, through `zramSwap`.

## 0.4.5 — 2026-10-30

- **`tb323fu-check`:** a new command in the platform package checks each part of the tablet (DSPs, GPU, touch, pen,
  audio, sensors, cameras, Wi-Fi, Bluetooth, battery, the last start) and prints PASS / WARN / FAIL with a hint for
  each failure. `tb323fu-check --markdown` is a report to paste into an issue; it holds no device IDs, addresses,
  network names or log lines. The diagnostics export (`tb323fu-ctl diagnostics export`) includes its output.
- The Debian platform package recommends `libcamera-ipa` and `libspa-0.2-libcamera` (the Arch package lists
  `libcamera` and `pipewire-libcamera`), so apps find the cameras.

## 0.4.4 — 2026-10-29

- **Sensors on every install:** `tb323fu-platform` now builds the sensor hub's files for hexagonrpcd at the first
  start (`tb323fu-sensors-tree`), from the tablet's own partitions, read-only, after they show up. Before, a root
  needed them set up by hand, and a root installed with `tools/install/install.sh` came up with no sensors
  ([#17](https://github.com/joonhoekim/tb323fu-linux/issues/17)).

## 0.4.3 — 2026-10-22

- **Fixed Rate is a list:** the app offers 30, 60, 90, 120, 144 and 164 Hz, as far as the current display mode
  allows, instead of a number in 30 Hz steps (which could not reach 144 and offered 150). A rate set another way
  (`tb323fu-ctl refresh manual HZ`) still shows. The kernel side is unchanged.

## 0.4.2 — 2026-10-15

- **Bypass keeps the charger at full power:** with a kernel that has the charge current limit (series patch 0132,
  kernel t51), Bypass raises the limit to 100 % and holds the battery with a small charge current instead of lowering
  the limit to the charge, so the USB PD contract stays at 9 V instead of dropping to 5 V (~12 W) — measured 8.97 V in,
  ~85 mA into the battery, and the battery still helps when the load is over what the charger gives. It starts at the
  full current until the charger charges (the firmware does not start under a small limit), and starts a charger that
  stopped (replugged) again. New settings: `battery.bypass_method` (`auto` / `current` / `limit`),
  `battery.bypass_current_ma` (50..1000, default 100); `tb323fu-ctl bypass method|current`; D-Bus `BypassMethod`,
  `BypassMethodActive`, `BypassCurrentMa`, `ChargeCurrentMa`, `SetBypassMethod`, `SetBypassCurrent`; app rows under
  Charging.
- **Stalled charging is restarted:** on a charger, below the start threshold and "Not charging" for 3 minutes (the
  firmware stops by itself at times), the limit is taken below the charge for a moment and back, which starts it
  again; at most every 30 minutes, above 55 %. `battery.stall_rescue` (default on), `tb323fu-ctl battery stall-rescue`,
  D-Bus `StallRescue`, app switch "Restart Stalled Charging".
- **A Bluetooth mouse's battery is no longer taken for the tablet's:** power supplies with `scope` Device are skipped
  (a connected mouse showed its charge, and a 100 % charge limit, as the tablet's).
- About shows the patch series again: `SeriesTag` falls back to the tag of a `-tb323fu-TAG` kernel release (it said
  `unknown`).

## 0.4.1 — 2026-10-06

- **Refresh follows the display mode:** in the 164 Hz panel mode the fixed rate goes up to 164 Hz and Full Rate
  (was "Always 120 Hz") means the mode's rate. New `MaxHz` property on the `Refresh` object, read from the kernel's
  `idle_refresh_state`.

## 0.4.0 — 2026-10-06

- **Mesa channel:** the project's Mesa build for the Adreno 840 (Turnip Vulkan, rusticl OpenCL, binary releases)
  from `mesa-*` releases on GitHub Releases, next to the distribution's Mesa, which stays installed and
  untouched. `tb323fu-ctl mesa check | download | install | update | on | off | keep | rollback`; switching on sets
  the loader variables for the next login (`/etc/environment.d/60-tb323fu-mesa.conf`,
  `/etc/profile.d/tb323fu-mesa.sh`). A version switched on is on trial: without Keep, the third start goes back to
  the distribution's Mesa. `tb323fu-mesa run|distro COMMAND` (also `tb323fu-ctl mesa run|distro`) picks the driver
  for one command whatever the session setting. New D-Bus object `Mesa`, polkit action `mesa-install`. Settings
  app: Performance → Graphics Drivers, with a Keep banner while a version is on trial.
- `tools/mesa-release.py` makes and checks the Mesa release assets.
- **Settings survive a restart:** Bypass turned off during the performance thermal profile stays off
  (`thermal.bypass_declined`); Bypass on is applied again at start; the brightness the panel heat limit lowered and
  the Wi-Fi interfaces whose power saving the helper switched off are given back after a restart; a config file that
  does not parse is kept as `helper.toml.bad` before the defaults are used.
- The app icon is the site's pixel tablet on a blue tile.
- Release tarballs and packages carry the license notices of the Rust crates (`THIRD-PARTY-LICENSES`).

## 0.3.1 — 2026-10-04

- The GNOME quick settings tile, its menu header and the settings app's sidebar are labeled **Device** (was "Tablet",
  which did not fit the tile); the extension is listed as "Open Device Helper".
- American spelling in the app, `tb323fu-ctl` help and error messages ("color", "canceled").

## 0.3.0 — 2026-10-04

- **The helper updates itself** from `helper-vX.Y.Z` releases on GitHub Releases (the same channel and checks as
  kernel updates): `tb323fu-ctl helper check | download | install | update | rollback`, About → Helper Updates in
  the settings app, a new D-Bus object `HelperUpdate`, polkit action `helper-update`. The swap runs in a transient
  unit, keeps the previous version, restarts the helper and goes back by itself when the new one does not answer
  within 30 s. Only where nobody else owns the helper: when dpkg, pacman, rpm or NixOS installed it, the helper
  says what to do instead (the commands it showed before pointed at repositories that do not exist).
- `tools/helper-release.py` makes and checks the release asset set; `install.sh` takes `BUILD_DIR`.
- **tb323fu-platform:** `back-to-android` is installed with `#!/bin/sh`. It started with `#!/bin/busybox sh`, so on
  a root without busybox (Ubuntu) "Restart into Android" and the volume-key way back failed.

## 0.2.0 — 2026-10-03

- Renamed from "Tablet Settings" to **Open Device Helper** (application and D-Bus IDs `io.github.joonhoekim.OpenDeviceHelper*`).
- **Kernel updates** from this repository's GitHub Releases (testing / stable channel) and **kernels from a file**:
  repacked into your stock boot image, `linux-good.img` kept, written with read-back, tried on the next start and
  rolled back after failed starts; Keep / rollback in the app and `tb323fu-ctl kernel`. Release notes rendered from Markdown.
- **Performance profile**: CPU and GPU limits per profile, CPU boost switch, thermal profiles (quiet / default /
  performance), panel heat protection (dims at 55 °C), low-latency Wi-Fi in the performance profile.
- **Charging**: recharge gap, "full by" schedule (charge to 100 % before a set time), battery health.
- **Lights & Vibration**: LED ring solid color (a palette of nine in the app), hardware breathing on kernels with the
  pattern trigger, notification pulse; vibration strength and test.
- **USB**: wake on charger plug, USB-C port roles shown.
- Multiboot (Systems page, `tb323fu-ctl boot`), read-only thermal readings, per-root health checks.
- Fixes: polkit policy that registered no actions after a restart, -/+ buttons, fewer password prompts, the daemon
  restarts on upgrade, LED brightness lost after a color change.

## 0.1.0 — 2026-10-01

First version: charge limit and bypass, Switch to Android, torch, idle refresh rate, GPU profile, USB wake and developer
mode, emergency key, diagnostics export; `tb323fu-helperd`, `tb323fu-ctl`, the settings app and the GNOME Shell extension.
