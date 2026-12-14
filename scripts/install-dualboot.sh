#!/bin/bash
# Install the "secondary bootloader" dual-boot layout:
#
#   boot     -> Android (stock boot image, normal power-on)
#   recovery -> this project's Linux kernel + initramfs menu
#
# Power on normally and Android starts.  Power + Volume Down -> Recovery, or
# `adb reboot recovery` from Android, and the menu offers Kali from USB/SD,
# Kali from internal storage, Kali over the USB cable (NBD), Fastboot and
# Android.  Nothing on Android's system/vendor/userdata is touched.
#
#   ./scripts/install-dualboot.sh                 # flash recovery only
#   ./scripts/install-dualboot.sh --boot          # RAM-boot once, no flashing
#   ./scripts/install-dualboot.sh --rev 101
#   ./scripts/install-dualboot.sh --stock-recovery twrp.img
#
# TWRP cannot share the 32 MiB recovery partition with the menu.  Keep it in
# /cache and use the menu's "Recovery tools (TWRP)" entry:
#   ./scripts/stage-twrp.sh
#
# Android restores the stock recovery on every boot (service flash_recovery ->
# /system/bin/install-recovery.sh in the boot ramdisk).  Use --patch-boot to
# remove that service from a boot image extracted from the factory package
# (out/android-images/boot.img), otherwise the menu disappears after the next
# normal Android boot.
#
# To restore Android from a factory image (this erases userdata, including an
# internal Kali install), use scripts/restore-android.sh.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)

REV=
BOOT_ONLY=0
KEEP=0
STOCK=
YES=0
PATCH_BOOT=0

die() { echo "install-dualboot: $*" >&2; exit 1; }
usage() {
	cat >&2 <<EOF
usage: $0 [--rev 10|101] [--boot] [--keep] [--patch-boot] [--stock-recovery FILE] [-y]
  --rev N            board revision (default: ask fastboot)
  --boot             fastboot boot the image once instead of flashing it
  --keep             use the -keep variant (panel re-init workaround)
  --patch-boot       remove Android's recovery-restore service from the boot
                     ramdisk (uses out/android-images/boot.img)
  --stock-recovery F restore FILE to the recovery partition and exit
  -y, --yes          do not ask
EOF
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
	--rev) REV=$2; shift 2 ;;
	--boot) BOOT_ONLY=1; shift ;;
	--keep) KEEP=1; shift ;;
	--patch-boot) PATCH_BOOT=1; shift ;;
	--menu-first) die "--menu-first cannot work on this phone: LK boots the recovery partition in recovery mode and Android (even stock) hangs there. Android must stay in boot; the menu goes in recovery." ;;
	--stock-recovery) STOCK=$2; shift 2 ;;
	-y|--yes) YES=1; shift ;;
	-h|--help) usage ;;
	*) die "unknown argument $1" ;;
	esac
done

command -v fastboot >/dev/null || die "fastboot not found"
fastboot devices | grep -q . || die "no fastboot device (hold Power+Volume Down)"

if [ -n "$STOCK" ]; then
	[ -f "$STOCK" ] || die "$STOCK not found"
	fastboot flash recovery "$STOCK"
	echo "Recovery restored. Normal boot (Android) is unchanged."
	exit 0
fi

if [ -z "$REV" ]; then
	HW=$(fastboot getvar version-hardware 2>&1 | sed -n 's/.*version-hardware: *//p' | head -n1)
	case "$HW" in
	*1.01*) REV=101 ;;
	*1.0*) REV=10 ;;
	*) die "cannot determine board revision ($HW); pass --rev 10 or --rev 101" ;;
	esac
fi
SUF=
[ "$KEEP" -eq 1 ] && SUF=-keep
IMG=$TOP/out/boot-kali-rev-$REV-dualboot$SUF.img
[ -f "$IMG" ] || die "$IMG not found; run ./scripts/build-kali-bootimg.sh"

cat <<EOF
Dual-boot layout:
  boot     Android (unchanged)
  recovery Linux + boot menu ($IMG)

Normal power-on: Android.
Recovery / adb reboot recovery: Linux boot menu.
Kali root filesystem: USB stick/SSD labelled KALI_ROOT (or internal install).
EOF
if [ "$YES" -ne 1 ] && [ "$BOOT_ONLY" -eq 0 ]; then
	if [ "$PATCH_BOOT" -eq 1 ]; then
		read -r -p "Flash the patched Android boot image and recovery? [y/N] " ans
	else
		read -r -p "Flash recovery? [y/N] " ans
	fi
	[ "$ans" = y ] || [ "$ans" = Y ] || die "aborted"
fi

if [ "$BOOT_ONLY" -eq 1 ]; then
	echo "Booting the image once (RAM only): $IMG"
	fastboot boot "$IMG"
else
	if [ "$PATCH_BOOT" -eq 1 ]; then
		SRC=$TOP/out/android-images/boot.img
		[ -f "$SRC" ] || die "$SRC not found (extract the factory image first)"
		echo "Patching the boot ramdisk (removing flash_recovery)..."
		"$TOP/scripts/patch-android-boot.py" "$SRC" \
			"$TOP/out/android-boot-norestore.img"
		fastboot flash boot "$TOP/out/android-boot-norestore.img"
	else
		echo "NOTE: stock Android restores the stock recovery on every boot."
		echo "      Use --patch-boot (or scripts/restore-android.sh) to stop it;"
		echo "      see the dual-boot section of KALI.md."
	fi
	fastboot flash recovery "$IMG"
	echo
	echo "Done. Reboot to Android with: fastboot reboot"
	echo "Boot the menu with: fastboot reboot recovery   (or Power+Volume Down -> Recovery)"
fi
