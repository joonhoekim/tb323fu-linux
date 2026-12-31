# USB networking

Use a USB cable to open an SSH session or copy files between the tablet and a [Linux PC](#linux-pc)
or a [Mac](#macos). The direct link works without Wi-Fi and does not share the computer's internet connection.

## Before you connect

Boot Linux on the tablet, keep it awake and connect a data cable to the bottom USB-C port.
With [`DEV_ACCESS=1`](install-manual.md#5-put-a-root-filesystem-on-it) (off by default), the root filesystem
builders configure the tablet's USB NCM interface (`usb0`) as `192.168.7.2/24` and enable root login over SSH
with an authorized key. This option also opens a root shell on the USB serial port. Leave it off for everyday use.

The computer can detect the USB device even if the tablet has no USB address. Check that `usb0` has the address
above and that your SSH public key is installed on the tablet. The tablet does not serve DHCP. Before assigning
`192.168.7.1/24` to the computer, check that no other network uses the same subnet.

## Linux PC

Run these checks on the PC.

**No new interface.** Compare `ip -br link` before and after plugging in the cable. Look for the gadget with
`lsusb -d 1d6b:0104`. If it is missing, try a data cable on the bottom USB-C port and see
[Known problems](distros.md#known-problems). If it is present, `lsusb -t` should show `Driver=cdc_ncm` for the
network function. If only the serial port appears, check that the PC's kernel has CDC NCM support.

**No IPv4 address.** Check `ip -br -4 address` and `ip -4 route`. The tablet does not serve DHCP, so an automatic
wired connection on the PC can time out. If the USB interface lacks `192.168.7.1/24` and no other network uses
`192.168.7.0/24`, use a manual address with no gateway. On a PC with NetworkManager, look for an existing profile
with `nmcli connection show`. If you need a new one, replace `enp0s20u1` with the name from `ip -br link`:

```sh
iface=enp0s20u1
nmcli connection add type ethernet ifname "$iface" con-name tb323fu-usb autoconnect no \
    ipv4.method manual ipv4.addresses 192.168.7.1/24 ipv4.never-default yes \
    ipv6.method link-local ipv6.never-default yes
nmcli connection up tb323fu-usb
```

**Wrong route.** `ip -4 route get 192.168.7.2` should show the USB interface after `dev` and `src 192.168.7.1`.
`ip -4 route show default` should still show your usual route. If the lookup picks Wi-Fi or a VPN, check for
overlapping subnets or use the tablet's Wi-Fi address instead (`TB323FU_HOST` for the tools).

**Check the link.** Once the route is right, try `ping -c 3 192.168.7.2`. With your SSH key installed on the tablet,
`ssh root@192.168.7.2 'echo "$SSH_CONNECTION"'` should print `192.168.7.1` and `192.168.7.2` as the first and third
fields. If SSH reports `Permission denied`, check the login and key, not the route. If neither test gets a reply,
check that `usb0` has `192.168.7.2/24` on the tablet.

The example profile does not connect automatically. Run `nmcli connection up tb323fu-usb` again after reconnecting,
or `nmcli connection delete tb323fu-usb` to remove the profile you added.

## macOS

Run these commands in Terminal on the Mac, outside Lima. macOS recognized the USB NCM interface without an extra driver.
Run `networksetup -listallhardwareports` and find the `Device` line under `Hardware Port: TB323FU mainline`.
Replace `en8` below with that device name.

```sh
dev=en8
ifconfig "$dev"
```

The tablet does not serve DHCP, so the Mac may show only a self-assigned IPv4 address beginning with
`169.254.`. If the interface lacks `192.168.7.1`, add a temporary address.

```sh
sudo ifconfig "$dev" alias 192.168.7.1 255.255.255.0
```

Check that the route uses the device you found above. With your SSH public key installed on the tablet,
the first and third fields of the SSH output should be `192.168.7.1` and `192.168.7.2`.

```sh
route -n get 192.168.7.2 | grep interface
ping -c 3 192.168.7.2
ssh root@192.168.7.2 'echo "$SSH_CONNECTION"'
```

If you added the temporary address above, remove it **after** finishing any [file transfers](#copy-files).

```sh
sudo ifconfig "$dev" -alias 192.168.7.1
```

## Copy files

To copy a file to your Linux PC or Mac, replace the example path with a file on the tablet. Both systems need `rsync`.

```sh
rsync -avP root@192.168.7.2:/path/to/archive.tar ./
```

In one transfer over rsync and SSH, two archives totaling 31.18 GB took about 70 seconds to reach a Mac.
The estimated average of **445 MB/s (3.56 Gbit/s)** comes from file metadata timestamps on the Mac.
Cable, storage and CPU speed can all affect throughput.
