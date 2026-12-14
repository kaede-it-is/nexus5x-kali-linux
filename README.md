# Mainline Linux 6.12 on the LG Nexus 5X

A clean, upstream-based Linux 6.12 kernel and boot setup for the LG Nexus 5X
(`bullhead`, Qualcomm MSM8992 / Snapdragon 808), with three things it can run
on top of it:

- a small BusyBox system that boots to a console on the phone's own screen;
- Ubuntu 26.04.1 LTS, either in RAM or as a full desktop whose disk lives on
  the PC and is served over the USB cable;
- a native Kali Rolling arm64 system on a USB stick or SD card, with Phosh,
  the wireless/NetHunter tools, BadUSB and Waydroid, while Android 8.1 stays
  installed in internal storage.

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

| Kali (Phosh) on the phone | Lomiri on the phone |
|:---:|:---:|
| <img src="screenshots/kali-phosh-home.png" width="280"> | <img src="screenshots/lomiri-demo.gif" width="300"> |

| Ubuntu desktop over USB |
|:---:|
| <img src="screenshots/vnc-desktop.png" width="720"> |

| Ubuntu 26.04 (`fastfetch`) | Status screen | BusyBox shell |
|:---:|:---:|:---:|
| <img src="screenshots/ubuntu.png" width="240"> | <img src="screenshots/status.png" width="240"> | <img src="screenshots/shell.png" width="240"> |

| `/proc/cpuinfo` | `top`, per-core | `touchtest` |
|:---:|:---:|:---:|
| <img src="screenshots/cpuinfo.png" width="240"> | <img src="screenshots/top.png" width="240"> | <img src="screenshots/touchtest.png" width="240"> |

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
| USB host | ✅ | Keyboard and mouse through a USB-C OTG adapter (FUSB301 + PMI8994 OTG boost) |
| Temperature sensors | ✅ | 13 TSENS zones, calibrated from factory fuses |
| Thermal throttling | ✅ | Mainline thermal core with cpufreq and GPU devfreq cooling |
| Reboot to bootloader | ✅ | No button combo needed; `reboot-to bootloader` |
| eMMC / pstore | ✅ | Read-only; only the `vendor` partition is mounted, for Wi-Fi calibration |
| Ubuntu userspace | ✅ | Ubuntu Base 26.04.1 in RAM, or a full XFCE/Lomiri desktop over NBD |
| Kali userspace | ✅ | Kali Rolling on USB/SD, Phosh, wireless tools, BadUSB, Waydroid |
| Android apps | ⚠️ | Waydroid (Android 11 container), not the stock Android system |
| Bluetooth | ❌ | No driver |
| Modem, calls, SMS, LTE | ❌ | Vendor RIL stack is 3.10-only |
| Audio | ❌ | No ASoC/WCD9330 driver |
| Camera | ❌ | No driver |
| Sensors (accelerometer, etc.) | ❌ | No driver |
| Battery gauge / charging control | ❌ | No fuel-gauge or charger driver |
| RTC | ❌ | Clock starts in 1970 until NTP syncs |
| IOMMU | ❌ | Display and GPU use a contiguous carveout instead |

Known intermittent issue: on roughly one boot in six the RPM/SMD firmware does
not answer. The panel then stays on the bootloader's Google logo and CPU
frequency scaling is off, although telnet still works. Reboot, or boot the
matching `-keep` image, which leaves the panel state the bootloader set up.

## Requirements

- LG Nexus 5X (`bullhead`), bootloader unlocked.
- A Linux PC with `adb` and `fastboot`.
- A USB-C data cable.
- For Kali on removable media: a USB stick/SSD, or an SD card in a USB-C
  reader, plus a USB-C OTG adapter. A powered USB-C hub is recommended so the
  storage and a Wi-Fi adapter (or keyboard) can be connected at the same time.
- The phone has **no microSD slot** and only one USB-C port.

Check the board revision before choosing images:

```sh
adb reboot bootloader
fastboot getvar version-hardware   # rev_1.0 -> rev-10, rev_1.01 -> rev-101
```

## 1. Build the kernel and boot image

Debian/Ubuntu host packages:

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
./scripts/build-bootimg.sh        # out/boot-rev-10.img, boot-rev-101.img, -keep variants
```

Outputs:

| File | Purpose |
|---|---|
| `out/boot-rev-10.img` | Ubuntu/BusyBox, rev_1.0 |
| `out/boot-rev-10-keep.img` | Same, but keeps the bootloader's panel state |
| `out/boot-rev-101.img` | Ubuntu/BusyBox, rev_1.01 |
| `out/boot-rev-101-keep.img` | Same for rev_1.01 |
| `out/boot-ubuntu-rev-*.img` | Root filesystem served from the PC over NBD |

The kernel must stay below LK's load window
(`0x80000..0x1e00000`, about 29.5 MiB). `build-kernel.sh` prints the size and
warns when it gets too close.

To try the same kernel in QEMU first:

```sh
./scripts/run-qemu.sh
```

## 2. Boot it without flashing

```sh
fastboot boot out/boot-rev-10.img
```

The phone shows a console on its panel. The USB cable also carries a network
link; from the PC:

```sh
telnet 172.16.42.1
```

`conspy 1` mirrors and types into the phone's console from that session.

If the panel stays black or frozen on the Google logo, hold Power for about
ten seconds, then boot the `-keep` image for the same board. If that still
fails, it is the RPM/SMD boot issue described above; power-cycle and retry.

## 3. Ubuntu userspace

With the phone booted from `out/boot-rev-*.img` and connected to the PC:

```sh
tools/ubuntu/ubuntu-on-phone.sh     # Ubuntu Base into RAM, SSH, clock, apt proxy
tools/ubuntu/ssh-phone.sh           # log in
tools/ubuntu/ssh-phone.sh screen    # mirror the panel
```

Ubuntu lives in a tmpfs on the phone and disappears on reboot. The PC side
keeps a small HTTP proxy for `apt`, so the phone does not need working Wi-Fi.

To run a full Ubuntu desktop, put a disk image on the PC and boot the NBD
image instead:

```sh
tools/ubuntu/nbd-root.sh
tools/ubuntu/nbd-install.sh
tools/ubuntu/desktop-setup.sh
tools/ubuntu/nexus5x-desktop.sh
```

`nexus5x-desktop.sh` boots the phone, serves the disk over NBD and opens the
desktop in the PC's browser at `http://172.16.42.1:6080`.

## 4. Kali from USB or SD card

Kali gets its own arm64 root filesystem on removable media. Android and its
partitions are not touched. Full details, including the hand-off logic and
recovery notes, are in [KALI.md](KALI.md).

### Write the medium

Host packages:

```sh
# Debian / Ubuntu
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

Phosh 0.59 starts automatically on `tty1`; there is no lock screen. The image
also runs the same kernel as the console system, so the wireless tools and USB
gadgets work natively.

## 5. Dual boot with Android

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

## 6. Android apps with Waydroid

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

## 7. Wi-Fi monitor mode and injection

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

## 8. BadUSB and USB gadgets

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

## 9. Releases and prebuilt images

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

Do not publish an image that has been booted on a phone without auditing it
first. It will contain NetworkManager state, a machine-id, journals and
possibly a Wi-Fi key:

```sh
./scripts/check-release-secrets.sh out/kali-bullhead.img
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
| `tools/` | Ubuntu, Kali NBD, Lomiri, Mesa, CPR, touchtest and framebuffer tools |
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

**`apt` complains about dates in 1970.** There is no RTC. Wait for
`systemd-timesyncd` after Wi-Fi connects, or set the clock manually.

**The menu disappears after booting Android.** Android's `flash_recovery`
service restored the stock recovery. Reinstall with `--patch-boot`.

**Waydroid is slow or the phone runs out of memory.** It has 2 GB of RAM.
Close apps before starting the container and keep zram enabled.

## Credits and license

This project builds on the Linux kernel, BusyBox, Ubuntu, Kali Linux, Mesa,
Waydroid and the wider arm64 mainline community. Some MSM8994 patches were
adapted from the `oneplus2-mainline` work (GPL-2.0); every value was checked
against the Nexus 5X's own 3.10 kernel source.

The project is licensed under **GPL-2.0-only**; see [LICENSE](LICENSE). Kernel
patches keep their GPL-2.0 license. The vendored Realtek drivers are GPL-2.0;
see `drivers-wifi/README`.

This is an independent hobby project and is not affiliated with or endorsed by
LG, Google, Qualcomm or any of the upstream projects listed above.
