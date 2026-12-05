# Touch-friendly desktops

The kernel does not care which desktop runs on it. The touchscreen, the pen, rotation and the light sensor reach
every desktop the same way (libinput, iio-sensor-proxy), so the choice is about how each one feels in two hands.
What was checked on each system is in [Distributions](distros.md).

| Desktop | Where we run it | Good for | Keep in mind |
|---|---|---|---|
| **GNOME** | Debian, Ubuntu, Fedora, NixOS, Arch | the most complete: touch gestures, an on-screen keyboard that comes up when a finger taps a text field, auto-rotation, and the helper's GNOME extension (charge limit, refresh rate, torch) | a desktop shell first; on 8.8 inches some apps are cramped. Keep an integer scale (the platform files set this) |
| **Phosh** | postmarketOS | a phone-style shell: big touch targets, its own keyboard, rotation | made for phones first |
| **Plasma Mobile** | postmarketOS (experimental) | the KDE apps in a touch shell | experimental here |
| **GNOME Mobile** | postmarketOS (experimental) | GNOME's apps with a phone-style shell | experimental here |
| **Gaming Mode** (SteamOS, Armada) | SteamOS community port, Armada | a full-screen Steam interface | turned by gamescope; touch needs a calibration matrix, which the builders add |
| **subline** | NixOS, Debian/Ubuntu (its install guide) | a desktop designed for this tablet (below) | a personal, experimental project |

## subline

[subline](https://github.com/joonhoekim/subline) ([website](https://joonhoekim.github.io/subline/)) is a touch-first
Wayland desktop that began on this tablet. GNOME, KDE and Hyprland run well here, but none felt as easy in two hands
as Android or iPadOS, and copying a phone shell does not suit Linux apps, which keep running and want a window
manager.

- **Windows on a grid.** The screen is one cell of a grid, 3×3 by default. A new window splits the cell you are in;
  nothing floats.
- **Gestures that follow the finger.** Three fingers drag the next cell in one to one, and letting go halfway springs
  back. Four fingers open the overview. Frequent actions start where the thumbs reach while both hands hold the tablet.
- **One program.** The compositor, window manager and shell (top bar, dock, overview, on-screen keyboard with Hangul,
  lock screen, notifications) are one program built on Smithay (Rust), so they share one gesture recognizer. Every
  action is also a key binding and an IPC command.

It is a personal project: the config format and IPC change without notice, and most of its documentation is in
Korean. To try it: [Install](https://github.com/joonhoekim/subline/blob/main/docs/install.md) (Debian/Ubuntu and
NixOS).
