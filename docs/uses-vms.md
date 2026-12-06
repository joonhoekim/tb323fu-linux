# Virtual machines (Gunyah)

A virtual machine (VM) is a second computer inside the tablet: its own kernel, its own system, its own share of
memory and cores, started and stopped like an app. On this chip that comes from **Gunyah**, Qualcomm's hypervisor.
The firmware starts Gunyah first, and Android or Linux run on top of it as its first VM. Gunyah can start more.

This is not the KVM that a Linux PC uses (`/dev/kvm` never appears here, because Gunyah keeps the level that KVM
needs; see [Why not KVM](#why-not-kvm)). The VM tool is [crosvm](https://crosvm.dev/), the one Android and
ChromeOS use, talking to Gunyah directly.

## How it differs from a container or a VM on a PC

A **container** (Docker, Podman, distrobox) is a group of ordinary processes that see their own files. It shares
the tablet's kernel, so it starts at once, costs almost no memory, and uses the GPU at full speed. But it cannot run
a different kernel, and the host's root can see everything inside it.

A **VM** brings its own kernel and gets a fixed share of memory. It takes a few seconds to start and reaches devices
through virtual ones (virtio), so disk and GPU are slower than on the host. In exchange, a crash or a broken kernel
inside it stays inside it.

On a **PC**, the VM is run by KVM, which is part of the host's kernel. The host is in charge, so its root can read
the guest's memory. Here the arrangement is different: Gunyah sits below both Linux and the guest, and Linux on the
tablet is itself one of its VMs. Because of that, Gunyah can take a protected guest's memory away from Linux
entirely, which KVM on an ordinary PC cannot do.

![Linux or Android, a guest VM and a protected VM side by side on Gunyah, which runs on the SM8850](figures/gunyah-layers.svg)

On a PC, KVM is part of the host's kernel, so the host sits below its guests. Here Linux and its guests sit side by
side on Gunyah.

| | Container | VM on a PC (KVM) | VM here (Gunyah) |
|---|---|---|---|
| Kernel | the host's | its own | its own |
| Who runs it | the host kernel | the host kernel | the hypervisor under the host |
| Can the host's root read its memory? | yes | yes | yes, unless it is a protected VM |
| Start | immediate | seconds | seconds |
| GPU | the host's, full speed | depends on the setup | OpenGL only, about half speed |

If all you want is another distribution's programs, a container is simpler and faster. Use a VM when you need its
own kernel, a full system that can break safely, or memory the host cannot read.

## What you can do with it

- **Run another system next to yours.** A guest such as Debian, with its own packages, reached over SSH, at
  nearly the speed of the tablet itself. Try software without touching your installed system, or keep a separate
  system for work.
- **Run a distribution's own image unchanged.** With UEFI firmware in the VM, a stock arm64 image boots through its
  own GRUB and kernel, as on a PC.
- **Keep something private even from the host.** In a *protected* VM, Gunyah takes the guest's memory away from
  the system that started it: the host cannot read it, even as root. A place for keys or other secrets.
- **Test kernels without rebooting.** A guest kernel boots and runs a test in about 5 seconds, so a kernel change can be tried, and a crash
  survived, without restarting the tablet.
- **3D in the guest.** OpenGL apps in the guest run on the tablet's GPU, at about half the host's speed.
- **Windows 11 on Arm** in a VM, with its desktop shown on the tablet's screen.

## Where it stands

| From | State |
|---|---|
| **Android** (rooted) | works with Android's own crosvm, nothing to install. A Linux guest boots as a protected VM |
| **Linux** | **experimental.** Our kernel has the host driver (patches 0237-0239, in release kernels after `kernel-t70`); crosvm needs its Gunyah backend. Debian guests, protected guests, OpenGL in the guest, UEFI guests and Windows 11 (with a crosvm fork, see below) work |

## VMs from Android

With root (KernelSU), Android's crosvm (`/apex/com.android.virt/bin/crosvm`) starts a Linux guest as a protected VM
without guest firmware (`--protected-vm-without-firmware`), with SELinux left enforcing. Tested with up to 4 cores
and 2 GB. Android's own route (`vm run --protected`) starts the device's signed guest firmware (pvmfw), which refuses
a guest kernel that is not signed for it.

## VMs from Linux (experimental)

The Gunyah host driver is not in mainline Linux (the upstream series stopped in 2024). Our kernel carries the
Android common kernel's driver from `android16-6.12`, the branch the tablet's Android kernel is built from (our first
test builds used the `android14-6.1` driver, as backported by
[ubuntu-galaxy-tab-s9-ultra](https://github.com/agcarbajo/ubuntu-galaxy-tab-s9-ultra) for the Galaxy Tab S9 Ultra).
With this kernel, `/dev/gunyah` exists (root only).

The VM tool is upstream crosvm built with its `gunyah` feature. On NixOS, this repository's flake has it
(`nix build github:joonhoekim/tb323fu-linux#crosvm-gunyah`; it builds on the tablet). Elsewhere,
build crosvm from source with `cargo build --release --features gunyah,virgl_renderer`.

A Debian guest with a disk image, a network and a serial console in a file (as root):

    crosvm run --disable-sandbox --hypervisor gunyah --mem 2048 --cpus 4 \
        --serial type=file,path=console.log,hardware=serial,num=1,console,earlycon \
        --block debian.raw \
        --net host-ip=192.168.250.1,netmask=255.255.255.0,mac=52:54:00:12:34:56 \
        --params "root=/dev/vda1 rw console=ttyS0" Image

`Image` is an arm64 guest kernel with the virtio drivers built in. The network is a tap device with the host at
192.168.250.1; give the guest an address in that subnet, and add NAT on the host for the internet. For a protected
guest add `--protected-vm-without-firmware --no-balloon`. To boot a distribution's own GRUB and kernel instead, pass
UEFI firmware ([edk2-gunyah](https://github.com/Droid-VM/edk2-gunyah), its `.fd` file) as the last argument in
place of `Image` and drop `--params`. For OpenGL, add `--gpu backend=virglrenderer,context-types=virgl2,egl=true,gles=true,surfaceless=true`.

Results:

| Guest | Result |
|---|---|
| Debian 13 cloud image, virtio disk and network (NAT) | boots to SSH in about 4 s. CPU about 0.9× the host, memory bandwidth the same, disk writes about a third (one virtio queue). Up to 8 GB and 8 cores |
| Protected VM (memory lent, not shared) | boots Debian. When the host touches guest memory it gets `SIGBUS`. The guest kernel needs `CONFIG_DMA_RESTRICTED_POOL=y`, and crosvm needs `--no-balloon` |
| GPU, OpenGL through virgl | the guest sees `virgl (Adreno (TM) 840)`, OpenGL 4.3 / ES 3.2. glmark2 (7 scenes, 1280×720, off-screen): 1111 in the guest, 2000 on the host |
| GPU, Vulkan (venus) and the native msm context | **do not work**: they map GPU memory into the guest at run time, and crosvm's Gunyah backend cannot remove a memory region (`unimplemented!()`) |
| Display in a host Wayland window | the guest's 2D console shows. A 3D (virgl) picture stays black |
| UEFI ([edk2-gunyah](https://github.com/Droid-VM/edk2-gunyah)) | boots a distribution's own GRUB and kernel, protected or not (protected needs the guest kernel option above) |
| Windows 11 on Arm | works, but is not for daily use (see below). Boots to the desktop with [Droid-VM's crosvm](https://github.com/Droid-VM/crosvm). Tested with 8 GB and 6 cores. With 8 cores a vCPU run returns `EBUSY` and crosvm exits |

### Windows 11 on Arm

![Windows 11 on Arm in a Gunyah VM on the tablet, below the host's status bar: Task Manager lists six "Gunyah vCPU" processors and 8 GB of memory](images/tablet-windows11.jpg)

It runs, but we do not recommend it for daily use:

- **CPU.** The VM itself costs almost nothing: crosvm running an idle Debian VM with 8 GB and 6 cores used 0.1%
  of one core. Windows is rarely idle, though. A few minutes after boot, mostly Defender and Windows Update kept
  the guest at 22-35% of its six cores, about two of the tablet's eight cores (23-25% of the whole system, two
  60 s measurements). At other moments the guest drops to 1%, as in the photo.
- **Memory.** All of the VM's memory is shared with the guest and pinned when it starts (patch 0239): an
  8 GB VM takes 8 GB of the tablet's RAM until it stops, even when Windows uses only 2.6 GB of it, as in the photo.
- **Screen and input.** The screen is a framebuffer polled 10 times a second, so the Windows pointer trails the
  tablet's pointer. Touch did not reach Windows through the VNC viewer, and there is no GPU acceleration: Windows
  on Arm has no 3D driver for virtio-gpu.

Upstream crosvm has no screen that Windows can drive. [Droid-VM's crosvm fork](https://github.com/Droid-VM/crosvm)
(tested at `849e05f`) adds a simple framebuffer served over VNC; a VNC viewer on the tablet (for example
`wlvncc 127.0.0.1 5900`) shows it with keyboard and mouse input. The fork is built for Android and does not build
elsewhere as is. In outline, we built it with `--features gunyah,vnc,libaaudio_stub` (the stub stands in for
Android's audio library) and these changes: `third_party/minijail` taken from upstream crosvm, a zero-filled placeholder for
`hypervisor/src/gunyah/shim.bin`, `rand::rng()` replaced by `rand::thread_rng()` (rand 0.8), the VNC bridge
(`gpu_display/src/vnc_server_bridge.c` and `vnc_h264_rfb.c`) compiled from `gpu_display/build.rs` with
libvncserver linked, the guest device tree's `rm-rpc` node (used by the fork's shim only) left out, and
`no-timer-wakeups` set on its `vcpus` node, as upstream crosvm does.

What the fork needs on this tablet:

- `GUNYAH_LOWMEM_FENCE=0` in crosvm's environment. Otherwise the fork reserves guest memory at `0x40000000`, and
  the resource manager refuses to start the VM.
- [edk2-gunyah](https://github.com/Droid-VM/edk2-gunyah) built with `-D PCI_CAM_MODE=FALSE`, because the fork
  declares an ECAM PCI host (`edk2-gunyah-ecam.fd` in the command below). The default build finds no boot device.
- A DHCP server on the tap device (for example dnsmasq). crosvm needs `mac=` with `host-ip=`, but the fork
  applies it to the host side of the tap, so the guest's address cannot be pinned by MAC.
- In Windows: the virtio storage, network and input drivers (virtio-win), and Modern Standby off
  (DWORD `PlatformAoAcOverride` = 0 in `HKLM\SYSTEM\CurrentControlSet\Control\Power`), or the screen goes black
  once Windows idles.

Windows from an installed disk image, with 8 GB and 6 cores (as root; `crosvm` here is the fork's binary, and
`edk2-gunyah-ecam.fd` the edk2 build described above):

    GUNYAH_LOWMEM_FENCE=0 crosvm run --disable-sandbox --no-balloon --hypervisor gunyah --mem 8192 --cpus 6 \
        --block windows.raw \
        --net host-ip=192.168.250.1,netmask=255.255.255.0,mac=52:54:00:12:34:56 \
        --simplefb width=1280,height=720,poll-hz=10 \
        --vnc-server host=127.0.0.1,port=5900,screen=simplefb \
        edk2-gunyah-ecam.fd

To install, start with an empty `windows.raw` (`truncate -s 64G windows.raw`) and run the command above with
`--block installer.raw,ro=true` added after it. `installer.raw` is a FAT32 disk image we made holding the files of
the Windows ISO (`install.wim` split into `.swm` files by `wimlib-imagex split`, as FAT32 holds files only up to
4 GB) and the virtio-win drivers. Windows Setup would not use the storage driver even after `drvload` loaded it, so
we did not run Setup. Instead we added `\Windows\System32\winpeshl.ini` to image 2 of `sources/boot.wim` (with
`wimlib-imagex update`); it starts a script that loads the driver with `drvload`, partitions `windows.raw` with
`diskpart`, applies the image with `dism /Apply-Image` (for a split image:
`/ImageFile:…\install.swm /SWMFile:…\install*.swm`), adds the drivers with `dism /Add-Driver` and makes the disk
bootable with `bcdboot`.

## Why not KVM

On arm64, Linux runs VMs with KVM, which needs Linux to start at EL2, the CPU's hypervisor level. On this tablet
Gunyah holds EL2 and Linux starts at EL1 (`CPU: All CPU(s) started at EL1` in the kernel log). Our release
kernels leave KVM out; a kernel built with it only prints `kvm [1]: HYP mode not available`. Two ways around this
have come up upstream:

- **KVM on top of Gunyah.** A 2025 RFC from Linaro
  ([Running Qualcomm's Gunyah Guests via KVM in EL1](https://lore.kernel.org/r/20250424141341.841734-1-karim.manaouil@linaro.org))
  would have let `/dev/kvm` start Gunyah VMs. The KVM/arm64 maintainers turned it down. Oliver Upton said another
  hypervisor should have its own kernel driver, as Microsoft's (`mshv`) does in mainline, and Marc Zyngier wrote
  that "KVM is not a generic interface for random third party hypervisors" and that KVM on Qualcomm hardware needs
  Linux booted at EL2. Qualcomm replied that it would instead revive its own driver
  ([v17](https://lore.kernel.org/r/20240222-gunyah-v17-0-1e9da6763d38@quicinc.com), 2024) once the guest_memfd work
  it was waiting for was merged; as of December 2026 it has not been posted again.
- **Leaving Gunyah at boot.** On Qualcomm's IoT boards (the Dragonwing line) the firmware can be asked to stop
  Gunyah and hand EL2 to the next stage. A U-Boot series applied to U-Boot's Snapdragon tree in October 2026
  ([mach-snapdragon: Add early EL2 hypervisor switch support](https://lore.kernel.org/r/20261013110525.2465737-1-aswin.murugan@oss.qualcomm.com))
  does this on the QCS9100, so what it boots can run at EL2. This tablet is not a Dragonwing board. In a test
  kernel we made the same call at the kernel's entry point: SMC `0x02000121` with U-Boot's arguments, then its
  64-bit form `0x42000121`. The firmware reports the call as available (`QCOM_SCM_INFO_IS_CALL_AVAIL`), but both
  calls return an error (`0xffffffff80000001`) and Linux stays at EL1.

So on this tablet, VMs from Linux use the Android common kernel's Gunyah driver (patches 0237-0239).

## The watchdog

Gunyah also gives Linux a watchdog. The usual Qualcomm watchdog (`watchdog@17600000`) is emulated by Gunyah here:
Linux can pet it, but enabling it does nothing, so a hung kernel stayed hung. Kernel patch 0236 disables that node
so that the kernel registers Gunyah's own watchdog (`CONFIG_GUNYAH_WATCHDOG`), and systemd pets it
(`RuntimeWatchdogSec=30s`). When the system freezes, the watchdog bites after about 45 s (measured) and the firmware
goes to its crash-dump mode (USB `05c6:900e`, black screen). Hold power + volume down to restart. The watchdog
pauses in suspend.
