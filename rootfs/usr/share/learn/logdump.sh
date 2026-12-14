#!/bin/sh
# One-shot rdinit used only to fetch the previous boot's initramfs log.
#
# TWRP runs an Android 3.10 kernel whose ext4 cannot read the modern Kali
# rootfs (it reports "VFS: Can't find ext4 filesystem"), and its /data is a
# broken dm-crypt mapping, so the log written by kali-usb.sh cannot be read
# from recovery.  This init runs on the real 6.12 kernel instead, mounts the
# Kali root read-only, copies the log into the cache partition (which TWRP
# can mount) together with the current dmesg, and powers off.
#
# Boot it with:  fastboot boot out/boot-logdump.img
# Then boot TWRP and pull /cache/initramfs-debug.log.

exec >/dev/console 2>&1
/bin/busybox --install -s
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc    proc    /proc
mount -t sysfs   sysfs   /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null

echo "logdump: kernel $(uname -r)"
mkdir -p /mnt/kali /mnt/cache

DEV=$(findfs LABEL=KALI_ROOT 2>/dev/null)
[ -n "$DEV" ] || DEV=/dev/mmcblk0p45
echo "logdump: KALI_ROOT is $DEV"
if mount -t ext4 -o ro "$DEV" /mnt/kali 2>/dev/null; then
	echo "logdump: rootfs mounted"
else
	echo "logdump: rootfs mount FAILED"
fi

CACHE=/dev/mmcblk0p40
if mount -t ext4 -o rw "$CACHE" /mnt/cache 2>/dev/null; then
	echo "logdump: cache mounted"
	{
		echo "=== logdump: kernel $(uname -r), KALI_ROOT $DEV ==="
	} > /mnt/cache/logdump-info.txt

	if [ -f /mnt/kali/var/log/initramfs-debug.log ]; then
		cp /mnt/kali/var/log/initramfs-debug.log /mnt/cache/initramfs-debug.log
		echo "logdump: copied initramfs-debug.log ($(wc -c </mnt/cache/initramfs-debug.log) bytes)"
	else
		echo "logdump: NO /var/log/initramfs-debug.log on rootfs" | tee /mnt/cache/logdump-no-log.txt
		ls -la /mnt/kali/var/log /mnt/kali 2>&1 | tee /mnt/cache/logdump-kali-ls.txt
	fi

	# The live dmesg of this boot still shows DWC3 / PHY / ext4 probing.
	dmesg > /mnt/cache/logdump-dmesg.txt 2>&1
	sync
	umount /mnt/cache
	echo "logdump: cache written"
else
	echo "logdump: cache mount FAILED"
fi

umount /mnt/kali 2>/dev/null
echo "logdump: done; powering off in 8 s (boot TWRP to read /cache)"
sleep 8
poweroff -f
