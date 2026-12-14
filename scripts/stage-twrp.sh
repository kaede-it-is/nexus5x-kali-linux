#!/usr/bin/env bash
# stage-twrp.sh - put TWRP and the boot menu into /cache so the menu can
# switch to TWRP on demand and TWRP can switch back.
#
# Run this with the phone connected and Android running:
#
#   ./scripts/stage-twrp.sh
#
# It boots the TWRP image with `fastboot boot` (nothing is flashed yet), which
# gives a root adb shell, copies the two images into /cache, then reboots to
# Android.  Afterwards "Recovery tools (TWRP)" in the boot menu writes
# /cache/twrp.img over the recovery partition and boots it.  In TWRP use
# Install -> Install Image -> /cache/menu.img -> Recovery to come back.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
TWRP=${TWRP:-$TOP/downloads/twrp/twrp-3.7.0_9-0-bullhead.img}
MENU=${MENU:-$TOP/out/boot-kali-rev-10-dualboot-keep.img}

die() { echo "stage-twrp: $*" >&2; exit 1; }

[ -s "$TWRP" ] || die "missing TWRP image: $TWRP"
[ -s "$MENU" ] || die "missing menu image: $MENU (run scripts/build-kali-bootimg.sh)"

if timeout 3 adb devices | awk 'NR>1 && $2=="device"{f=1} END{exit !f}'; then
	echo "Rebooting to the bootloader..."
	adb reboot bootloader
fi
for _ in $(seq 1 30); do
	timeout 3 fastboot devices | grep -q . && break
	sleep 2
done
timeout 3 fastboot devices | grep -q . || die "phone is not in fastboot mode"

echo "Booting TWRP temporarily (nothing is flashed)..."
fastboot boot "$TWRP" >/dev/null || die "fastboot boot failed"

echo -n "Waiting for TWRP adb"
for _ in $(seq 1 60); do
	if timeout 3 adb devices | awk 'NR>1 && $2=="recovery"{f=1} END{exit !f}'; then
		break
	fi
	echo -n "."
	sleep 2
done
echo
timeout 5 adb devices | grep -q recovery || die "TWRP adb did not appear"

echo "Copying images to /cache (phone side)..."
adb push "$TWRP" /cache/twrp.img
adb push "$MENU" /cache/menu.img
adb shell sync
adb shell ls -l /cache/twrp.img /cache/menu.img

echo "Rebooting to Android..."
adb reboot
sleep 5
echo "Done. The boot menu (recovery) can now start TWRP from /cache."
