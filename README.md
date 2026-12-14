# Kali Linux on the LG Nexus 5X (mainline 6.12)

A mainline Linux 6.12 kernel and boot setup that turns the LG Nexus 5X
(`bullhead`, Qualcomm MSM8992 / Snapdragon 808) into a native arm64 Kali
machine. Kali Rolling runs from a USB stick, USB SSD or SD card in a USB
reader, with Phosh on the phone's own panel, the wireless and USB attack
tools, BadUSB and Waydroid. Android 8.1 stays installed in internal storage.

A volume-key boot menu in the `recovery` partition chooses between Kali,
Android and recovery tools. Nothing in the normal path is flashed: `fastboot
boot` loads the kernel into RAM and a reboot returns to whatever was installed.

> **This is an experiment.** The kernel patches, device tree and documentation
> were developed by testing on one phone. They boot on that unit, but they have
> not been reviewed by anyone who maintains these drivers. Treat the repository
> as working notes, not as a supported product. Use it at your own risk.
>
> **Data loss:** the normal `fastboot boot` path writes nothing. The optional
> internal Kali install described in [KALI.md](KALI.md) **erases Android user
> data**, and `scripts/restore-android.sh` wipes it as part of a factory
> restore. Back up first.

Tested hardware: Nexus 5X `rev_1.0` (LGH791), bootloader `BHZ32c`, Android
8.1.0 `OPM7.181205.001`, 2 GB RAM. `rev_1.01` boards use the `-101` images.

## Screenshots

### Kali on the phone

| Phosh app grid | `fastfetch` |
|:---:|:---:|
| <img src="screenshots/kali-apps.png" width="280"> | <img src="screenshots/kali-fastfetch.png" width="280"> |

| System monitor: CPU, memory, network, disk | Wireshark capture interfaces |
|:---:|:---:|
| <img src="screenshots/kali-system-monitor.png" width="280"> | <img src="screenshots/kali-wireshark.png" width="280"> |

### Kernel and hardware bring-up

| Console on the panel | Kernel status screen |
|:---:|:---:|
| <img src="screenshots/shell.png" width="280"> | <img src="screenshots/status.png" width="280"> |

| CPU information | All six cores in `top` |
|:---:|:---:|
| <img src="screenshots/cpuinfo.png" width="280"> | <img src="screenshots/top.png" width="280"> |

The console screenshots are read from the phone's framebuffer; the Kali
screenshots are from Phosh running on the device. The status trace is a
harmless backlight-driver warning.

## What works

| Area | Status | Notes |
|---|---|---|
| Boot with `fastboot boot` | ✅ | Android boot image, under LK's ~29.5 MiB load window |
| All six CPU cores | ✅ | 4× Cortex-A53 384–1440 MHz, 2× Cortex-A57 384–1824 MHz, `schedutil`; the A57s join late and run without Spectre-v2 mitigations |
| CPU frequency scaling | ✅ | Mainline `cpufreq-dt` with a small MSM8992 cluster-clock driver; stock speed-bin tables |
| CPU voltages | ✅ | Open-loop CPR from the phone's own fuses; no closed-loop trimming |
| Display | ✅ | MDP5 1.10 + DSI + 20 nm PHY, JD35695B 1080×1920 command-mode panel, framebuffer console |
| Backlight | ✅ | PMI8994 WLED through mainline `qcom-wled` |
| Touchscreen | ✅ | Synaptics S3320 over mainline `rmi4`, 10-finger multitouch |
| GPU | ⚠️ | Adreno 418 via mainline `drm/msm` + patched Mesa/freedreno, OpenGL ES 3.1, capped at 300 MHz; no IOMMU |
| Wi-Fi | ✅ | Internal QCA6174 over PCIe with mainline `ath10k`, 2.4/5 GHz, WPA2, DHCP |
| USB network | ✅ | ConfigFS NCM gadget; `telnet 172.16.42.1` from the PC |
| USB host | ✅ | Keyboard, mouse and Wi-Fi adapters through a USB-C OTG adapter (FUSB301 + PMI8994 OTG boost) |
| Temperature sensors | ✅ | 13 TSENS zones, calibrated from factory fuses |
| Thermal throttling | ✅ | Mainline thermal core with cpufreq and GPU devfreq cooling |
| Reboot to bootloader | ✅ | No button combo needed; `reboot-to bootloader` |
| eMMC / pstore | ✅ | Read-only; only the `vendor` partition is mounted, for Wi-Fi calibration |
| Kali userspace | ✅ | Kali Rolling on USB/SD, Phosh, wireless tools, BadUSB, Waydroid |
| Android apps | ⚠️ | Waydroid (Android 11 container), not the stock Android system |
| Bluetooth | ❌ | No driver |
| Modem, calls, SMS, LTE | ❌ | Vendor RIL stack is 3.10-only |
| Audio | ❌ | No ASoC/WCD9330 driver |
| Camera | ❌ | No driver |
| Sensors (accelerometer, etc.) | ❌ | No driver |
| Battery gauge | ✅ | Read-only PMI8994 fuel gauge (patch 0027); reports charge level and battery status |
| Charging indicator | ⚠️ | The phone charges, but there is no charger/USB power-supply driver, so Phosh shows no charging mark |
| Clock / time | ✅ | `systemd-timesyncd` sets it once the network is up; `fake-hwclock` restores the last known time across reboots, so date and time are normally correct |
| RTC hardware | ❌ | No RTC driver; early boot or completely offline time can be wrong |
| IOMMU | ❌ | Display and GPU use a contiguous carveout instead |

Known intermittent issue: on roughly one boot in six the RPM/SMD firmware does
not answer. The panel then stays on the bootloader's Google logo and CPU
frequency scaling is off, although telnet still works. Reboot, or boot the
matching `-keep` image, which leaves the panel state the bootloader set up.

## Requirements

- LG Nexus 5X (`bullhead`), bootloader unlocked.
- A Linux PC with `adb` and `fastboot`.
- A USB-C data cable.
- A USB stick/SSD, or an SD card in a USB-C reader, for the Kali root — or a
  raw Kali image on the PC for the NBD boot described below.
- A USB-C OTG adapter. A powered USB-C hub is recommended so the Kali medium
  and an external Wi-Fi adapter (or keyboard) can be connected at the same
  time. The phone has **no microSD slot** and only one USB-C port.

Check the board revision before choosing images:

```sh
adb reboot bootloader
fastboot getvar version-hardware   # rev_1.0 -> rev-10, rev_1.01 -> rev-101
```

## 1. Build the kernel and Kali boot images

Packages for a Debian-based build host:

```sh
sudo apt install build-essential gcc-aarch64-linux-gnu bc flex bison \
    libssl-dev python3 qemu-system-arm
```

Build everything:

```sh
./scripts/fetch-sources.sh        # Linux 6.12.112 and BusyBox 1.36.1
./scripts/build-kernel.sh         # applies patches/ and builds the kernel
./scripts/build-busybox.sh
./scripts/build-initramfs.sh
./scripts/build-kali-bootimg.sh   # Kali images for USB/SD, NBD and the dual-boot menu
```

Kali boot images:

| File | Purpose |
|---|---|
| `out/boot-kali-rev-10.img` | Kali from USB/SD, rev_1.0 |
| `out/boot-kali-rev-10-keep.img` | Same, but keeps the bootloader's panel state |
| `out/boot-kali-rev-10-nbd.img` | Kali root filesystem served by the PC over USB |
| `out/boot-kali-rev-10-dualboot-keep.img` | Menu for the `recovery` partition |
| `out/boot-kali-rev-101-*.img` | The same set for rev_1.01 boards |

The kernel must stay below LK's load window
(`0x80000..0x1e00000`, about 29.5 MiB). `build-kernel.sh` prints the size and
warns when it gets too close.

To try the same kernel in QEMU first:

```sh
./scripts/run-qemu.sh
```

## 2. Boot Kali from USB or SD card

Kali gets its own arm64 root filesystem on removable media. Android and its
partitions are not touched. Full details, including the hand-off logic and
recovery notes, are in [KALI.md](KALI.md).

### Write the medium

Host packages:

```sh
# Debian-based distributions
sudo apt install debootstrap qemu-user-static binfmt-support parted

# Arch
sudo pacman -S --needed debootstrap qemu-user-static-binfmt
```

Write to a whole block device, never to a partition:

```sh
sudo ./scripts/make-kali-usb.sh /dev/sdX
```

Or build an image file instead of touching a stick:

```sh
sudo ./scripts/make-kali-usb.sh --image out/kali.img --size 12G
```

The script creates one GPT partition labelled `KALI_ROOT`, debootstraps Kali
Rolling arm64, installs the kernel modules and the QCA6174/Adreno firmware, and
creates a `kali` user (`kali` / `kali`; `root` / `kali`). It refuses to write
to the host's root or home disk and asks for confirmation.

### Boot it

The PC cable has to be swapped for the storage medium after the image starts,
because the phone has one USB-C port:

```sh
fastboot boot out/boot-kali-rev-10-keep.img
```

When `fastboot` prints `Booting OKAY`, unplug the PC and connect the USB-C OTG
adapter with the Kali stick, SD reader or USB disk. The initramfs waits up to
five minutes for a `KALI_ROOT` filesystem and shows the countdown on screen.

If no `KALI_ROOT` medium is found, the initramfs falls back to the BusyBox
console and the USB network, so the kernel can still be checked with
`telnet 172.16.42.1`.

### First login

With a powered hub, log in on the phone's console as `kali` / `kali`.

Without a hub, prepare Wi-Fi before booting. Mount the Kali partition on the PC
and create `/KALI_WIFI`:

```sh
sudo mount /dev/sdX1 /mnt
sudo tee /mnt/KALI_WIFI >/dev/null <<'EOF'
KALI_SSID="YourNetwork"
KALI_PSK="YourPassword"
EOF
sudo umount /mnt
```

On first boot `kali-firstboot.service` joins that network, starts SSH and
prints `ssh kali@<ip>` on the phone's screen. The default password is `kali`
(change it). `sudo` uses the same password.

Useful commands:

```sh
sudo nmtui                                   # normal Wi-Fi setup
sudo apt update
sudo systemctl status kali-firstboot
```

Phosh 0.59 starts automatically on `tty1`; there is no lock screen. The Kali
system runs the same kernel as the console system, so the wireless tools and
USB gadgets work natively.

### Prebuilt Kali image

A prebuilt Kali Rolling image can be published on the Releases page. It is a
bare ext4 filesystem labelled `KALI_ROOT` with Kali 2026.4, Phosh, the
wireless/USB tools, the kernel modules and the QCA6174/Adreno firmware.

Do not trust an image that was booted on a phone unless it has been audited.
It will contain NetworkManager state, a machine-id, journals and possibly a
Wi-Fi key:

```sh
./scripts/check-release-secrets.sh out/kali-bullhead.img
```

Write a published image with:

```sh
cat kali-rootfs.img.zst.part* | zstd -dc |
  sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

See [PUBLISHING.md](PUBLISHING.md) for the release and secret-audit procedure.

### Boot Kali from the PC over USB (NBD)

Instead of a stick, the Kali root filesystem can stay on the PC and be served
to the phone over the same USB cable. The phone boots a small initramfs, brings
up its USB network gadget and mounts the PC's image as `/dev/nbd0`. Nothing on
the phone's storage is used, and the cable never has to be swapped for an OTG
adapter: the phone and the PC stay connected.

This needs a bare ext4 Kali image on the PC (the filesystem itself, not a
partitioned disk image):

```sh
sudo ./scripts/make-kali-usb.sh --image out/kali.img --size 12G
```

Install `qemu-nbd` on the PC and start the server:

```sh
sudo apt install qemu-utils        # Debian-based distributions
./tools/kali/nbd-root.sh out/kali.img
```

Without an argument the script serves `out/kali-bullhead.img`. It exports the
image as `kali` on `172.16.42.2:10809`, listens only on the phone's USB
network, and waits for the phone to appear. Keep it running while Kali is
running: it is the phone's root disk.

Boot the NBD image with the cable still connected:

```sh
fastboot boot out/boot-kali-rev-10-nbd.img
```

Or choose **Kali over the USB cable (NBD)** in the dual-boot menu. The phone is
`172.16.42.1` and gives the PC `172.16.42.2`; `nbd-client` mounts the export
read-write, so changes made on the phone are written back to the image.

To test an image without modifying it, add `--overlay`:

```sh
./tools/kali/nbd-root.sh out/kali.img --overlay
```

Writes then go to `out/kali-nbd-overlay.qcow2`, which is recreated on every
run.

NBD is slower than a USB stick because it runs over USB 2.0 and a userspace
server. It is still useful when no medium is at hand, or when debugging a new
rootfs: if the root disk disappears, the phone is left with a dead root
filesystem, so keep the PC connected and the script running.

## 3. Dual boot with Android

Layout:

```text
boot partition      Android 8.1 (normal power-on)
recovery partition  this project's kernel + initramfs + volume-key menu
Kali root           USB stick / USB SSD / SD card labelled KALI_ROOT
```

Android must stay in `boot`. LK always starts `boot` on a normal power-on, and
it starts `recovery` in recovery mode, where even the stock Android image
hangs. A "menu in boot, Android in recovery" layout was tested and rejected.

Install the menu while Android is running:

```sh
./scripts/install-dualboot.sh --keep --patch-boot
```

- `--keep` uses the panel-preserving image.
- `--patch-boot` removes Android's `flash_recovery` service from the boot
  ramdisk. Without it, Android restores the stock recovery on every boot and
  the menu disappears after the next normal boot. This needs
  `out/android-images/boot.img`; extract it from the factory package, or run
  `./scripts/restore-android.sh`, which prepares a patched boot image itself.
- Add `--rev 101` for `rev_1.01` boards.
- Use `--boot` instead to try the menu once with `fastboot boot` and no
  flashing.

Open the menu with `adb reboot recovery`, or power off and hold
**Power + Volume Down → Recovery**. Move with Volume up/down and select with
Power. After 12 seconds it boots the first entry (Kali from USB/SD).

Menu entries:

| Entry | Action |
|---|---|
| Kali from USB / SD | Scans `/dev/sd*` for `LABEL=KALI_ROOT` |
| Kali from internal storage | Scans `/dev/mmcblk*` for a flashed root filesystem |
| Kali over the USB cable (NBD) | Root filesystem served by the PC |
| Boot Android | Normal reset into Android |
| Recovery tools (TWRP) | Swaps `/cache/twrp.img` into `recovery` and boots it |
| Fastboot / bootloader | Reboots to LK fastboot |
| Power off | Shuts down |

### TWRP on demand

TWRP and the menu cannot share the 32 MiB recovery partition, so TWRP is kept
in `/cache` and swapped in only when needed:

```sh
./scripts/stage-twrp.sh
```

Then choose **Recovery tools (TWRP)** in the menu. TWRP keeps its normal
features (backup, install, file manager, terminal, ADB, MTP). To return to the
menu, install `/cache/menu.img` to the recovery partition from TWRP, or run:

```sh
adb shell dd if=/cache/menu.img of=/dev/block/bootdevice/by-name/recovery
adb reboot recovery
```

### Restore Android

A factory restore brings Android back and reinstalls the menu:

```sh
./scripts/restore-android.sh
```

It downloads the 8.1.0 factory image (about 1 GB), runs `fastboot -w update`
(which wipes `userdata`, including an internal Kali install), flashes the
patched Android boot image and puts the menu in `recovery`. Use
`--keep-userdata` to avoid the wipe, and `--factory FILE.zip` for an offline
copy.

## 4. Android apps with Waydroid

Android 8.1 itself cannot run on a kernel newer than 3.10 on this phone. The
closed vendor HALs (KGSL, camera, modem/RIL, `ion`) are compiled against the
3.10 ABI, and no 4.x/5.x/6.x port exists for MSM8992. The generic interfaces
that Waydroid needs are a different story.

Waydroid runs Android 11 in an LXC container on top of Kali, using the same
6.12 kernel:

```sh
sudo waydroid-setup
waydroid show-full-ui
```

`waydroid-setup` installs the package, downloads the vanilla Android 11 image
(about 1.5 GB), configures `gbm`/Mesa/freedreno graphics and enables
`waydroid-container.service`. To prepare it automatically on first boot, put
an empty file named `KALI_WAYDROID` on the Kali root filesystem.

Limits: no telephony or SMS (no RIL), no camera, software-rendered 3D through
freedreno, and 2 GB of RAM is tight. Close apps and keep zram enabled.

## 5. Wi-Fi monitor mode and injection

Use these tools only on networks you own or have written permission to test.

The internal QCA6174 can capture in monitor mode, but its stock firmware has
limited injection support. For real injection, use a supported USB adapter:

| Adapter | Driver | Monitor / injection |
|---|---|---|
| Internal QCA6174 | `ath10k_pci` | Capture; injection is firmware-limited |
| RTL8188EU/EUS (TL-WN722N v2/v3) | `8188eu` | Monitor and injection |
| RTL8192EU | `8192eu` | Monitor and injection |
| AR9271 (`ath9k_htc`) | `ath9k_htc` | Monitor and injection |

The Realtek vendor drivers are built from `drivers-wifi/` by
`scripts/build-wifi-drivers.sh` and are installed on the Kali disk at boot.
The in-tree `rtl8xxxu` driver is blacklisted because it claims the same USB
IDs, needs firmware that is not shipped, and cannot inject.

Check what the kernel sees:

```sh
sudo wifi-monitor list        # interfaces and rfkill
sudo wifi-monitor diag        # USB IDs, bound driver, firmware messages
```

Start monitor mode and verify that frames arrive:

```sh
sudo wifi-monitor start wlan0 1     # interface, channel
sudo wifi-monitor check wlan0 1     # listen for beacon frames
sudo wifi-monitor test wlan0        # aireplay-ng injection self-test
sudo wifi-monitor stop wlan0        # return the interface to NetworkManager
```

Classic workflow:

```sh
# mac80211 adapters: internal QCA6174, ath9k_htc
sudo airmon-ng start wlan0
sudo airodump-ng --band bg wlan0mon
sudo aireplay-ng --deauth 10 -a <BSSID> wlan0mon

# Realtek vendor adapters keep their primary interface name
sudo airmon-ng start wlan1 1
sudo airodump-ng --band bg wlan1
```

The two driver families behave differently, and `wifi-monitor` handles both:
for mac80211 it releases the interface from NetworkManager/wpa_supplicant and
creates a monitor vif if needed; for the Realtek vendor drivers it switches
the primary interface, because their `<iface>mon` vif does not receive.

A channel must be set **after** the interface is up, otherwise the radio is
not tuned and scanners appear to find nothing.

`wifite` works in two ways:

```sh
sudo wifite                 # lets wifite enable monitor mode itself

sudo wifi-monitor start wlan1 1
sudo wifite -i wlan1        # Realtek: already in monitor mode

sudo airmon-ng start wlan0
sudo wifite -i wlan0mon     # mac80211: use the monitor vif
```

If Wireshark or `dumpcap` reports a permission or capability error:

```sh
sudo wifi-monitor perms
```

Do not start monitor mode over the same Wi-Fi link you are using for SSH; it
disconnects. Use the USB/telnet console or a local terminal.

## 6. BadUSB and USB gadgets

The kernel exposes ConfigFS gadget functions, so the phone can act as a
keyboard, network adapter, serial port or storage device for another computer.
The `badusb` helper runs DuckyScript payloads:

```sh
sudo badusb /usr/local/share/badusb/payloads/notepad.txt
```

Supported commands include `REM`, `DEFAULT_DELAY`, `DELAY`, `STRING`,
`STRINGLN`, `REPEAT`, the usual named keys and modifier combinations. Keep
payloads short; the target may enumerate slowly and the gadget is removed when
the script ends. Add `--keep` to leave it attached. See
`overlay/usr/local/share/badusb/payloads/README`.

Related helpers: `usb-gadget`, `usb-net`.

## 7. Releases and prebuilt images

Prebuilt boot images and their checksums are published on the repository's
**Releases** page:

| Asset | Use |
|---|---|
| `boot-kali-rev-10-dualboot-keep.img` | Menu for rev_1.0; Android in boot |
| `boot-kali-rev-101-dualboot-keep.img` | Menu for rev_1.01 |
| `boot-kali-rev-10-nbd.img` | Kali root served over the USB cable |
| `boot-kali-rev-101-nbd.img` | Same for rev_1.01 |
| `android-boot-norestore.img` | Patched Android boot image |
| `initramfs.cpio.gz` | For manual boot-image builds |
| `SHA256SUMS` | Verify every download |

```sh
sha256sum -c SHA256SUMS
```

The Kali root filesystem is large and is not stored in Git. When a clean image
is published it is compressed and split into release-sized parts:

```sh
cat kali-rootfs.img.zst.part* | zstd -dc |
  sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

See [PUBLISHING.md](PUBLISHING.md) for the full release procedure.

## Repository layout

| Path | Contents |
|---|---|
| `patches/` | 27 kernel patches applied by `scripts/prepare-kernel.sh` |
| `patches-wifi/` | Realtek out-of-tree Wi-Fi fixes |
| `patches-busybox/` | BusyBox fixes for 64-bit arm |
| `patches-mesa/` | Adreno 418 support for Mesa/freedreno |
| `dts/` | Board device tree fragments: SMP/ACC, display, thermal, cpufreq, CPR, touch, USB, Wi-Fi, GPU |
| `rootfs/` | BusyBox initramfs files, USB gadget setup and Kali hand-off scripts |
| `overlay/` | Files installed into the Kali rootfs: `wifi-monitor`, `airmon-ng`, `badusb`, Waydroid, sudoers |
| `drivers-wifi/` | Vendored RTL8188EU and RTL8192EU driver sources |
| `scripts/` | Fetch, build, image, dual-boot, Kali and release helpers |
| `tools/` | Kali/NBD, CPR, touchtest, framebuffer and demo helpers |
| `screenshots/` | Images used in this README |
| `.github/` | Bug-report issue template |
| `KALI.md` | Detailed Kali, dual-boot, TWRP, wireless and Waydroid guide |
| `PUBLISHING.md` | What is published, secret audit, release procedure |

## Troubleshooting

**Panel stays black or on the Google logo.** Boot the matching `-keep` image.
If it still happens, it is the intermittent RPM/SMD failure: hold Power for
ten seconds and try again.

**No wireless interface after plugging in a USB adapter.** The device may be
enumerated without a driver, or `rtl8xxxu` may have claimed it:

```sh
lsusb -t
sudo modprobe -r rtl8xxxu
sudo modprobe 8188eu     # or 8192eu
ip -br link
sudo wifi-monitor diag
```

**`airodump-ng` or `wifite` finds no networks.** Set the channel after the
interface is up and confirm frames arrive:

```sh
sudo wifi-monitor start wlan0 1
sudo wifi-monitor check wlan0 1
```

**`sudo: wifi-monitor: command not found`.** Debian's `sudo` resets `PATH`.
Install `/etc/sudoers.d/90-local-path`, or add a link:

```sh
sudo ln -sf /usr/local/bin/wifi-monitor /usr/local/sbin/wifi-monitor
```

**`apt` complains about dates in 1970.** The clock has not synced yet. Wait for
`systemd-timesyncd` after the network connects, or set the time manually.
`fake-hwclock` normally restores the last known time at boot.

**The menu disappears after booting Android.** Android's `flash_recovery`
service restored the stock recovery. Reinstall with `--patch-boot`.

**Waydroid is slow or the phone runs out of memory.** It has 2 GB of RAM.
Close apps before starting the container and keep zram enabled.

## Credits and license

This project builds on the Linux kernel, BusyBox, Kali Linux, Mesa, Waydroid
and the wider arm64 mainline community. Some MSM8994 patches were adapted from
the `oneplus2-mainline` work (GPL-2.0); every value was checked against the
Nexus 5X's own 3.10 kernel source.

The project is licensed under **GPL-2.0-only**; see [LICENSE](LICENSE). Kernel
patches keep their GPL-2.0 license. The vendored Realtek drivers are GPL-2.0;
see `drivers-wifi/README`.

This is an independent hobby project and is not affiliated with or endorsed by
LG, Google, Qualcomm or any of the upstream projects listed above.
