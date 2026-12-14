#!/bin/sh
# wlan-board.sh FIRMWARE_DIR: install the phone's own QCA6174 board data
# (calibration, /vendor/firmware/bdwlan30.bin) as
# FIRMWARE_DIR/ath10k/QCA6174/hw3.0/board.bin, where ath10k looks for it.
#
# It is a vendor file, so no image carries it: every Nexus 5X has it on its
# own vendor partition, mounted here read-only (noload: no journal replay).
# The chip reports PCI subsystem 0000:0000, which board-2.bin has no entry
# for, and the generic board.bin shipped by linux-firmware is not calibrated
# for this phone.  Always overwrite board.bin when the vendor file is
# available: skipping it because a generic board.bin exists was why the
# internal QCA6174 could fail to create wlan0.
DST=$1/ath10k/QCA6174/hw3.0
P=$(grep -l '^PARTNAME=vendor$' /sys/class/block/*/uevent 2>/dev/null | head -n1 | cut -d/ -f5)
[ -n "$P" ] || { echo "wlan-board: no vendor partition"; exit 1; }
M=/run/vendor-ro
mkdir -p "$M" "$DST"
mount -t ext4 -o ro,noload "/dev/$P" "$M" || {
	echo "wlan-board: cannot mount /dev/$P"
	exit 1
}
SRC=$M/firmware/bdwlan30.bin
if [ ! -s "$SRC" ]; then
	echo "wlan-board: /dev/$P has no firmware/bdwlan30.bin"
	umount "$M"
	exit 1
fi
cp "$SRC" "$DST/board.bin" && echo "wlan-board: board.bin from /dev/$P"
umount "$M"
