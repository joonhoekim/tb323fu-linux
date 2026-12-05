# Virtual machines (Gunyah)

On this chip (SM8850), Linux and Android do not own the CPU: they run as a virtual machine on top of **Gunyah**,
Qualcomm's hypervisor, which the firmware starts before them. That is why `/dev/kvm` never appears (the kernel does not
run at EL2). Gunyah itself can start more virtual machines, though, and it has a watchdog.

| What | State | Where |
|---|---|---|
| Gunyah's watchdog | works: a hung system no longer hangs forever | kernel patch 0236 |
| VMs from Android (rooted) | works: Android's own crosvm boots a Linux guest | below |
| VMs from Linux | **experimental, not in the release kernel**: Debian guests, protected guests, GPU (OpenGL) and UEFI guests work | below |

## The watchdog

The usual Qualcomm watchdog (`watchdog@17600000`) is emulated by Gunyah here: Linux can pet it, but enabling it does
nothing, so a hung kernel was never reset. Patch 0236 disables that node so that the kernel registers Gunyah's own
watchdog (`CONFIG_GUNYAH_WATCHDOG`). systemd pets it (`RuntimeWatchdogSec=30s`). When the system freezes, the watchdog
bites after about 45 s (measured) and the firmware goes to its crash-dump mode (USB `05c6:900e`, black screen).
Hold power + volume down to restart. The watchdog pauses in suspend.

## Virtual machines from Android

With root (KernelSU), Android's crosvm (`/apex/com.android.virt/bin/crosvm`) starts a Linux guest as a protected VM
without guest firmware (`--protected-vm-without-firmware`), with SELinux left enforcing. The guest's memory is lent
to it, not shared (the mechanism that keeps the host out; measured from Linux, below). Tested with up to 4 vCPUs and
2 GB. Android's own route (`vm run --protected`) starts the device's signed guest firmware (pvmfw), which refuses a
guest kernel that is not signed for it.

## Virtual machines from Linux (experimental)

The Gunyah host driver is not in mainline Linux (the upstream series stopped in 2024). We carry the Android common
kernel's driver on our kernel and run upstream crosvm built with `--features gunyah`. This is **not in the release
kernel yet**. The results below come from test builds:

| Guest | Result |
|---|---|
| Debian 13 cloud image, virtio disk and network (NAT) | boots to SSH in about 4 s. CPU about 0.9× the host, memory bandwidth the same, disk writes about a third (one virtio queue). Up to 8 GB and 8 vCPUs |
| Protected VM (memory lent, not shared) | boots Debian. When the host touches guest memory it gets `SIGBUS`, so guest memory stays private even from the host, which KVM does not offer. The guest kernel needs `CONFIG_DMA_RESTRICTED_POOL=y`, and crosvm needs `--no-balloon` |
| GPU, OpenGL through virgl | the guest sees `virgl (Adreno (TM) 840)`, OpenGL 4.3 / ES 3.2. glmark2 (7 scenes, 1280×720, off-screen): 952 in the guest, 2000 on the host |
| GPU, Vulkan (venus) and the native msm context | **do not work**: they map GPU memory into the guest at run time, which this driver cannot do |
| Display in a host Wayland window | the guest's 2D console shows. A 3D (virgl) scanout stays black |
| UEFI ([edk2-gunyah](https://github.com/Droid-VM/edk2-gunyah)) | boots a distribution's own GRUB and kernel, protected or not (protected needs the guest kernel option above) |
| Windows 11 on Arm | not tried yet |

What this is good for: a full Linux userland of another distribution next to yours, testing kernels without
rebooting the tablet (a guest boots in about 3 s), and keeping something away from the host in a protected VM.
