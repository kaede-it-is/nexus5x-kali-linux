# Native Kali Linux on the Nexus 5X (bullhead)

This is an add-on to the 6.12 LTS mainline experiment in this repository: the
same kernel and patches, but with a Kali arm64 root filesystem on removable
media instead of the BusyBox initramfs / Ubuntu-from-RAM setup.

By default nothing is flashed. Android, its boot image and its data stay
exactly as they are; the phone runs Kali only while it is booted with
`fastboot boot` and goes back to Android on the next reboot. There is also an
optional, explicitly destructive internal-install path at the end of this file.

## What hardware works

Same as the kernel in this tree (see the table in `README.md`), because it is
the same kernel:

| Working | Not working |
|---|---|
| 6.12.112 LTS, all 6 cores, cpufreq, thermal | Modem / calls / SMS / LTE |
| MDP5 + DSI panel, framebuffer console, backlight | Bluetooth, audio, camera, sensors |
| Synaptics S3320 touch (10 fingers); PMI8994 battery gauge | Charging status indicator |
| Correct time and date (NTP + `fake-hwclock`) | RTC hardware (so time can be wrong before the network is up) |
| USB host (sticks, keyboards, mice) and USB gadget (BadUSB HID, RNDIS/ECM/NCM, mass storage, serial) | IOMMU (GPU can read all RAM) |
| Wi-Fi QCA6174 (2.4/5 GHz, WPA2) over PCIe; monitor mode | Hardware video decode |
| Adreno 418 via `drm/msm` (Mesa needs the A418 patch) | |
| Android 11 apps in a container (Waydroid, see below) | No calls/SMS/camera in the container |

The USB-C port can be a host (OTG adapter, stick, keyboard) or a device (PC
network), not both at once. A powered USB-C hub is the comfortable setup.

## 1. Boot the kernel (RAM only)

```sh
adb reboot bootloader
fastboot getvar version-hardware     # rev_1.0 -> rev-10, rev_1.01 -> rev-101
fastboot boot out/boot-kali-rev-10.img
```

Use `boot-kali-rev-101.img` for `rev_1.01` boards. If the panel stays on the
Google logo, hold Power ~10 s and boot the matching `-keep.img`, which keeps
LK's panel state instead of re-initialising it (see README).

`fastboot boot` needs the phone's USB-C port connected to the PC, but the
Kali root medium needs that same port in **host** mode. So boot the image
first, then swap cables:

1. With the phone on the PC cable:
   `fastboot boot out/boot-kali-rev-10.img`
2. As soon as it prints `Booting OKAY`, unplug the PC cable and plug in the
   USB-C OTG adapter with the Kali stick, USB SD-card reader, or USB disk.
3. The initramfs waits up to **5 minutes** for a `KALI_ROOT` filesystem
   (`KALI_WAIT` seconds), so there is no need to rush the swap. The screen
   shows `kali-usb: Kali root partition: ...` when it is found, and a
   countdown with the Type-C data role while it waits.

The boot image uses `kali=auto`, so it searches all of these, in order:
an explicit `kali_dev=/dev/...`, then USB mass storage (`/dev/sd*`), then
MMC (`/dev/mmcblk*`, which is how an internal flashed partition appears).
`kali=usb`, `kali=mmc`, `kali=sd` and `kali=any` are accepted aliases.

With no `KALI_ROOT` medium plugged in, the initramfs waits 5 minutes and then
falls back to the BusyBox system, with the USB network
(`telnet 172.16.42.1`), so you can check that the kernel came up before
dealing with the medium.

## 2. Build the Kali stick

The supported path needs root on the host (it partitions and mounts the
stick), plus arm64 emulation to debootstrap:

```sh
sudo pacman -S --needed debootstrap qemu-user-static-binfmt
sudo ./scripts/make-kali-usb.sh /dev/sdX
```

`/dev/sdX` is the **whole** USB stick (not a partition); the script refuses the
host's root/home disk, asks for confirmation, creates one GPT partition with
the ext4 label `KALI_ROOT`, debootstraps Kali arm64 into it, installs this
kernel's modules and the QCA6174/Adreno firmware, creates a `kali` user
(`kali` / `kali`, also `root` / `kali`) and enables NetworkManager + ssh.

Useful options:

```sh
# smaller tool set (the image build is much faster)
sudo KALI_PACKAGES="" ./scripts/make-kali-usb.sh /dev/sdX
# build a file instead of touching a stick
sudo ./scripts/make-kali-usb.sh --image kali-bullhead.img --size 12G
```

`kali-linux-headless` needs roughly 4 GB; 8 GB sticks work with the bare
option, 12 GB is comfortable, 16 GB leaves room for tools and captures.
The stick gets a GPT partition table with one ext4 partition labelled
`KALI_ROOT` (the initramfs searches by label, not by device name).

### Prebuilt image

`out/kali-bullhead.img` is a ready-made Kali Rolling image: 12 GiB
(bare ext4, labelled `KALI_ROOT`) with Kali 2026.4, Phosh, the GUI apps listed
below, the wireless/USB attack tools, 6.12.112 modules and the
QCA6174/Adreno firmware. It boots to the mobile shell on a real Nexus 5X from
USB/SD and in QEMU (see *Verified on hardware* below). It was built from the
official Kali arm64 packages; the host does not need an arm64 chroot to write
it to a stick.

This is a development artifact. An image that has been booted on a phone
contains NetworkManager state, a machine-id, journals and possibly a Wi-Fi
key. Before sharing one, run the read-only audit:

```sh
./scripts/check-release-secrets.sh out/kali-bullhead.img
```

For a release, build a fresh image from a clean rootfs, audit it, then
compress and split it into GitHub-sized parts (see `PUBLISHING.md`). The
`SHA256SUMS` file shipped next to the download is authoritative. Write the
release image with:

```sh
cat kali-rootfs.img.zst.part* | zstd -dc |
  sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

The image has **no partition table**: it is a bare ext4 filesystem labelled
`KALI_ROOT`, which is exactly what the initramfs looks for. The kernel parses
both layouts (bare ext4 and GPT + partition), so either works. If the stick is
larger than the image, grow the filesystem after writing it:

```sh
sudo e2fsck -f /dev/sdX
sudo resize2fs /dev/sdX
```

To build such an image from a rootfs directory without root on the host:

```sh
./scripts/pack-kali-image.sh --root /path/to/kali-rootfs \
    --output out/kali-bullhead.img --size 14G
```

It installs this kernel's modules and the QCA6174/Adreno firmware into the
tree, cleans the volatile directories, fixes ownership (a debootstrapped tree
built with proot is owned by your uid, which would leave `sudo` setuid to the
wrong user), restores the setuid/setgid helpers that `chown -R` clears (see
`scripts/fix-rootfs-perms.sh`), writes the image with `mke2fs -d`, and runs
`e2fsck -fn`.

### Testing the image in QEMU

The same kernel and initramfs can boot the image as an emulated USB disk before
you write it to real media. This is how the `kali=auto` path was debugged:

```sh
timeout 90 qemu-system-aarch64 -M virt -cpu cortex-a57 -smp 2 -m 1536 \
  -nographic -snapshot -kernel out/kernel/arch/arm64/boot/Image \
  -initrd out/initramfs.cpio.gz \
  -append 'console=ttyAMA0 rdinit=/init kali=auto KALI_WAIT=15' \
  -device qemu-xhci \
  -drive file=out/kali-bullhead.img,if=none,id=kali,format=raw \
  -device usb-storage,drive=kali
```

The initramfs should print `kali-usb: Kali root partition: /dev/sda` and then
`switch_root`. `-snapshot` is important: QEMU writes the guest's changes to a
temporary overlay, so the image file itself stays clean. Do not add
`readonly=on`; ext4 refuses to mount a read-only disk if a previous run left
the filesystem marked as needing recovery.

## Dual boot: Android internal, Kali on USB/SD

Two layouts are supported. Nothing on Android's `system`, `vendor` or
`userdata` is touched by either one.

**Menu-first (default, closest to Tow-Boot).** The menu is in `boot`, so it
appears on *every* power-on; Android lives in `recovery`:

```
boot partition      this project's kernel + initramfs + volume-key boot menu
recovery partition  patched Android 8.1 boot image
Kali root           USB stick / USB SSD labelled KALI_ROOT
```

**Recovery-menu (previous layout).** Android stays in `boot` and the menu is
only entered with Power + Volume Down or `adb reboot recovery`:

```
boot partition      Android (stock boot image, normal power-on)
recovery partition  this project's kernel + initramfs + volume-key boot menu
Kali root           USB stick / USB SSD labelled KALI_ROOT
```

The Nexus 5X has **no microSD slot**: use a USB stick/SSD (or a USB SD-card
reader). The USB-C port is shared, so a Kali root on USB plus an external
Wi-Fi adapter needs a powered USB-C hub. With Kali on internal storage the
port is free for the adapter.

### Install the menu (Android already installed)

```sh
# rev_1.0 boards; use --rev 101 for rev_1.01
./scripts/install-dualboot.sh --keep --patch-boot    # Android boot, menu recovery
```

Android stays in `boot` and the menu goes to `recovery`. Normal power-on
boots Android; the menu is reached with `adb reboot recovery` or
Power + Volume Down -> Recovery. `--patch-boot` removes Android's
`flash_recovery` service so it cannot put the stock recovery back.

`--keep` uses the `-keep` image that leaves LK's panel state alone (use it if
a normal boot leaves the panel black). `--boot` runs the image once with
`fastboot boot` without flashing, for a test.

**Why the menu is not in `boot`:** LK always starts the `boot` partition on a
normal power-on, so a menu there is the only way to get a menu on every
power-on — but Android then has to live in `recovery`. That does not work:
LK boots `recovery` in recovery mode and even the **stock** Android boot
image hangs there (verified on hardware). Android can only run from `boot`.

### TWRP on demand (backup / flash / restore)

The menu and TWRP are both ~17-19 MB and cannot share the 32 MiB recovery
partition, so TWRP is kept in `/cache` and swapped in when wanted:

```sh
./scripts/stage-twrp.sh          # boot TWRP via fastboot, copy both images to /cache
```

Then in the menu choose **Recovery tools (TWRP: backup/flash)**; it writes
`/cache/twrp.img` over the menu and reboots into TWRP. TWRP has all its
normal features (backup/restore, install image/zip, file manager, terminal,
ADB, MTP). To return to the menu, from TWRP:

* Install -> Install Image -> `/cache/menu.img` -> Recovery, or
* `adb shell dd if=/cache/menu.img of=/dev/block/bootdevice/by-name/recovery && adb reboot recovery`

Nothing in `boot`, `system`, `vendor` or `userdata` is touched. The menu
image also stays in `/cache` while TWRP runs, so the swap is reversible.

### Why the menu disappears after booting Android

Stock Android's boot ramdisk starts `flash_recovery`
(`/system/bin/install-recovery.sh`) on every normal boot; it applies
`/system/recovery-from-boot.p` and puts the stock recovery back. A menu
flashed on its own therefore survives only until the next Android boot — the
recovery partition looks unchanged again.

`--patch-boot` and `scripts/restore-android.sh` remove
that service from the boot ramdisk with `scripts/patch-android-boot.py`. Only
the ramdisk changes; the kernel, command line, `system`, `vendor`, userdata
and dm-verity are untouched. If the boot partition is ever reflashed from a
factory image, run the patch again before booting Android.

### Bootloader message (`misc` partition)

LK writes `command = "boot-recovery"` into `misc` when it is asked for
recovery and deliberately leaves it there for recovery to clear. The menu
image therefore clears the command before showing the menu (otherwise a stale
command sends LK back to recovery after every reset).

The menu clears the command in C (`find_misc()` + `bcb_set("")`) before it
draws, and `/init` clears it again as a fallback. The screen shows
`misc: /dev/mmcblk0p23` (or `not found`) so a failed write is visible.
Selecting **Recovery tools (TWRP)** sets `command = "boot-recovery"` on
purpose, which is how LK is asked to start the recovery partition. Only
`command[32]` + `status[32]` are touched; the other bootloader fields
survive.

### Restore Android if it was wiped

`scripts/flash-kali-internal.sh` only overwrote `userdata` and (optionally)
`boot`; `system`, `vendor` and the partition table are intact. The supported
way back is a Google factory image:

```sh
./scripts/restore-android.sh            # downloads the 8.1.0 factory zip (~1 GB)
./scripts/restore-android.sh --factory /path/to/bullhead-*.zip
```

It runs `fastboot -w update` (this wipes `userdata`, including an internal
Kali install), then flashes the patched Android boot image to `boot` and the
menu to `recovery`. Reboot and Android starts normally; `adb reboot recovery`
brings the menu back.

### Using the menu

Use **Volume up/down** to move and **Power** to select; after 12 seconds it
boots the first entry, Kali from USB/SD.

| Entry | What it does |
| --- | --- |
| Kali Linux from USB / SD card | scans `/dev/sd*` for `LABEL=KALI_ROOT` |
| Kali Linux from internal storage | scans `/dev/mmcblk*` (flashed rootfs) |
| Kali Linux over the USB cable (NBD) | boots the rootfs served by the PC |
| Boot Android (internal storage) | plain reset; Android is in `boot` |
| Recovery tools (TWRP: backup/flash) | writes `/cache/twrp.img` to `recovery` and boots it |
| Fastboot / bootloader mode | `reboot-to bootloader` |
| Power off | stops the phone |

If the USB rootfs is missing, fetch a kernel log with the USB network instead
of rebooting blindly: choose Kali over NBD, or let it fall through to BusyBox
and `telnet 172.16.42.1`.

The menu image goes in `recovery`, so **Boot Android** is a plain reset: the
stock boot image in `boot` is what LK starts. A root filesystem built by
`scripts/make-kali-usb.sh` also gets an unpacked Android image in
`/boot/android` (`scripts/unpack-android-boot.py out/android-images/boot.img
out/android-boot`); if you instead put this kernel in the `boot` partition
itself, add the `kexec-android` cmdline token
and **Boot Android** will kexec that image (kexecing Android 3.10 from 6.12
is experimental; the reset path is the supported one).

## 3. First boot

The tricky part is input: the phone has one USB-C port, and it is in **host**
mode for the stick, so the USB network gadget (and `telnet 172.16.42.1`) is
not available. Two ways in:

- **Powered USB-C hub** with the stick and a USB keyboard (and optionally a
  mouse). The console with the login prompt is on the phone's display.
- **Wi-Fi + ssh**, prepared before booting. Mount the stick on your PC and
  create `/KALI_WIFI` on the root filesystem:

  ```sh
  sudo mount /dev/sdX1 /mnt
  sudo tee /mnt/KALI_WIFI >/dev/null <<'EOF'
  KALI_SSID="YourNetwork"
  KALI_PSK="YourPassword"
  EOF
  sudo umount /mnt
  ```

  On first boot `kali-firstboot.service` joins that network, starts ssh and
  prints `ssh kali@<ip>` on the phone's screen. Then from the PC:

  ```sh
  ssh kali@<ip>          # password: kali
  ```

  If `nmcli` is the flaky part, also drop a NetworkManager keyfile next to it
  (`/etc/NetworkManager/system-connections/<SSID>.nmconnection` with the same
  SSID/PSK, `autoconnect=true`, mode `0600`); NetworkManager then joins by
  itself during boot even if the first-boot unit has a problem. The stick used
  for the hardware test below has both, but a fresh write of
  `out/kali-bullhead.img` has neither: `/KALI_WIFI` contains the Wi-Fi
  password in clear text, so it is never baked into the published image.

1. Plug the stick into a USB-C OTG adapter (powered hub recommended) and
   connect it to the phone.
2. `fastboot boot out/boot-kali-rev-10-keep.img` (the `-keep` image keeps
   LK's panel state, which avoids the intermittent stuck-logo boot; the plain
   `rev-10` image re-initialises the panel and is the fallback).
3. Log in on the phone's console as `kali` / `kali` (or over ssh, above).
   `kali` is in `sudo`; `sudo` asks for the password `kali`.
4. Wi-Fi: `sudo nmtui` (or `sudo nmcli device wifi connect SSID password ...`).
5. `sudo apt update && sudo apt install <tools>`.

The phone has no RTC hardware, but the clock still shows the correct date and
time: `systemd-timesyncd` sets it once the network is up, and `fake-hwclock`
restores the last known time across reboots. If `apt` complains about dates,
wait for the sync or set the clock manually with `sudo date -s ...`.

### Verified on hardware

This is the state of a real Nexus 5X (rev_1.0, 32 GB) booted with
`boot-kali-rev-10-keep.img` and the stick above:

```
bullhead 6.12.112-bullhead-learn-g8cb919196db3   Kali GNU/Linux Rolling
/  = /dev/sda ext4 KALI_ROOT (rw,noatime)         6 cores
wlan0 10.x.x.x  -35 dBm  78/150 Mbit/s            ath10k firmware WLAN.RM.4.4.1
systemctl is-system-running = running             no failed units
ssh/NetworkManager/kali-firstboot/bullhead-rfkill enabled, clock NTP-synced
```

Android was not touched: the stock partitions are still on `mmcblk1` and are
not mounted by Kali.

That run used the previous 6.12.112 build (`g8cb919196db3`). The current kernel
(`g773b577a5a5a`) only adds USB Wi-Fi drivers and ConfigFS gadget functions on
top of the same base. The final image and matching initramfs were booted in
QEMU with `kali=auto`; the log shows `kali-usb: Kali root partition:
/dev/sda`, `kali-usb: switching to Kali on /dev/sda`, and systemd reaching
`basic.target`.

The same final image was then booted on the phone with
`boot-kali-rev-10-keep.img`: Phosh reached the home screen, the touchscreen
worked, an app opened from the shell, and no passcode/lock screen appeared.
That confirms the new kernel/initramfs and the final rootfs on real hardware.
The added USB Wi-Fi and ConfigFS gadget modules still need targeted
monitor-mode/injection and BadUSB tests.

### Graphical shell (Phosh)

The image also boots into **Phosh 0.59**, the mobile GNOME shell closest to
Ubuntu Touch, on the built-in panel (Phosh + phoc + Stevia on-screen
keyboard). There is no display manager: `getty@tty1` autologins `kali` and
`~/.bash_profile` execs `/usr/local/bin/start-phosh`, so no keyboard is
needed.

- The Adreno 418 has **no IOMMU** on this port, so the stock Mesa refuses
  it as an unknown GPU. A patched Mesa 26.0.3 with the A418 device id is
  installed in `/opt/mesa-a418`; `start-phosh` preflights it on the EGL
  `gbm` and `surfaceless` platforms, then runs phoc on `freedreno` in
  sysmem mode (`FD_MESA_DEBUG=sysmem`, which avoids the tiled-rendering
  corruption seen on this port). If the GPU context cannot be created it
  falls back to llvmpipe and then to wlroots' pixman renderer, so the shell
  always comes up. The renderer decision, `/dev/dri` listing and EGL output
  are written to `/home/kali/start-phosh.log`.
- UI scale 2 is set in `/etc/phosh/phoc.ini` for the 5.2" 1080x1920 panel.
  Change `scale = 2` there (or delete the file) and restart the session with
  `sudo systemctl restart getty@tty1`.
- **No passcode**: Phosh is started with `--unlocked`
  (`/etc/systemd/user/mobi.phosh.Shell.service.d/unlocked.conf`), and dconf
  defaults disable locking/blanking (`/etc/dconf/db/local.d/00-bullhead`).
  To get a lock screen back, remove the `--unlocked` drop-in and
  `require-unlock=false`.
- Get a terminal from the app grid, or over ssh. Screenshot from ssh:
  ```sh
  XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 grim shot.png
  ```
- If the panel stays black but ssh works, check the renderer in
  `journalctl -b -t phoc | grep -i renderer`, the session in
  `journalctl -b -t phoc -t gnome-session`, and
  `/home/kali/start-phosh.log`.

### Performance tuning

The stick is the slow part (the phone's USB port is USB 2.0; the test stick
writes at roughly 8 MB/s), so the image is tuned to keep the compositor from
waiting on it:

- The kernel command line adds `mitigations=off` and
  `usbcore.autosuspend=-1`; `/` is mounted with `commit=60` (fewer ext4
  journal commits, at the cost of up to a minute of writes on a hard power
  loss).
- `bullhead-perf.service` uses `schedutil` for both CPU clusters and
  `simple_ondemand` for the GPU, so the SoC drops to its low OPPs when the
  shell is idle. It also switches the root block device to BFQ, raises
  readahead, keeps 16 MiB/64 MiB dirty writeback limits and puts zram swap at
  `lzo-rle`. Disable the whole thing with `bullhead_perf=0` on the kernel
  command line if you prefer a different tuning.
- The device tree throttles the SoC from the real TSENS sensors instead of
  leaving it pinned at the top OPP: a warm trip at 50 °C drops the hottest
  A53/A57 OPPs (1.248/1.44 GHz), the stock 60 °C trip starts the `step_wise`
  governor's dynamic throttling, and the Adreno devfreq device is a cooling
  device capped from 70 °C. Every zone has the stock 115 °C critical trip
  that powers the phone off. Check the current values with
  `for z in /sys/class/thermal/thermal_zone*; do echo "$(cat $z/type) $(cat $z/temp)"; done`.
- `localsearch`/tracker indexing, `apt-daily`, `plocate-updatedb`,
  `man-db`, `e2scrub`, `fstrim` and the rest of the periodic timers are
  masked; they crawl a 12 GiB USB root and made the first minutes unusable.
  Run `sudo updatedb`, `sudo apt update`, etc. by hand when needed.
- The journal is capped at 64 MiB (`/etc/systemd/journald.conf.d/bullhead.conf`).

If you need real speed, use the optional internal install below: the eMMC is
several times faster than the USB stick. Wi-Fi and the GPU are still the
limits of this port.

## Android software on the 6.12 kernel (Waydroid)

Android 8.1 cannot run on a kernel newer than 3.10 on this phone. The reason is
not Android itself but the vendor userspace: KGSL/GPU, the camera stack, the
modem/RIL and `ion` are closed binaries compiled against the 3.10 kernel ABI.
No 4.x/5.x/6.x kernel exists for MSM8992, and mainline 6.12 does not provide
those old drivers, so a full Android firmware on a newer kernel is not
possible here. LineageOS 20/21 builds for bullhead exist, but they all keep
the 3.10 kernel.

What *does* work on 6.12 is a self-contained Android system image that only
needs generic kernel interfaces. **Waydroid** runs Android 11 in an LXC
container on top of Kali, on the same 6.12 kernel as the shell, NetHunter and
the internal QCA6174:

- `binder`/`binderfs`, namespaces, `memfd`, overlayfs and PSI are enabled in
  `scripts/kernel.config` (`CONFIG_ANDROID_BINDER_IPC`, `ANDROID_BINDERFS`,
  `PSI`, `OVERLAY_FS=y`).
- Graphics use mesa's `gbm` gralloc, mesa EGL and freedreno Vulkan - the same
  stack Phosh runs on - so no vendor GPU blob is involved.
- Networking comes from the host. The internal QCA6174 connects normally, and
  every NetHunter/aircrack tool still runs natively in Kali on the same radio
  and the same USB gadgets. The Android container sees the host's NAT.

Install it once (needs Wi-Fi; the image is about 1.5 GB):

```sh
sudo waydroid-setup
```

Then start it from a terminal in Phosh, or tap the **Waydroid** icon in the
app grid:

```sh
waydroid show-full-ui
```

`waydroid-setup` installs the package, downloads the vanilla Android 11 image
from `ota.waydro.id`, writes `ro.hardware.gralloc=gbm`,
`ro.hardware.egl=mesa` and `ro.hardware.vulkan=freedreno` into
`/var/lib/waydroid/waydroid.cfg`, and enables `waydroid-container.service`.
To have it prepared automatically on first boot, create an empty file named
`KALI_WAYDROID` on the Kali root; `waydroid-setup.service` then runs once
`NetworkManager` is up (`kali-firstboot` should have joined Wi-Fi first).

Limits: the container has no telephony/SMS (there is no RIL without the 3.10
modem stack), no camera, and 3D goes through freedreno with the A418 patch.
Android apps, the vanilla image, the normal Android UI and `adb` inside the
container work. Monitor mode/injection remains a Kali-side operation.

## Wireless attacks (monitor mode / injection)

Use these tools only on networks you own or have written permission to test.

The kernel is built with `cfg80211`/`mac80211` debugfs, nl80211 testmode,
mesh, `ath10k` debugfs/spectral, and the common USB Wi-Fi drivers
(`ath9k_htc`, `mt7601u`, `rt2800usb`, `rtl8187`, `carl9170`, `zd1211rw`,
`mt76`, `rtw88`). The userspace tool set includes `aircrack-ng` (airmon-ng,
aireplay-ng, airodump-ng), `hcxdumptool`/`hcxtools`, `reaver`, `bully`,
`mdk4`, `wifite`, `bettercap`, `kismet`, `hostapd`, `wireshark`/`tshark`,
`macchanger`, `pixiewps`, `cowpatty`, `iw` and `wireless-tools`.

For the two most common injection adapters the image ships the aircrack-ng
out-of-tree drivers instead of the in-tree `rtl8xxxu` driver:

| adapter | driver | notes |
| --- | --- | --- |
| RTL8188EU/EUS (TP-Link TL-WN722N v2/v3) | `8188eu` | firmware embedded, monitor + injection |
| RTL8192EU | `8192eu` | firmware embedded, monitor + injection |
| QCA6174 (internal) | `ath10k_pci` | monitor capture; injection is firmware-limited |

`rtl8xxxu` is blacklisted in `/etc/modprobe.d/bullhead-wifi.conf` because it
claims the same USB IDs but needs external firmware and cannot inject frames.
The drivers are compiled by `scripts/build-wifi-drivers.sh` from the vendored
sources in `drivers-wifi/` and are part of the initramfs, so `kali-usb.sh`
always installs them (and `modules.dep`) on the Kali disk at boot. The
internal QCA6174 always gets the phone's own `bdwlan30.bin` calibration from
the vendor partition; the generic `board.bin` from linux-firmware is not
enough.

The built-in QCA6174 can enter monitor mode, but its stock `firmware-6.bin`
has limited monitor/injection support. For real injection work use one of the
USB adapters above on the OTG port (`ath9k_htc` AR9271 adapters are the
safest choice).

Check what the phone sees before starting:

```sh
sudo wifi-monitor list               # interfaces + rfkill
sudo wifi-monitor diag               # USB ids, drivers, firmware messages
```

`sudo` on Debian resets `PATH` to `secure_path`, which does not contain
`/usr/local/bin`. If `sudo wifi-monitor` says `command not found` while
`wifi-monitor` works without `sudo`, either install the image's
`/etc/sudoers.d/90-local-path` drop-in or add the compatibility link:

```sh
sudo ln -sf /usr/local/bin/wifi-monitor /usr/local/sbin/wifi-monitor
```

The same link is created for `waydroid-setup`, `badusb`, `usb-gadget` and
`usb-net` on boot; new images also install the sudoers drop-in.

If Wireshark/tshark reports `permission denied` or a `dumpcap` capability
error on a stick built before these fixes, repair it in place:

```sh
sudo wifi-monitor perms              # setcap dumpcap + wireshark group
sudo -u kali dumpcap -D              # must list wlan0/wlan1 without sudo
```

Log out and back in once so the `wireshark` group membership applies.

If `lsusb` shows the adapter but `iw dev`/`iwconfig`/`airmon-ng` show no
wireless interface, the device is enumerated on the USB bus but no driver
bound to it (or the in-tree `rtl8xxxu` bound first). Load the injection driver
by hand and look at what the kernel says:

```sh
lsusb -t                              # which driver owns the adapter
sudo modprobe -r rtl8xxxu             # in case it got there before the blacklist
sudo modprobe 8188eu                  # RTL8188EU/EUS
sudo modprobe 8192eu                  # RTL8192EU
ip -br link
iw dev
dmesg | grep -iE '8188|8192|rtl8|usb [0-9]-'
```

The drivers print `usb ... now attached to ...` and create `wlanN` within a
second. `wifi-monitor diag` prints the USB ID, the bound driver and the last
firmware messages in one go. The boot image must be one built with
`scripts/build-wifi-drivers.sh` (all images built by
`scripts/build-kali-bootimg.sh` since this change are); an older image has
only `rtl8xxxu`, which needs firmware that was never shipped and cannot
inject frames.

On the dual-boot layout Kali lives on a USB stick, so an external adapter
needs a powered USB-C hub (the phone has one port). Without a hub, use the
internal QCA6174 for normal networking and keep the adapter for a boot where
Kali is on internal storage.

```sh
# built-in radio
sudo wifi-monitor start wlan0 1      # interface, channel (default 1)
iw dev wlan0 info                    # type monitor, channel 1 (2412 MHz)
sudo wifi-monitor check wlan0 1      # prove beacons are arriving
sudo wifi-monitor test wlan0         # aireplay-ng injection self-test
sudo wifi-monitor stop wlan0         # give it back to NetworkManager

# classic workflow (mac80211: internal QCA6174 / ath9k_htc)
sudo airmon-ng start wlan0
sudo airodump-ng --band bg wlan0mon
sudo aireplay-ng --deauth 10 -a <BSSID> wlan0mon

# Realtek vendor adapters keep the primary name (no working <iface>mon vif)
sudo airmon-ng start wlan1 1
sudo airodump-ng --band bg wlan1
```

A monitor interface with no channel is the usual reason `airodump-ng` and
`wifite` show no networks: the radio is not tuned and the tools' channel
hopping is failing. `wifi-monitor start` now defaults to channel 1 and sets
the channel **after** the interface is up. `wifi-monitor check` starts monitor
mode and listens with `tcpdump`/`tshark` for eight seconds; if it reports no
frames, the driver is not receiving, not the scanner.

The two radio families need different handling, and `wifi-monitor` does it
automatically:

- **mac80211** (`ath10k` QCA6174, `ath9k_htc`): the managed interface is
  released from NetworkManager/wpa_supplicant and left **down**. If the
  primary interface accepts `type monitor` it is used; otherwise a
  dedicated `<iface>mon` vif is created. An up managed vif would pin the
  radio to its old channel and block hopping.
- **Realtek vendor drivers** (`8188eu`, `8192eu`): the primary interface is
  switched with `iwconfig <iface> mode monitor` (with `iw` as fallback).
  Their dedicated `<iface>mon` vif is an injection-only dummy and captures
  nothing, so it is never used for receiving.

Do not run these commands over the same Wi-Fi link you are putting into
monitor mode: starting monitor mode disconnects it. Use the USB NCM/telnet
console or a local terminal. `wifi-monitor stop` restores NetworkManager and
the normal Wi-Fi connection.

Images also install a small `airmon-ng` wrapper in `/usr/local/bin` (ahead of
`/usr/sbin/airmon-ng`). It does two things for the tools that call airmon-ng
under the hood, notably **wifite**:

- for `8188eu`/`8192eu` it puts the **primary** interface into monitor mode
  with `wifi-monitor`, because airmon-ng would otherwise create the dummy
  `<iface>mon` vif that never receives;
- for mac80211 it releases the interface from NetworkManager/wpa_supplicant
  before delegating to the real airmon-ng.

Two ways to use wifite. With no `-i`, wifite asks airmon-ng to enable
monitor mode, so the wrapper handles Realtek adapters and the internal
QCA6174 for you:

```sh
sudo wifite
```

With `-i`, wifite assumes the interface is **already** in monitor mode, so
start it first:

```sh
# external Realtek adapter (primary name, no <iface>mon vif)
sudo wifi-monitor start wlan1 1
sudo wifite -i wlan1

# internal QCA6174 / ath9k_htc (mac80211 monitor vif)
sudo airmon-ng start wlan0         # wrapper releases NM/wpa_supplicant
sudo wifite -i wlan0mon
```

For the internal radio the equivalent direct route is `sudo wifi-monitor
start wlan0 1` followed by `sudo wifite -i wlan0`.

If wifite still finds no networks, run the check first and paste its output:

```sh
sudo wifi-monitor check wlan1 1    # external
sudo wifi-monitor check wlan0 1    # internal
iw reg get
sudo iw dev wlan1 info             # type monitor + channel 1
```

If the firmware refuses `set type monitor`, try a USB adapter; that is a
firmware limitation, not a kernel-config one. The QCA6174 can capture but its
firmware is not a reliable injector. Bluetooth tools are installed too, but
the BCM/QCA Bluetooth transport on this port is still unverified.

## USB attacks (BadUSB / Rubber Ducky, network, storage, serial)

Use these tools only on computers you own or are authorized to test.

The kernel has ConfigFS gadget support built in: HID keyboard, RNDIS/ECM/NCM
network, mass storage, ACM serial, FunctionFS, gadgetfs and raw-gadget. No
extra hardware is needed: the phone itself becomes the USB device.

BadUSB (DuckyScript):

```sh
# plug the phone's USB-C port into the *target* computer
sudo badusb --dry-run /usr/local/share/badusb/payloads/notepad.txt
sudo badusb /usr/local/share/badusb/payloads/notepad.txt
sudo badusb --keep my-payload.txt      # leave the keyboard plugged in
sudo badusb --stop                     # remove it
```

Payloads live in `/usr/local/share/badusb/payloads/`. Supported commands:
`REM`/`#`, `DEFAULT_DELAY`, `DELAY`, `STRING`, `STRINGLN`, `REPEAT`,
`ENTER`, `TAB`, `ESC`, `SPACE`, `BACKSPACE`, `DELETE`, `INSERT`, `HOME`,
`END`, `PAGEUP`, `PAGEDOWN`, arrows, `CAPSLOCK`, `NUMLOCK`,
`PRINTSCREEN`, `MENU`, `F1`-`F12`, and modifier combos (`GUI r`,
`CTRL ALT t`, `SHIFT TAB`). The gadget identifies itself as a normal boot
keyboard; use `--vid`/`--pid`/`--manufacturer`/`--product` to change that.

Other gadget modes:

```sh
sudo usb-gadget status
sudo usb-gadget hid                       # /dev/hidg0, script your own reports
sudo usb-gadget net rndis                 # usb0 = 172.16.42.1/24
sudo dnsmasq --interface=usb0 --dhcp-range=172.16.42.10,172.16.42.100,12h
sudo usb-gadget storage /path/to/disk.img # target sees a USB disk
sudo usb-gadget storage /path/to/disk.img ro
sudo usb-gadget serial                    # /dev/ttyGS0
sudo usb-gadget stop
```

If `usb-gadget status` says `no UDC`, the Type-C port is still in host mode
(OTG adapter/stick) or the cable is not connected to a host. Unplug the OTG
adapter and connect the phone directly to the target; the FUSB301 then
negotiates device mode. The kernel also exposes the host-side tools
`usbutils`, `usbrip`, `usbguard`, `dfu-util`, `usb-modeswitch` and
`python3-usb` for analysing or attacking USB devices plugged into the phone.

## Boot from USB, SD card, or internal flash

The same boot image (`kali=auto`) handles all of them. It searches for an
ext4 filesystem labelled `KALI_ROOT` on:

1. an explicit `kali_dev=/dev/...` kernel argument, if present;
2. USB mass storage (`/dev/sd*`) — USB stick, USB SSD, or an SD card in a USB
   card reader;
3. MMC (`/dev/mmcblk*`) — an internal partition, if you flashed the image.

The Nexus 5X has no microSD slot. SD cards therefore work through a USB-C
card reader (they appear as `/dev/sd*`); the MMC path is for the optional
internal install below.

Build or write media on the PC:

```sh
# USB stick / USB SSD / SD card in a reader: whole device, not a partition
sudo ./scripts/make-kali-usb.sh /dev/sdX

# or write a clean prebuilt bare-ext4 image (split for the release)
cat kali-rootfs.img.zst.part* | zstd -dc |
  sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

Then `fastboot boot out/boot-kali-rev-10.img` and swap the cable for the
medium as described above.

### Boot the root filesystem from the PC (NBD)

The phone can also use a Kali image that stays on the PC. The `kali=nbd` boot
forces the USB-C port into peripheral mode, starts the NCM gadget (phone
`172.16.42.1`, PC `172.16.42.2`) and mounts the PC's `qemu-nbd` export as
`/dev/nbd0`. No stick and no cable swap are needed.

On the PC:

```sh
# a bare ext4 image, not a partitioned disk image
sudo ./scripts/make-kali-usb.sh --image out/kali.img --size 12G

# serve it; default image is out/kali-bullhead.img, no root needed
./tools/kali/nbd-root.sh out/kali.img
```

The script exports `kali` on `172.16.42.2:10809`, listens only on the USB
network and waits for the phone. It must keep running for the whole boot: it
is the phone's root disk. Add `--overlay` to write to
`out/kali-nbd-overlay.qcow2` instead of the image (the overlay is recreated on
each run), which is useful for testing.

Then boot `out/boot-kali-rev-10-nbd.img`, or choose **Kali Linux over the USB
cable (NBD)** in the menu. The initramfs waits up to 10 minutes for the export
and mounts it read-write, so changes persist in the image. If the USB link
drops or the server stops, the running system loses its root filesystem.

### Optional: flash Kali into the phone's internal storage

This is **destructive to Android's user data** and is not the default. It
writes the bare ext4 image to the `userdata` partition (Android system
partitions stay untouched, but Android will factory-reset when booted
afterwards). Back up first. The image is 12 GiB and must fit the partition.

```sh
# in the bootloader
fastboot getvar partition-size:userdata      # hex bytes; must be >= image
fastboot flash userdata out/kali-bullhead.img
fastboot boot out/boot-kali-rev-10.img       # Kali finds mmcblk0p* by label
```

Or let the helper check the board revision, partition size and image first:

```sh
./scripts/flash-kali-internal.sh --image out/kali-bullhead.img
./scripts/flash-kali-internal.sh --boot     # also make Kali the default
```

To make Kali the default without `fastboot boot`, also flash the Kali boot
image (`fastboot flash boot out/boot-kali-rev-10.img`). That replaces the
Android boot image; keep a copy of the original (`fastboot flash boot
android-boot.img`) or reflash the factory image to return to Android. The
helper can restore it: `./scripts/flash-kali-internal.sh --restore-boot
android-boot.img`.

## How the hand-off works

- `scripts/build-kali-bootimg.sh` builds `Image.gz` + the per-board DTB +
  the same initramfs with `kali=auto` on the command line.
- `rootfs/init` runs `rootfs/usr/share/learn/kali-usb.sh`, which scans for the
  `KALI_ROOT` label/partlabel on USB (`/dev/sd*`) and MMC (`/dev/mmcblk*`),
  up to 5 minutes by default (`KALI_WAIT` seconds), because the FUSB301 has to
  switch the port to host and VBUS has to come up, and because the PC cable
  has to be swapped for the medium after `fastboot boot`.
  It mounts the medium, copies the kernel modules and the phone's `vendor`
  calibration (`bdwlan30.bin` -> `board.bin`) if the medium lacks them, moves
  `/dev /proc /sys /run`, and `switch_root`s into Kali.
- Android is never mounted or modified.

## Rebuilding the kernel

```sh
./scripts/fetch-sources.sh
./scripts/build-kernel.sh          # 6.12.112 + patches/ (26 patches)
./scripts/build-busybox.sh
./scripts/build-initramfs.sh
./scripts/build-kali-bootimg.sh
```

`scripts/kernel.config` also enables `CONFIG_ANDROID_BINDER_IPC`,
`CONFIG_ANDROID_BINDERFS`, `CONFIG_PSI` and `CONFIG_OVERLAY_FS=y` for
Waydroid; `make-kali-usb.sh` installs the Waydroid package, and the Android
image itself is downloaded on the phone by `waydroid-setup`.

The kernel image must stay below LK's ~29.5 MiB window
(`0x80000..0x1e00000`); `build-kernel.sh` prints the size and warns.

### Android kernel (NetHunter, 3.10)

Android cannot use the 6.12 kernel, and it cannot use any 4.x/5.x/6.x kernel:
the vendor HALs (KGSL/GPU, camera, modem, sensors, `ion`/`ashmem`/binder) are
compiled against the 3.10 ABI, and no 4.x port exists for this SoC. The newest
possible base is **3.10.108**, the final 3.10.y ("END-OF-LIFE"); the stock
`OPM7.181205.001` kernel is 3.10.73.

The Android kernel is built separately from Re4son's NetHunter Oreo tree, with
the Google GCC 4.9 toolchain, and packed into the stock boot image:

```sh
git clone --depth 1 -b android-8.1.0_r1 \
  https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9 \
  downloads/toolchains/gcc49
./scripts/build-android-kernel.sh
fastboot flash boot out/android-boot-nethunter.img
adb shell uname -a       # 3.10.73-bullhead-nethunter
```

`build-android-kernel.sh` applies the two fixes this old tree needs on a
modern host (python3 `gcc-wrapper.py`, `-fcommon` for the host build tools),
builds `nethunter_defconfig` (rtl8812au/8188eu/8192eu, HID gadget, USB
armory), and runs `patch-android-boot.py --kernel` to keep the stock
ramdisk/cmdline while swapping the kernel. Only `boot` changes; `system`,
`vendor`, `userdata` and dm-verity are untouched.

## Known quirks

- `sudo` printing `effective uid is not 0, is /usr/bin/sudo on a file system
  with the 'nosuid' option set` means the image was packed as root: the
  `chown -R 0:0` that makes the tree root-owned also clears every
  setuid/setgid bit. The published image is fixed, `pack-kali-image.sh` now
  re-applies them, and on an older image or stick you can run
  `sudo ./scripts/fix-rootfs-perms.sh /mnt/kali-root` (or the image mounted
  at `/mnt/kali-img`) from the host. Check with
  `find /mnt/kali-root -xdev -perm /6000`; `/usr/bin/sudo` must be `4755`.

- About 1 boot in 6 the RPM/SMD link does not come up and the panel stays on
  the Google logo. The kernel, Wi-Fi and ssh usually still work in that state,
  so try `ssh kali@<ip>` before power-cycling. If you want the screen, reboot
  and use the matching `-keep.img` (it keeps LK's panel state instead of
  re-initialising the DSI link), which is also the image used for the
  verified hardware boot above.
- A unit that is `After=multi-user.target` while also wanted by it creates an
  ordering cycle; systemd breaks the cycle by *deleting* the other job, and
  the service then never runs (this silently disabled `kali-firstboot` once).
  Keep `bullhead-rfkill.service` free of `After=multi-user.target`; it is
  `Before=kali-firstboot.service` instead. Check with
  `systemd-analyze verify <unit>`.
- The `wled_ovp_work` warning at boot is cosmetic (the bootloader leaves the
  backlight on).
- `CPU1..5: failed to boot: -517` followed by `Booted secondary processor` is
  normal: the first hotplug attempt returns `-EPROBE_DEFER` while the ACC
  clock/regulator providers finish probing, and the retry succeeds.
- `bam-dma-engine f9904000/f9944000: probe ... failed with error -22` is
  harmless on this port. The BLSP DMA engine stays unused and the serial/I2C/
  SPI drivers fall back to PIO; GUI, Wi-Fi and storage are unaffected.
- `pipewire ... RTKit error: ... ServiceUnknown` only means the optional
  `rtkit` daemon is not installed. Audio is not functional on this port yet,
  so it is cosmetic.
- On an older stick, `systemd-modules-load: Failed to find module 'zram'` is
  because `CONFIG_ZRAM=y` (built in). The current image shadows the vendor
  `modules-load.d` entry with `/etc/modules-load.d/20-zram-generator.conf`.
- `systemctl is-system-running` may say `degraded` because
  `run-rpc_pipefs.mount` fails; that unit comes with `nfs-common` in
  `kali-linux-headless` and is useless here. Current images mask it
  (`scripts/pack-kali-image.sh`), so this should not appear; on older images:
  `sudo systemctl mask run-rpc_pipefs.mount`.
- With the stick in host mode the USB network gadget is unavailable; the only
  ways in are the phone's console (USB keyboard via hub) or Wi-Fi/ssh.
- The PMI8994 fuel gauge is read-only (patch 0027) and reports the charge level
  and battery status. Charging itself works, but there is no charger/USB
  power-supply driver, so Phosh shows no charging mark. Keep it on a powered
  hub for long sessions.
- Internal `ath10k` monitor mode works, but injection is firmware-limited; use
  a USB Wi-Fi adapter (`ath9k_htc`/AR9271 is the safest) on the OTG port for
  injection-heavy work. Both the driver modules and the usual firmware
  packages are installed.
- USB gadget modes cannot be used while the same port is in host mode for the
  root stick. Unplug the OTG adapter and connect the phone to the target
  computer before running `badusb` or `usb-gadget`.
- `fastboot flash userdata` for the internal install erases Android user data.
  It is optional and documented above; the USB/SD path never touches the
  phone's storage.
- AOSP cannot run on this kernel; bullhead AOSP tops out at Android 8.1 /
  LineageOS 15.1 on the 3.10 kernel. Keep Android as-is and dual-boot by
  choice of boot image (`fastboot boot` vs. normal reboot).
