#!/bin/bash
# Restore Android on the Nexus 5X from a Google factory image, then install the
# dual-boot Linux menu in the recovery partition.
#
#   ./scripts/restore-android.sh                    # download+use OPM7.181205.001
#   ./scripts/restore-android.sh --factory FILE.zip
#   ./scripts/restore-android.sh --no-download      # use an already extracted zip
#   ./scripts/restore-android.sh --keep-userdata    # do not wipe userdata
#
# WARNING: the default wipes userdata.  An internal Kali install lives there
# and will be lost; the supported layout keeps Kali on USB/SD instead.
#
# The factory zip is ~1.0 GB.  It is downloaded once into downloads/android/.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
DIR=$TOP/downloads/android
FACTORY=$DIR/bullhead-opm7.181205.001-factory-5f189d84.zip
URL=https://dl.google.com/dl/android/aosp/bullhead-opm7.181205.001-factory-5f189d84.zip
DOWNLOAD=1
WIPE=1
REV=
KEEP=0
MENU_FIRST=0

die() { echo "restore-android: $*" >&2; exit 1; }
usage() {
	cat >&2 <<EOF
usage: $0 [--factory FILE.zip] [--no-download] [--keep-userdata] [--rev 10|101] [--keep] [--menu-first] [-y]
  --factory FILE     factory image zip (default: downloads/android/$(
		basename "$FACTORY"))
  --no-download      fail instead of downloading the default zip
  --keep-userdata    do not pass -w to fastboot update (Android may not boot)
  --rev N            board revision for the Linux recovery image
  --keep             use the -keep boot image variant
  --menu-first       disabled (Android cannot run from recovery on this LK)
  -y, --yes          do not ask
EOF
	exit 2
}

YES=0
while [ $# -gt 0 ]; do
	case "$1" in
	--factory) FACTORY=$2; shift 2 ;;
	--no-download) DOWNLOAD=0; shift ;;
	--keep-userdata) WIPE=0; shift ;;
	--rev) REV=$2; shift 2 ;;
	--keep) KEEP=1; shift ;;
	--menu-first) die "--menu-first cannot work on this phone: LK boots the recovery partition in recovery mode and Android (even stock) hangs there. Android must stay in boot; the menu goes in recovery." ;;
	-y|--yes) YES=1; shift ;;
	-h|--help) usage ;;
	*) die "unknown argument $1" ;;
	esac
done

command -v fastboot >/dev/null || die "fastboot not found"
command -v unzip >/dev/null || die "unzip not found"
fastboot devices | grep -q . || die "no fastboot device (hold Power+Volume Down)"

mkdir -p "$DIR"
if [ ! -s "$FACTORY" ]; then
	[ "$DOWNLOAD" -eq 1 ] || die "$FACTORY not found"
	echo "Downloading $(basename "$FACTORY") (~1.0 GB)..."
	curl -L --fail -o "$FACTORY.part" "$URL"
	mv "$FACTORY.part" "$FACTORY"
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
LINUX=$TOP/out/boot-kali-rev-$REV-dualboot$SUF.img
[ -f "$LINUX" ] || die "$LINUX not found; run ./scripts/build-kali-bootimg.sh"

OUT=$TOP/out/android-restore
rm -rf "$OUT"
mkdir -p "$OUT"
echo "Unpacking factory image..."
unzip -q -o "$FACTORY" -d "$OUT"
IMAGEZIP=$(find "$OUT" -maxdepth 2 -name 'image-*.zip' | head -n1)
[ -n "$IMAGEZIP" ] || die "image-*.zip not found in $FACTORY"

cat <<EOF
This will restore Android from:
  $IMAGEZIP
and then flash the dual-boot Linux menu to the recovery partition:
  $LINUX

$( [ "$WIPE" -eq 1 ] && echo "Userdata will be WIPED (internal Kali is lost)." || echo "Userdata is kept (Android may not boot without a data wipe)." )
EOF
if [ "$YES" -ne 1 ]; then
	read -r -p "Type RESTORE to continue: " ans
	[ "$ans" = RESTORE ] || die "aborted"
fi

if [ "$WIPE" -eq 1 ]; then
	fastboot -w update "$IMAGEZIP"
else
	fastboot update "$IMAGEZIP"
fi

# fastboot update ends with a "Rebooting" step; wait until the device is back
# in the bootloader before the two extra flashes below.
for i in $(seq 1 60); do
	fastboot devices 2>/dev/null | grep -q . && break
	sleep 1
done
fastboot devices 2>/dev/null | grep -q . ||
	die "device left fastboot after update; re-enter the bootloader and run: fastboot flash boot out/android-restore/boot-norestore.img; fastboot flash recovery $LINUX"

# Android's stock boot ramdisk starts /system/bin/install-recovery.sh on every
# boot, and that puts the stock recovery back.  Remove the service from the
# boot ramdisk (only the ramdisk changes; system/vendor and dm-verity are
# untouched) so the menu in the recovery partition survives a normal boot.
echo
echo "Patching the Android boot ramdisk (recovery-restore service removed)..."
unzip -p "$IMAGEZIP" boot.img > "$OUT/boot.img"
"$TOP/scripts/patch-android-boot.py" "$OUT/boot.img" "$OUT/boot-norestore.img"

if [ "$MENU_FIRST" -eq 1 ]; then
	MENU=$TOP/out/boot-kali-rev-$REV-bootmenu$SUF.img
	[ -f "$MENU" ] || die "$MENU not found; run ./scripts/build-kali-bootimg.sh"
	echo
	echo "Menu-first layout: menu in boot, Android in recovery."
	fastboot flash boot "$MENU"
	fastboot flash recovery "$OUT/boot-norestore.img"
else
	fastboot flash boot "$OUT/boot-norestore.img"
	echo
	echo "Flashing the Linux boot menu into the recovery partition..."
	fastboot flash recovery "$LINUX"
fi

echo
echo "Done."
echo "  fastboot reboot            -> Android"
echo "  Power+Volume Down -> Recovery, or adb reboot recovery -> Linux menu"
echo "  Kali root filesystem: USB stick/SSD labelled KALI_ROOT."
