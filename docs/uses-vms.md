# Virtual machines (Gunyah)

A virtual machine (VM) is a second computer inside the tablet: its own kernel, its own system, its own share of
memory and cores, started and stopped like an app. On this chip that comes from **Gunyah**, Qualcomm's hypervisor.
The firmware starts Gunyah first, and Android or Linux run on top of it as its first VM. Gunyah can start more.

This is not the KVM that a Linux PC uses (`/dev/kvm` never appears here, because Gunyah keeps the level that KVM
needs). The VM tool is [crosvm](https://crosvm.dev/), the one Android and ChromeOS use, talking to Gunyah directly.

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
- **Windows 11 on Arm** in a VM: not tried yet.

## Where it stands

| From | State |
|---|---|
| **Android** (rooted) | works with Android's own crosvm, nothing to install. A Linux guest boots as a protected VM |
| **Linux** | **experimental, not in the release kernel yet.** The host driver comes from Android's kernel. With it, Debian guests, protected guests, OpenGL in the guest and UEFI guests work |

## VMs from Android

With root (KernelSU), Android's crosvm (`/apex/com.android.virt/bin/crosvm`) starts a Linux guest as a protected VM
without guest firmware (`--protected-vm-without-firmware`), with SELinux left enforcing. Tested with up to 4 cores
and 2 GB. Android's own route (`vm run --protected`) starts the device's signed guest firmware (pvmfw), which refuses
a guest kernel that is not signed for it.

## VMs from Linux (experimental)

The Gunyah host driver is not in mainline Linux (the upstream series stopped in 2024). We carry the Android common
kernel's driver on our kernel, starting from the backport in
[ubuntu-galaxy-tab-s9-ultra](https://github.com/agcarbajo/ubuntu-galaxy-tab-s9-ultra) (Galaxy Tab S9 Ultra), and
run upstream crosvm built with `--features gunyah`. The results come from test
builds:

| Guest | Result |
|---|---|
| Debian 13 cloud image, virtio disk and network (NAT) | boots to SSH in about 4 s. CPU about 0.9× the host, memory bandwidth the same, disk writes about a third (one virtio queue). Up to 8 GB and 8 cores |
| Protected VM (memory lent, not shared) | boots Debian. When the host touches guest memory it gets `SIGBUS`. The guest kernel needs `CONFIG_DMA_RESTRICTED_POOL=y`, and crosvm needs `--no-balloon` |
| GPU, OpenGL through virgl | the guest sees `virgl (Adreno (TM) 840)`, OpenGL 4.3 / ES 3.2. glmark2 (7 scenes, 1280×720, off-screen): 952 in the guest, 2000 on the host |
| GPU, Vulkan (venus) and the native msm context | **do not work**: they map GPU memory into the guest at run time, which this driver cannot do |
| Display in a host Wayland window | the guest's 2D console shows. A 3D (virgl) picture stays black |
| UEFI ([edk2-gunyah](https://github.com/Droid-VM/edk2-gunyah)) | boots a distribution's own GRUB and kernel, protected or not (protected needs the guest kernel option above) |
| Windows 11 on Arm | not tried yet |

## The watchdog

Gunyah also gives Linux a watchdog. The usual Qualcomm watchdog (`watchdog@17600000`) is emulated by Gunyah here:
Linux can pet it, but enabling it does nothing, so a hung kernel stayed hung. Kernel patch 0236 disables that node
so that the kernel registers Gunyah's own watchdog (`CONFIG_GUNYAH_WATCHDOG`), and systemd pets it
(`RuntimeWatchdogSec=30s`). When the system freezes, the watchdog bites after about 45 s (measured) and the firmware
goes to its crash-dump mode (USB `05c6:900e`, black screen). Hold power + volume down to restart. The watchdog
pauses in suspend.
