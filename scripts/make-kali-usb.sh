#!/bin/bash
# Build a Kali arm64 rootfs for the Nexus 5X on a USB stick (or in an image
# file). The phone boots it with `fastboot boot out/boot-kali-rev-*.img`;
# Android and its data are never touched.
#
#   sudo pacman -S --needed debootstrap qemu-user-static-binfmt
#   sudo ./scripts/make-kali-usb.sh /dev/sdX          # wipe a USB stick
#   sudo ./scripts/make-kali-usb.sh --image kali.img --size 12G
#
# The stick gets one GPT partition with the ext4 label KALI_ROOT, which is
# what the initramfs looks for (rootfs/usr/share/learn/kali-usb.sh).
set -euo pipefail

TOP=$(cd "$(dirname "$0")/.." && pwd)
MNT=$TOP/out/kali-mnt
KEY=$TOP/downloads/kali-archive-keyring.gpg
MIRROR=${KALI_MIRROR:-http://http.kali.org/kali}
SUITE=${KALI_SUITE:-kali-rolling}
KALI_PACKAGES=${KALI_PACKAGES-kali-linux-headless}

die() { echo "make-kali-usb: $*" >&2; exit 1; }

usage() {
	cat >&2 <<EOF
usage: sudo $0 [--image FILE [--size SIZE]] [--packages "pkg ..."] DEVICE
  DEVICE           block device to erase and use (e.g. /dev/sdb)
  --image FILE     build an image file instead of writing a device
  --size SIZE      image size (default 12G; 8G is tight for kali-linux-headless)
  --packages LIST  Kali metapackage(s) to install (default kali-linux-headless;
                   use "" for a bare system)
EOF
	exit 2
}

TARGET=
IMAGE=
SIZE=12G
while [ $# -gt 0 ]; do
	case "$1" in
	--image) IMAGE=$2; shift 2 ;;
	--size) SIZE=$2; shift 2 ;;
	--packages) KALI_PACKAGES=$2; shift 2 ;;
	-h|--help) usage ;;
	-*) die "unknown option $1" ;;
	*) TARGET=$1; shift ;;
	esac
done
[ -n "$TARGET" ] || [ -n "$IMAGE" ] || usage
[ -z "$TARGET" ] || [ -z "$IMAGE" ] || die "give DEVICE or --image, not both"
[ "$(id -u)" -eq 0 ] || die "run with sudo (it partitions and mounts the target)"

for t in debootstrap parted mkfs.ext4 mount chroot depmod curl gpg; do
	command -v "$t" >/dev/null || die "missing $t"
done
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
	die "arm64 binfmt is not registered. Install it:
    sudo pacman -S --needed qemu-user-static-binfmt
and check: systemctl restart systemd-binfmt; ls /proc/sys/fs/binfmt_misc/"
fi

KVER_SRC=$(cat "$TOP/out/kernel/include/config/kernel.release" 2>/dev/null || true)
[ -n "$KVER_SRC" ] || die "build the kernel first: ./scripts/build-kernel.sh"
[ -d "$TOP/out/modules/lib/modules/$KVER_SRC" ] ||
	die "no modules in out/modules; run ./scripts/build-kernel.sh"
[ -f "$TOP/out/initramfs.cpio.gz" ] ||
	die "build the initramfs first: ./scripts/build-initramfs.sh && ./scripts/build-kali-bootimg.sh"

# --- target -----------------------------------------------------------------
LOOP=
if [ -n "$IMAGE" ]; then
	[ -e "$IMAGE" ] && die "$IMAGE exists; remove it first"
	truncate -s "$SIZE" "$IMAGE"
	LOOP=$(losetup -fP --show "$IMAGE")
	TARGET=$LOOP
else
	[ -b "$TARGET" ] || die "$TARGET is not a block device"
	[ "$(lsblk -dno TYPE "$TARGET")" = disk ] || die "$TARGET is not a whole disk"
	# never the disk that holds the host's root or /home
	for p in / /home; do
		src=$(findmnt -no SOURCE "$p" 2>/dev/null || true)
		[ -n "$src" ] || continue
		parent=/dev/$(lsblk -dno PKNAME "$src" 2>/dev/null || true)
		[ "$parent" = "$TARGET" ] && die "$TARGET holds $p; refusing"
	done
	if [ -n "$(lsblk -no MOUNTPOINTS "$TARGET" | tr -d '[:space:]')" ]; then
		die "$TARGET has mounted partitions; unmount them first"
	fi
	size=$(lsblk -bdno SIZE "$TARGET")
	[ "$size" -ge $((8 * 1000 * 1000 * 1000)) ] || die "$TARGET is smaller than 8 GB"
	echo "WARNING: this erases $TARGET ($(numfmt --to=iec "$size" 2>/dev/null || echo "$size B"))."
	read -r -p "Type YES to continue: " yes
	[ "$yes" = YES ] || die "aborted"
fi

cleanup() {
	set +e
	for m in dev/pts dev proc sys run; do
		umount "$MNT/$m" 2>/dev/null
	done
	umount "$MNT" 2>/dev/null
	[ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null
}
trap cleanup EXIT

# --- partition + filesystem -------------------------------------------------
wipefs -a "$TARGET" >/dev/null 2>&1 || true
parted -s "$TARGET" mklabel gpt mkpart kali ext4 1MiB 100%
partprobe "$TARGET" 2>/dev/null || true
udevadm settle 2>/dev/null || sleep 1

PART=
for c in "${TARGET}1" "${TARGET}p1"; do
	[ -b "$c" ] && PART=$c && break
done
[ -n "$PART" ] || PART=$(lsblk -lnpo NAME "$TARGET" | sed -n '2p')
[ -b "$PART" ] || die "partition did not appear under $TARGET"

mkfs.ext4 -q -F -L KALI_ROOT "$PART"
mkdir -p "$MNT"
mount "$PART" "$MNT"

# --- Kali keyring -----------------------------------------------------------
if [ ! -s "$KEY" ]; then
	echo "make-kali-usb: fetching Kali archive keyring"
	curl -fsSL https://archive.kali.org/archive-key.asc | gpg --dearmor >"$KEY"
fi

# --- debootstrap (arm64 through qemu binfmt) --------------------------------
echo "make-kali-usb: debootstrapping $SUITE/arm64 (this takes a while)"
debootstrap --arch=arm64 --variant=minbase --keyring="$KEY" \
	"$SUITE" "$MNT" "$MIRROR"

# debootstrap verified the Release file against this keyring; apt inside the
# new system needs it too (the base tarball may not contain it).
install -D -m 644 "$KEY" "$MNT/usr/share/keyrings/kali-archive-keyring.gpg"
install -D -m 644 "$KEY" "$MNT/etc/apt/trusted.gpg.d/kali-archive-keyring.gpg"

# --- configure the rootfs in a chroot ---------------------------------------
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount -t proc proc "$MNT/proc"
mount -t sysfs sysfs "$MNT/sys"
mount --bind /run "$MNT/run" 2>/dev/null || true

# keep maintainer scripts from starting daemons in the chroot
cat >"$MNT/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x "$MNT/usr/sbin/policy-rc.d"

cp "$TOP/scripts/kali-chroot-setup.sh" "$MNT/tmp/kali-chroot-setup.sh"
cp -a "$TOP/overlay" "$MNT/tmp/kali-overlay"
chroot "$MNT" /usr/bin/env KALI_PACKAGES="$KALI_PACKAGES" \
	/bin/bash /tmp/kali-chroot-setup.sh
rm -rf "$MNT/tmp/kali-chroot-setup.sh" "$MNT/tmp/kali-overlay" "$MNT/usr/sbin/policy-rc.d"

# Android boot image for the "Boot Android" menu entry when this Linux image
# owns the boot partition (fastboot flash boot).  With the recommended
# dual-boot layout Android stays in the boot partition, so this is optional;
# scripts/unpack-android-boot.py prepares the directory.
if [ -r "$TOP/out/android-boot/Image" ] && [ -r "$TOP/out/android-boot/ramdisk" ]; then
	install -d -m 0755 "$MNT/boot/android"
	for f in Image ramdisk dtb cmdline; do
		[ -r "$TOP/out/android-boot/$f" ] || continue
		install -m 0644 "$TOP/out/android-boot/$f" "$MNT/boot/android/$f"
	done
	echo "make-kali-usb: staged the Android boot image in /boot/android"
fi

# --- matching kernel modules + firmware -------------------------------------
KVER=$KVER_SRC
echo "make-kali-usb: installing modules $KVER"
mkdir -p "$MNT/lib/modules"
cp -a "$TOP/out/modules/lib/modules/$KVER" "$MNT/lib/modules/"
depmod -b "$MNT" "$KVER"

FW=$MNT/lib/firmware
install -D -m 644 "$TOP/downloads/linux-firmware/firmware-6.bin" \
	"$FW/ath10k/QCA6174/hw3.0/firmware-6.bin"
install -D -m 644 "$TOP/downloads/linux-firmware/notice_ath10k_firmware-6.txt" \
	"$FW/ath10k/QCA6174/hw3.0/notice.txt"
install -D -m 644 "$TOP/downloads/linux-firmware/regulatory.db" "$FW/regulatory.db"
install -D -m 644 "$TOP/downloads/linux-firmware/regulatory.db.p7s" "$FW/regulatory.db.p7s"
install -D -m 644 "$TOP/downloads/linux-firmware/a420_pm4.fw" "$FW/qcom/a420_pm4.fw"
install -D -m 644 "$TOP/downloads/linux-firmware/a420_pfp.fw" "$FW/qcom/a420_pfp.fw"

sync
echo
echo "make-kali-usb: done (root filesystem label KALI_ROOT)"
echo "  boot it with: fastboot boot out/boot-kali-rev-10.img   (rev_1.0)"
echo "                fastboot boot out/boot-kali-rev-101.img  (rev_1.01)"
echo "  login: kali / kali   (or root / kali)"
