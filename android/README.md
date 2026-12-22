# Switching between Android and Linux

This directory describes the switching mechanism. Rooting, setting it up and recovery are in
[docs/rooting.md](../docs/rooting.md) and [docs/recovery.md](../docs/recovery.md).

Android stays installed. Linux boots from the same `boot` partition slot Android uses, and each side can hand the tablet back to the other
without a PC.

## The model

- The tablet always boots **slot `_a`**. Slot `_b`'s `boot_b` partition is never booted, so it is used as storage.
- **`boot_b` keeps a copy of your stock Android boot image** — the way back. Its sha256 is recorded once and every tool checks it before
  writing anything: if `boot_b` is not that image, nothing is written.
- **Linux runs by writing its boot image into `boot_a`**; **Android comes back by copying `boot_b` into `boot_a`**. Only `boot_a` changes.
  Partitions are always found by GPT name (`boot_a`, `boot_b`), never by number — the same storage unit holds the bootloaders.

| Direction | How | Where the code runs |
|---|---|---|
| Android → Linux | KernelSU module **Switch to Linux**: its Action button writes the Linux image to `boot_a`, verifies it and reboots | Android (`switch-to-linux/action.sh`) |
| Linux → Android | `back-to-android <hash>`: copies `boot_b` into `boot_a`, verifies, reboots. Also saves the running Linux image so the Action button boots the same one back | Linux (`back-to-android`, installed as `/usr/sbin/back-to-android` by the platform files) |
| Linux → Android, emergency | **hold volume up + volume down together for 10 s** — runs `back-to-android` even if the desktop is frozen (as long as the kernel runs) | Linux root filesystem service |
| from a PC | `tools/cycle.sh` (through Android and adb) or `tools/flash-boot.sh` (from the running Linux over SSH) | PC |

Which image the Action button writes: the Linux image that ran last (saved by `back-to-android` to `/var/lib/tb323fu/linux-current.img` on
the Linux state root, mounted read-only from Android), else a staged fallback in `/data/adb/tb323fu/linux.img`. The state root is the
first present of `baldur-root`, `baldur-root-sd`, then the `tb323fu-*` partitions in sorted order — the root the initramfs reads the boot
selection from ([kernel/initramfs](../kernel/initramfs/README.md#root-partitions-and-multiboot)); `back-to-android` mounts it when
running from another root. `test-state-root.sh` checks both scripts' choice offline.
Kernel updates ([docs/helper.md](../docs/helper.md#kernel-updates)): when the saved image is a kernel still on trial
(installed by the helper, not yet confirmed) or one that failed its trial — by `kernel-state` on the state root — the
Action button writes the last confirmed image, `linux-good.img`, instead and says so.
If writing, syncing or verifying `boot_a` fails, the Action button tries to restore Android from `boot_b`
and stops without rebooting. If it cannot verify the restore, **do not reboot**.

If both directions fail, the tablet can still be recovered with Qualcomm EDL and a full backup — make one before trying any of this
([recovery](../docs/recovery.md)).

## Files

| File | What it is |
|---|---|
| `switch-to-linux/` | the KernelSU module (`module.prop`, `action.sh`); `android.sha256` is added at install time |
| `install-module.sh` | PC helper: `prepare-boot-b` (copy the running Android boot image into `boot_b` once), `install` (build the module with the hash of `boot_b` and install it), `stage IMG`, `status` |
| `back-to-android` | the Linux-side script (POSIX sh; the initramfs runs the same file with busybox) |

## Setting it up

`prepare-boot-b`, then `install` (note the printed hash — the Linux side needs it), then `stage linux-boot.img`.
The guided install script prepares the backup and module in its `wayback` step and stages the image in `boot`.
See [the manual commands](../docs/install-manual.md#2-the-way-back-androids-boot-image-in-boot_b).

If a manual backup write failed, retry with `android/install-module.sh prepare-boot-b --rewrite` while
Android is still running with its original image in `boot_a`. A matching hash alone can hide a failed
`fsync`. The guided installer remembers an unfinished backup in its work directory and asks before retrying.

Run `bash android/test-boot-writes.sh` on a Linux PC to test the installer and the Action button offline.
It uses regular files and a mock `adb`.

Nothing here contains device-specific data; the Android image hash is computed from your own `boot_b`.
