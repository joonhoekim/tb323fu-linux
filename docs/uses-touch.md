# Touch interfaces

The kernel does not care which desktop runs on it. The touchscreen, the pen, rotation and the light sensor reach
every desktop the same way (libinput, iio-sensor-proxy), so the choice is about how each one feels in two hands.

## Checked on this tablet

What was checked on each system is in [Distributions](distros.md).

| Interface | Where we run it | Good for | Keep in mind |
|---|---|---|---|
| **GNOME** | Debian, Ubuntu, Fedora, NixOS, Arch | the most complete: touch gestures, an on-screen keyboard that comes up when a finger taps a text field, auto-rotation, and the helper's GNOME extension (charge limit, refresh rate, torch) | a desktop shell first; on 8.8 inches some apps are cramped. Keep an integer scale (the platform files set this) |
| **Phosh** | postmarketOS | a phone-style shell: big touch targets, its own keyboard, rotation | made for phones first |
| **Plasma Mobile** | postmarketOS (experimental) | the KDE apps in a touch shell | experimental here |
| **GNOME Mobile** | postmarketOS (experimental) | GNOME's apps with a phone-style shell | experimental here |
| **Gaming Mode** (SteamOS, Armada) | SteamOS community port, Armada | a full-screen Steam interface | turned by gamescope; touch needs a calibration matrix, which the builders add |
| **subline** | NixOS, Debian/Ubuntu (its install guide) | a desktop designed for this tablet (below) | a personal, experimental project |

### subline

[subline](https://github.com/joonhoekim/subline) ([website](https://joonhoekim.github.io/subline/)) is a touch-first
Wayland desktop that began on this tablet. GNOME, KDE and Hyprland are fine desktops, but none felt as easy in two hands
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

## Community projects

### Two Thumbs

[Two Thumbs](https://github.com/Bootsan/two-thumbs) adapts GNOME's built-in on-screen keyboard for typing
with both thumbs. It uses the full screen width in portrait and landscape, lets you move the cursor by
dragging on the space bar, and uses the tablet's vibration motor for key feedback.

The extension suggests words in English and French. Word learning is on by default. You can turn it off
or erase locally learned words in the extension's settings.

Bootsan, the author, [reports using it daily on a TB323FU](https://github.com/joonhoekim/tb323fu-linux/discussions/111)
with Arch Linux ARM and GNOME 51. We have not tested the extension ourselves.

## More to try

Not tried on this tablet yet; what is said here comes from each project's own pages. Reports are welcome.

| Interface | What it is | Touch | Packages |
|---|---|---|---|
| [Denial](https://denialwm.org/) | a Wayland compositor in Rust and Flutter (Smithay), with a touch-first shell for phones and tablets, [Denial Mobile](https://denialwm.org/mobile.html). Public beta | Denial Mobile: gestures, a built-in on-screen keyboard, auto-rotation, a swipe-based recents view. Its device list covers other Snapdragon phones and tablets on its own kernel | its own repositories for Arch, Debian 13/Ubuntu 24.04, Fedora 44, Alpine; a NixOS flake |
| **Hyprland** + [hyprgrass](https://github.com/horriblename/hyprgrass) | a tiling compositor plus a plugin for touchscreen gestures | swipe from an edge, multi-finger swipes, workspace swipe; add an on-screen keyboard and rotation from the next section (hyprgrass suggests iio-hyprland for rotation) | `hyprpm` or Nix. The plugin calls itself alpha |
| [Lomiri](https://lomiri.com/) | Ubuntu Touch's convergent shell (formerly Unity8), for phones, tablets and desktops | adapts to the screen and input; on desktops it is not yet complete | Debian (`apt install lomiri`), Alpine, NixOS (`services.desktopManager.lomiri.enable`), postmarketOS |
| [Sxmo](https://sxmo.org/) | a minimal, menu-driven environment on sway for Linux phones | gestures bound to scripts (lisgd); menus also work with the hardware buttons | Alpine, postmarketOS |

[niri](https://github.com/YaLTeR/niri) accepts touch input but has no touchscreen gestures yet (its FAQ).

## Parts for any compositor

A tiling window manager such as sway or Hyprland becomes usable by touch with three parts:

- **On-screen keyboard:** [wvkbd](https://github.com/jjsullivan5196/wvkbd) (wlroots; it can show itself on a text
  field when the compositor supports the input-method protocol, and has a layout for larger touchscreens) or
  squeekboard (Phosh's keyboard).
- **Rotation:** iio-sensor-proxy already reports the orientation here (`monitor-sensor`); a small daemon turns it into
  the compositor's rotate command, for example iio-hyprland.
- **Gestures:** lisgd reads the touchscreen itself and runs a command per swipe (Sxmo uses it); hyprgrass does the
  same inside Hyprland.
