# Kernel

A patch series on top of a fixed upstream base. There is no kernel fork: clone the base, apply `patches/` in order, build.

## For reviewers

The 202 patches on Linux v7.4 are grouped by subsystem below. [PROVENANCE.md](PROVENANCE.md) lists their origins, authors and upstream status.

| Area | Patches |
|---|---|
| Display: DPU, DSI, MDSS | 0007, 0008, 0009 (display clocks), 0023, 0029 (MDSS SMMU), 0032, 0050, 0052, 0065, 0079, 0081-0083 (INT2 GDSC), 0110 (idle refresh rate), 0216 (its timeouts at the slowest rate), 0229 (one flush per CTL per kickoff), 0131 (colour management without a modeset), 0257 (program PLL_SYSTEM_MUXES on the first PHY enable) |
| DSI panel and backlight | 0019 (second DSI in the SoC DT), 0020, 0066, 0109 (NT36523 CSOT panel modes), 0142 (144 Hz), 0144 (physical size), 0247 (reset left alone when the panel is off, for the touch wake gesture), 0028 (AW99706 backlight) |
| DisplayPort and the USB-C combo PHY | 0051, 0057, 0098, 0101, 0102, 0137 (no re-probe of a set-up sink), 0155 (a sink attached at boot), 0228 (HPD low after an unplug during suspend), 0157-0164 (IRQ_HPD events v8), 0172-0200 and 0202-0203 (MST v10), 0201 (mixer allocation), 0205 (plug tracking and SST PHY cleanup), 0138, 0139 (four-lane HBR3, e.g. 5120×2160 (21:9) at 75 Hz), 0096, 0099, 0100, 0133 (DP-only mode across suspend), 0150, 0151 (DP PHY released after an unplug, so USB survives the next suspend) |
| USB and Type-C | 0059 (USB GDSCs), 0061 (UCSI), 0104 (dwc3), 0231-0235 (eUSB2 PHY type, dwc3 wakeup interrupts for eUSB2), 0211-0213 (dwc3 UTMI clock in DP-only modes, v4 as sent upstream) |
| Power, charging, ADC | 0033, 0107, 0132 (qcom_battmgr), 0039 (PMIC5 Gen4 ADC) |
| Audio | 0034, 0035 (ASoC), 0075-0077 (GPR/APM), 0207 (DisplayPort audio link) and the [out-of-tree amplifier driver](#out-of-tree-module) |
| Camera | 0040 (CAMSS), 0045 (S5KJNS and GC08A8 sensors), 0047 (focus motor), 0063 (rear color filter order), 0064 (orientation and rotation), 0116 (CAMSS bandwidth vote), 0249 (rear gain range), 0251 (restore the saved focus on resume), 0252 (GT9764 final step timing) |
| Video (iris) | 0084-0089, 0091-0095, 0111, 0112, 0255 (allocate the intra block copy buffer only for AV1), 0256 (Iris4 AV1 line buffer sizing for 10-bit 128×128 superblocks) |
| GPU | 0227 (DDR votes at 826-1000 MHz, the downstream bus maxima) |
| CPU idle and capacity | 0031, 0106, 0118 (PSCI domains and cluster idle), 0117 (capacity-dmips-mhz) |
| Thermal | 0108 |
| Storage (UFS, microSD) | 0119 (UFS multiple I/O queues), 0128 (keeps the queue state over suspend), 0152 (keeps the microSD card when its extension registers or cache enable fail), 0215 (pads at 6 mA, as the stock firmware), 0224-0226 (BH201 retimer: the slot at 100 MHz by default, calibrated to 202 MHz with `sd_retimer_o2.calibrate=1`) |
| Memory bus scaling | 0120-0127 (memlat in CPUCP firmware over the SCMI Qualcomm vendor protocol: DDR, LLCC, DDR_QOS), 0250 (the read-back not polled by default) |
| Clocks and power domains | 0046, 0072, 0073, 0103 |
| Wi-Fi, Bluetooth, PCIe | 0024 (WCN7860 support), 0058, 0113 (ath12k RX refill ring), 0209-0210 (a fixed permanent MAC address), 0258 (restore WCN7860 reception after 5 GHz power limit changes), 0259 (keep 5 GHz range when switching to countries without 6 GHz rules such as CN), 0030, 0130 (Bluetooth), 0049 (PCIe), 0078 (active-low WCN7860 WAKE) |
| Input, haptics, LEDs | 0025-0027, 0053 (NT36536 touch and pen), 0248 (opt-in double tap to wake), 0143, 0145, 0146, 0153 (Tab Pen Plus report formats, pressure range, tilt axes), 0217-0222, 0240-0245 (AW86937 haptics: AUTO_BST/VBAT fix, DT boost voltage and 170 Hz LRA, AW86937 analog init, 170 Hz waveform bank and native one-shot FF, board DT, a stop for a rumble replaced by a delayed click), 0048, 0154 (AW22127 LED ring: color effects, zones, LED current), 0246 (the folio cover Hall switch as a lid switch on GPIO 65) |
| Virtual machines (Gunyah host) | 0237 (`/dev/gunyah` from the Android common kernel), 0239 (VMs with shared, not lent, memory), 0238 (large ones) |
| Board device tree, config, boot | 0236 (the Gunyah watchdog in place of the emulated APSS one, which never resets the SoC), 0230 (the DCC TPDM marked failed: reading its ID hangs boot on newer firmware), 0054 (board DTs), 0055 (config fragments), 0148 (no `no_console_suspend`), 0156 (dwc3 glue built in), 0214 (system clock not set from the PMIC RTC), 0011 (defconfig fragment), 0021 (built-in DTB), 0022 (boot progress marks, debug) |

The **Status** column of PROVENANCE.md says where a patch stands upstream:

| Status | Means |
|---|---|
| upstream, upstream (linux-next) | already merged upstream or queued in a maintainer tree. Carried until the base includes it |
| pending upstream | someone else's series on the mailing list, not merged yet |
| community, not upstream | from a community tree ([kaanapali-mainline](https://github.com/kaanapali-mainline/linux), [infiniti-mainline](https://github.com/infiniti-mainline/linux)), not posted upstream |
| Android common kernel, not upstream | from the [Android common kernel](https://android.googlesource.com/kernel/common/), whose driver was not merged upstream |
| sent upstream, upstream vN | this project's patch, posted to the mailing list (date, version and review state in the column) |
| upstream candidate | this project's patch, written to be sent but not posted yet |
| local | this project's patch, specific to this board or not ready for upstream |
| local workaround | avoids a problem without fixing its cause (0106, 0118) |
| superseded | a newer upstream or linux-next change (named in the column) does the same |

"0115" is missing on purpose: it is a debugging aid kept out of the series. 0067-0071 and 0140 are in v7.3 and were dropped with the move from v7.3-rc4.

## Base

The base is torvalds/linux `v7.4` (`87b69755cfd30f028f8f8822a7f1ea88036f7d88`).
Of the 243 patches on v7.3, 172 carry over unchanged and 29 were adapted. The new base already provides
40 changes and the remaining two patches cancelled each other out. The retained patches keep their numbers.

Start from a clean tree and use only the current `patches/`. For example, the old QFPROM patch still applies
but duplicates the Kaanapali node in v7.4 and breaks the device tree build.

## Reproduce the tree

```sh
git clone --depth 1 -b v7.4 https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git linux-tb323fu &&
    cd linux-tb323fu &&
    git am /path/to/tb323fu-linux/kernel/patches/*.patch
```

## Configuration

`config/` holds:

| File | What |
|---|---|
| `baldur.fragment` | the board fragment, merged after `arch/arm64/configs/kaanapali-oneplus-infiniti_defconfig` (the OnePlus 15 fragment, added by patch 0011) |
| `baldur-display.fragment` | **required**, merged after `baldur.fragment`: panel driver and backlight built in, the display device tree (`kaanapali-lenovo-baldur-display.dtb`) as the built-in DTB, the touch module — without it the kernel has no panel |
| `baldur-kexec.fragment` | variant for kexec images started from Android (bring-up only) |
| `baldur-netfilter.fragment` | netfilter for distribution firewalls and containers (iptables-nft, firewalld, ipset), merged after the display fragment; see below |
| `baldur-extra.fragment` | merged last: everyday devices and file systems (exFAT, NTFS, btrfs, game controllers, UAS, tethering), Waydroid's binderfs, MGLRU, zswap, BTF/kprobes/ftrace, and virtual devices for automated tests (vkms, dummy sound, dummy USB, vivid). Modules load only when used; the file lists what is built in |
| `reference.config` | a full kernel configuration for comparison. Check `CONFIG_LOCALVERSION` for the build it came from |

Patch 0055 also adds the fragments to the tree (`arch/arm64/configs/`), as they were when it was written. The
copies here are the current ones, and have `CONFIG_INITRAMFS_SOURCE` blanked — set it to your own initramfs (built with [`initramfs/build.sh`](initramfs/)); the version inside patch 0055 still names the path of the original build machine.

<details>
<summary>What <code>baldur-netfilter.fragment</code> enables</summary>

iptables-nft's `nft_compat`, xt matches, REJECT/rpfilter and ipset. The first part is `=m` only and can be added to an
existing build without a new Image. The second part (`NFT_FIB_IPV6`/`NFT_FIB_INET` for firewalld's IPv6 rpfilter,
`NF_CT_NETLINK`, conntrack mark, redirect, the nft bridge and netdev families) changes vmlinux and the core netfilter
modules, so it needs a new Image and the whole matching modules set. Still off: legacy iptables tables, conntrack
zones/labels, ARP tables.

</details>

The v7.4 Binder driver includes binderfs and depends on Rust. The extra fragment requests `CONFIG_RUST=y`
and `CONFIG_ANDROID_BINDER_IPC_RUST=y`. Install rustc with matching Rust library sources, rustfmt, bindgen
and libclang. The [device test](../docs/hardware-status.md#linux-74-device-test) used Clang and libclang
23.1.6, LLD and other LLVM utilities from LLVM 18, rustc 1.99.1 and bindgen 0.72.1.

`kaanapali-oneplus-infiniti_defconfig` is itself a fragment on top of the arm64 `defconfig`. Choose a unique
`CONFIG_LOCALVERSION` for each build and pass an empty `LOCALVERSION=` to make so the module directory matches
the kernel release. Finish `dtbs` before starting `Image` because `builtin_fdt.o` embeds the display DTB.

```sh
T=/path/to/tb323fu-linux
(
set -e
C="$T/kernel/config"
make ARCH=arm64 LLVM=1 O=out LOCALVERSION= rustavailable
make ARCH=arm64 LLVM=1 O=out LOCALVERSION= defconfig
set -- "$C/baldur.fragment" "$C/baldur-display.fragment" "$C/baldur-netfilter.fragment" "$C/baldur-extra.fragment"
scripts/kconfig/merge_config.sh -m -O out out/.config \
    arch/arm64/configs/kaanapali-oneplus-infiniti_defconfig "$@"
scripts/config --file out/.config --set-str LOCALVERSION -tb323fu-mybuild1
make ARCH=arm64 LLVM=1 O=out LOCALVERSION= olddefconfig
python3 "$T/tools/kernel-config-check.py" out/.config "$@"
make ARCH=arm64 LLVM=1 O=out LOCALVERSION= -j"$(nproc)" dtbs
make ARCH=arm64 LLVM=1 O=out LOCALVERSION= -j"$(nproc)" Image modules headers_install
)
```

This first link produces `modules.builtin` for module installation. Follow the [manual build](../docs/install-manual.md#3b-build-it-yourself)
to install the modules, build the initramfs and link the final Image.

## Out-of-tree module

The speakers need the Awinic aw882xx amplifier driver, which is not in upstream Linux. Its GPL-2.0 source is in
[`out-of-tree/aw882xx/`](out-of-tree/aw882xx/); build it against the same kernel build and install it in `extra/`:

```sh
make O=out ARCH=arm64 LLVM=1 LOCALVERSION= M="$T/kernel/out-of-tree/aw882xx" CONFIG_SND_SOC_AW882XX=m \
    INSTALL_MOD_PATH="$PWD/mods" INSTALL_MOD_DIR=extra INSTALL_MOD_STRIP=1 modules modules_install
# -> mods/lib/modules/<release>/extra/snd-soc-aw882xx.ko, then depmod
```

## Device tree

`dts/` has the board files as they are after the whole series is applied (they are added by patches 0054, 0064, 0078, 0095 and 0108):
`kaanapali-lenovo-baldur.dts` (the board), `kaanapali-lenovo-baldur-display.dts` (the one the tested kernel uses), `kaanapali-lenovo-baldur-kexec.dts`,
and the `baldur-*.dtsi` pieces they include. The SoC side (`kaanapali.dtsi`) comes from upstream plus the series.

## Built-in device tree and fixed command line

The bootloader on this tablet cannot be made to pass our device tree or command line, so the kernel carries both:

- **Built-in DTB** (patch 0021, `CONFIG_ARM64_BUILTIN_FDT=y`, `CONFIG_ARM64_BUILTIN_FDT_NAME="qcom/kaanapali-lenovo-baldur-display.dtb"`):
  the kernel ignores the DTB the bootloader hands over and uses the one linked into the Image.
- **Fixed command line** (`CONFIG_CMDLINE_FORCE=y`): the command line in the boot image header is ignored. The command line is `CONFIG_CMDLINE` in
  [`config/baldur.fragment`](config/baldur.fragment).

  <details>
  <summary>Why each option is there</summary>

  | Option | Why |
  |---|---|
  | `icc-rpmh.qos_disable=1`, `icc_rpmh.qos_disable=1` | leave the interconnect QoS settings the bootloader programmed (built-in and module spelling) |
  | `fw_devlink.sync_state=timeout` | let providers finish `sync_state` after a timeout even if a consumer never probes |
  | `fbcon=font:TER16x32` | a readable console font on the 3040x1904 panel |
  | `panic=10`, `oops=panic` | reboot 10 s after any oops/panic instead of hanging |
  | `console=tty1`, `keep_bootcon` | kernel messages on the panel, keeping the early boot console |
  | `qcom_scm.download_mode=full` | on a crash, stop in the Qualcomm dump mode so a full memory dump can be taken |
  | `baldur.end=hold` | knob of the initramfs `/init`: normal boot with root selection — see [initramfs/README.md](initramfs/README.md) |
  | `consoleblank=120` | blank the text console after 2 minutes |
  | `mem_sleep_default=s2idle` | the only system sleep state this platform supports |
  | `cpuidle_psci_domain.allow_cluster_off=0` | patch 0118: no CPU cluster idle state in runtime idle, which avoids the resets it caused when idle (3 h without one vs 2 in 78 min, same display-off power); the cause in the cluster's power-down is not fixed, and s2idle still uses the state. `1` = upstream behavior; can be switched at run time in `/sys/module/cpuidle_psci_domain/parameters/allow_cluster_off` |

  </details>

## The kernel on the maintainer's tablet

The maintainer's tablet runs the release kernels. Test builds for an investigation add changes that are not part of the
series (for example an idle-state flight recorder, experimental panel modes, modem device tree nodes); they are not
released.

Default knobs in the series: the idle refresh rate policy is automatic (`msm.idle_refresh_policy=2`, patch 0110); the CPU cluster idle states are refused in runtime idle (`cpuidle_psci_domain.allow_cluster_off=0` on the built-in command line, patch 0118) — it avoids the idle resets that state caused, without fixing their cause; set `/sys/module/cpuidle_psci_domain/parameters/allow_cluster_off` to 1 to use them again.
All of it is built from one tree (no out-of-tree rebuilds of in-tree drivers any more); the only out-of-tree module is the aw882xx speaker amplifier driver, installed in `/lib/modules/<version>/extra/` (source and build: [out-of-tree/aw882xx](out-of-tree/aw882xx/)).

## Licensing

Patches and kernel sources are `GPL-2.0-only` (device trees keep their own SPDX identifiers). Imported patches keep their authors and `Signed-off-by` lines.
