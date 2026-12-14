#!/bin/sh
# One-shot rdinit: bring up the USB gadget, capture everything relevant, save
# the report to the (unused, wiped) Android system partition, and — if the PC
# never attached — set the bootloader message to recovery so the next boot is
# TWRP, where the report can be pulled with adb.
#
# Boot with:  fastboot boot out/boot-usbdiag.img
#
# The system partition is ext4 and TWRP mounts it, unlike the modern Kali
# rootfs which TWRP's 3.10 ext4 cannot read.
exec >/dev/console 2>&1
/bin/busybox --install -s
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc     proc     /proc 2>/dev/null
mount -t sysfs    sysfs    /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
mkdir -p /sys/kernel/config
mount -t configfs configfs /sys/kernel/config 2>/dev/null

echo "usbdiag: kernel $(uname -r), trying gadget..."
/usr/share/learn/usb-net-up.sh 172.16.42.1
echo "usbdiag: usb-net-up rc=$?"

# Wait for the PC to attach the NCM link.
i=0
while [ "$i" -lt 45 ]; do
	[ "$(cat /sys/class/net/usb0/carrier 2>/dev/null)" = 1 ] && break
	i=$((i + 1))
	sleep 1
done
CARRIER=$(cat /sys/class/net/usb0/carrier 2>/dev/null)
echo "usbdiag: carrier=${CARRIER:-none} after ${i}s"

# --- collect ---------------------------------------------------------------
REPORT=/tmp/usbdiag.txt
{
	echo "=== bullhead usbdiag: kernel $(uname -r) ==="
	echo "carrier=${CARRIER:-none} waited=${i}s"
	echo "cmdline: $(cat /proc/cmdline)"
	echo
	echo "---- /sys/class/udc ----"
	ls -l /sys/class/udc 2>&1
	for u in /sys/class/udc/*; do
		[ -e "$u" ] || continue
		echo "  ${u##*/}: state=$(cat "$u/state" 2>&1) role=$(cat "$u/role" 2>&1)"
	done
	echo "---- role / typec ----"
	ls -l /sys/class/usb_role 2>&1
	for f in /sys/class/usb_role/*/role /sys/class/typec/port*/data_role; do
		[ -e "$f" ] && echo "  $f=$(cat "$f" 2>&1)"
	done
	echo "---- gadget tree ----"
	find /sys/kernel/config/usb_gadget -maxdepth 4 2>&1
	echo "---- gadget UDC ----"
	cat /sys/kernel/config/usb_gadget/bullhead-net/UDC 2>&1
	echo "---- network ----"
	ip -br addr 2>&1
	echo "---- dmesg: usb ----"
	dmesg 2>&1 | grep -iE 'dwc3|fusb301|usb_role|role switch|drd|udc|configfs|gadget|phy|usb3|usb 1-' | tail -60
	echo "---- dmesg: last 40 ----"
	dmesg 2>&1 | tail -40
} >"$REPORT" 2>&1

# Previous Kali boot's initramfs report, if the rootfs mounts.
mkdir -p /mnt/kali
if mount -t ext4 -o ro "$(findfs LABEL=KALI_ROOT 2>/dev/null || echo /dev/mmcblk0p45)" /mnt/kali 2>/dev/null; then
	if [ -f /mnt/kali/var/log/initramfs-debug.log ]; then
		{
			echo
			echo "================ previous Kali boot ================"
			cat /mnt/kali/var/log/initramfs-debug.log
		} >>"$REPORT"
	fi
	umount /mnt/kali 2>/dev/null
fi

# Save where TWRP can read it (system is unused after the Android wipe).
SAVED=
for part in /dev/mmcblk0p41 /dev/mmcblk0p40; do
	[ -b "$part" ] || continue
	mkdir -p /mnt/save
	for opt in rw rw,noload; do
		mount -t ext4 -o "$opt" "$part" /mnt/save 2>/dev/null || continue
		cp "$REPORT" /mnt/save/usbdiag.log 2>/dev/null &&
			cp "$REPORT" /mnt/save/initramfs-debug.log 2>/dev/null &&
			SAVED=$part
		sync
		umount /mnt/save 2>/dev/null
		[ -n "$SAVED" ] && break
	done
	[ -n "$SAVED" ] && break
done
echo "usbdiag: report saved to ${SAVED:-NOWHERE}"

echo
cat "$REPORT"
echo
echo "================================================="

if [ "$CARRIER" = 1 ]; then
	echo "usbdiag: PC attached; staying up 600 s (telnet 172.16.42.1)"
	sleep 600
	poweroff -f
fi

# No PC link: ask the bootloader to start recovery (TWRP) on the next reset,
# so the report can be pulled without any buttons if adb is up.
MISC=
for b in /sys/class/block/mmcblk0p*; do
	[ -e "$b/uevent" ] || continue
	[ "$(sed -n 's/^PARTNAME=//p' "$b/uevent")" = misc ] && MISC=/dev/${b##*/}
done
echo "usbdiag: misc=${MISC:-none}"
if [ -n "$MISC" ] && [ -b "$MISC" ]; then
	# struct bootloader_message { char command[32]; ... }
	dd if=/dev/zero of="$MISC" bs=32 count=1 conv=notrunc 2>/dev/null
	printf 'boot-recovery' | dd of="$MISC" bs=1 seek=0 conv=notrunc 2>/dev/null
	sync
	echo "usbdiag: bootloader message set to recovery"
fi

echo "usbdiag: rebooting in 10 s"
sleep 10
reboot -f
