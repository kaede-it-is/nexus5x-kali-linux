#!/bin/bash
# Optional, DESTRUCTIVE internal install: write the Kali bare-ext4 image to the
# Nexus 5X's userdata partition. Android's boot/system partitions are not
# touched, but Android user data is erased (Android factory-resets the next
# time it boots). This is not the normal USB/SD path.
#
#   ./scripts/flash-kali-internal.sh --image out/kali-bullhead.img
#   ./scripts/flash-kali-internal.sh --boot        # also make Kali the default
#   ./scripts/flash-kali-internal.sh --restore-boot android-boot.img
#
# Requires the phone in fastboot mode and a reasonably recent fastboot.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)

IMAGE=$TOP/out/kali-bullhead.img
REV=
FLASH_BOOT=0
RESTORE=
YES=0

die() { echo "flash-kali-internal: $*" >&2; exit 1; }
usage() {
	cat >&2 <<EOF
usage: $0 [--image FILE] [--rev 10|101] [--boot] [--restore-boot FILE] [-y]
  --image FILE       bare ext4 image (default out/kali-bullhead.img)
  --rev 10|101       board revision (default: read from fastboot)
  --boot             also flash the Kali boot image (Android won't boot)
  --restore-boot F   flash an Android boot image and exit
  -y, --yes          do not ask for confirmation
EOF
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
	--image) IMAGE=$2; shift 2 ;;
	--rev) REV=$2; shift 2 ;;
	--boot) FLASH_BOOT=1; shift ;;
	--restore-boot) RESTORE=$2; shift 2 ;;
	-y|--yes) YES=1; shift ;;
	-h|--help) usage ;;
	*) die "unknown argument $1" ;;
	esac
done

command -v fastboot >/dev/null || die "fastboot not found"
fastboot devices | grep -q . || die "no fastboot device (run: adb reboot bootloader)"

if [ -n "$RESTORE" ]; then
	[ -f "$RESTORE" ] || die "$RESTORE not found"
	echo "Restoring Android boot image: $RESTORE"
	fastboot flash boot "$RESTORE"
	echo "Done. Reboot with: fastboot reboot"
	exit 0
fi

[ -f "$IMAGE" ] || die "$IMAGE not found (build or write it first)"

if [ -z "$REV" ]; then
	HW=$(fastboot getvar version-hardware 2>&1 | sed -n 's/.*version-hardware: *//p' | head -n1)
	case "$HW" in
	*1.01*) REV=101 ;;
	*1.0*) REV=10 ;;
	*) die "cannot determine board revision ($HW); pass --rev 10 or --rev 101" ;;
	esac
fi
BOOT=$TOP/out/boot-kali-rev-$REV.img
[ -f "$BOOT" ] || die "$BOOT not found; run ./scripts/build-kali-bootimg.sh"

PSIZE=$(fastboot getvar partition-size:userdata 2>&1 | sed -n 's/.*partition-size:userdata: *//p' | head -n1)
[ -n "$PSIZE" ] || die "cannot read userdata partition size"
ISIZE=$(stat -c %s "$IMAGE")
# fastboot prints the size in hex (with or without 0x).
PBYTES=$((PSIZE))
[ "$PBYTES" -ge "$ISIZE" ] || die "image is $ISIZE bytes but userdata is only $PBYTES"

cat <<EOF
This will ERASE the userdata partition and write:
  $IMAGE ($(du -h "$IMAGE" | cut -f1))
Board revision: $REV
Boot image:     $BOOT
Android user data will be lost. Android system partitions are not touched.
EOF
if [ "$YES" -ne 1 ]; then
	read -r -p "Type ERASE to continue: " ans
	[ "$ans" = ERASE ] || die "aborted"
fi

fastboot flash userdata "$IMAGE"

if [ "$FLASH_BOOT" -eq 1 ]; then
	echo
	echo "Flashing the Kali boot image. Keep an Android boot image for restore."
	fastboot flash boot "$BOOT"
fi

echo
echo "Done. Boot Kali now with: fastboot boot $BOOT"
echo "If you flashed the boot image, 'fastboot reboot' also starts Kali."
echo "Kali finds the root filesystem by the KALI_ROOT label on userdata."
