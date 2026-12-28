# Tools

The scripts used while porting. The manual setup is in [docs/rooting.md](../docs/rooting.md) and [docs/install-manual.md](../docs/install-manual.md);
[`install/`](install/README.md) is the guided installer (Ubuntu on the microSD card; Windows/WSL2, Linux or macOS; status in [docs/install.md](../docs/install.md)).

Every script starts with its usage. The scripts that use SSH default to the tablet's USB address **192.168.7.2**
(PC: `192.168.7.1/24`). See [USB network from a Linux PC](../docs/after-install.md#usb-network-from-a-linux-pc)
for the developer setup and how to check the link. Set `TB323FU_HOST` to use another address (e.g. Wi-Fi).

## Build and flash (PC)

| Script | What it does |
|---|---|
| `build-boot.sh` | build the kernel (`dtbs`, then `Image`) and pack it into a boot image, optionally regenerating the initramfs first |
| `boot-repack-kernel.py` | put a new kernel into a stock Android boot image (header v4), keeping the stock boot signature, vbmeta blob and AVB footer layout |
| `helper-release.py` | the asset set of an Open Device Helper release (`tb323fu-helper-X.Y.Z-aarch64.tar.gz` with `MANIFEST`, `SHA256SUMS`) for the helper's self-update, and a check of it ([docs/helper-reference.md](../docs/helper-reference.md#helper-updates)) |
| `third-party-licenses.py` | the license files of the Rust crates built into the helper binaries, one text file for the helper release and the Debian packages |
| `figures/gen.py` | the documentation's figures as SVG in `docs/figures/`, one function per figure under `figures/figs/`; run it after changing one and commit the SVG |
| `kernel-release.py` | the asset set of a kernel release on GitHub Releases as the helper expects it (`Image-tb323fu-tNN`, `.gz`, `SHA256SUMS`, optional minisign), a check of it, and a local stand-in of the GitHub API for tests ([docs/custom-kernel.md](../docs/custom-kernel.md)) |
| `kernel-config-check.py` | a kernel `.config` (or `/proc/config.gz`) against the board fragments in merge order, and a list of debug options that change driver behavior (`DMABUF_DEBUG` broke every dma-buf the GPU imported in t38–t40); the release build stops on a FAIL |
| `flash-boot.sh` | write a boot image to `boot_a` from the running Linux over SSH, verify by read-back, reboot |
| `cycle.sh` | the same through Android: back to Android, write `boot_a` with root over adb, reboot, wait for Linux |

## Diagnostics and tests

| Script | Runs on | What it does |
|---|---|---|
| `fw-memory-check.py` | PC | the memory map of an Android firmware (`/sys/firmware/fdt`) against the devicetree built into a kernel `Image`: firmware regions Linux would use as RAM, kernel regions that no longer match ([docs/firmware-updates.md](../docs/firmware-updates.md)); tests: `python3 -m unittest discover -s tools/tests` |
| `post-crash.sh` | PC | after an unexpected reboot: collect pstore (also systemd-pstore's archive), the previous boot's journal tail, this boot's early kernel log |
| `boot-time.sh` | PC | boot-time measurement over N boots (time until SSH reports a new boot ID, systemd-analyze, first GNOME Shell journal timestamp, kernel lines below the console loglevel); mean/min/max |
| `codec-check.sh` | tablet | iris hardware codecs via GStreamer, bit-exact against software decoders: H.264/HEVC/VP9 decode, H.264/HEVC encode |
| `v4l2dec.py` | tablet | minimal V4L2 stateful (memory-to-memory) decoder client, Python standard library only; IVF input, NV12/P010 output |
| `av1-check.sh` | tablet | AV1 (8/10-bit) hardware decode with `v4l2dec.py`, bit-exact against libdav1d; VP9 as a control |
| `thermal-stress.sh` | tablet | CPU load with per-second clocks, temperatures and cooling states; `emul` steps the board sensor's emulated temperature |
| `screenshots/shoot.sh` | tablet (root) | screenshots of Open Device Helper's settings app (for bug reports or your own notes; the docs describe the app in text), light and dark: a headless GNOME Shell with a 1600x2560 virtual monitor at 200 % on its own D-Bus session and empty home (the panel's desktop is not touched), the app driven through AT-SPI (`shoot.py`), "Install Kernel from File" up to its confirmation (canceled, nothing installed); about 100 s |

## Repository

| Script | What it does |
|---|---|
| `labels-sync.sh` | create or update the GitHub labels from [`.github/labels.tsv`](../.github/labels.tsv) |

## Safety notes

- Writing `boot_a` is only safe when the way back exists: the stock Android boot image in `boot_b` (see [android/README.md](../android/README.md)).
- Do not `rmmod qcom_iris` on kernels without the iris remove-path fix: it can deadlock and reboot the tablet.
