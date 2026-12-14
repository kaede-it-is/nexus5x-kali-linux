#!/bin/bash
# Build boot images that switch_root into the Kali rootfs on removable media
# (USB stick/SSD, SD card in a USB reader), a flashed internal partition, or a
# disk the PC serves over the USB cable (kali=nbd).
# Same kernel + appended DTB + initramfs as build-bootimg.sh. Nothing is
# flashed: use `fastboot boot`.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
K=$TOP/out/kernel/arch/arm64/boot

BASE="console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused cma=320M msm.vram=256m msm.allow_vram_carveout=1 consoleblank=0 fbcon=font:TER16x32 arm64.late_cpu_conflicts=warn mitigations=off usbcore.autosuspend=-1 net.ifnames=0 rdinit=/init"
# keep: leave LK's panel state alone on the phones where re-initialising the
# panel leaves it black (see README).
KEEP="panel_lg_bullhead_jd35695b.keep=1"
# kali=nbd: the rootfs is served by the PC over the USB cable
# (tools/kali/nbd-root.sh). net.ifnames=0 keeps the gadget at usb0; fsck over
# NBD is pointless and slow. kali-nbd.sh unbinds fusb301 and forces the
# peripheral role, the same way the proven ubuntu=nbd path does, so the driver
# must be allowed to probe (do not blacklist it).
NBD="kali=nbd net.ifnames=0 fsck.mode=skip"

mk() {  # mk <kernel-with-dtb> <cmdline> <out>
	python3 "$TOP/scripts/mkbootimg.py" \
		--kernel "$1" --ramdisk "$TOP/out/initramfs.cpio.gz" \
		--cmdline "$2" -o "$3"
}

for rev in rev-101 rev-10; do
	img=$TOP/out/Image.gz-dtb-$rev
	cat "$K/Image.gz" "$K/dts/qcom/msm8992-lg-bullhead-$rev-learn.dtb" > "$img"

	mk "$img" "$BASE kali=auto"                             "$TOP/out/boot-kali-$rev.img"
	mk "$img" "$BASE kali=auto $KEEP"                       "$TOP/out/boot-kali-$rev-keep.img"
	mk "$img" "$BASE $NBD $KEEP"                            "$TOP/out/boot-kali-$rev-nbd.img"
	# Dual-boot image for the recovery partition: Android stays in the normal
	# boot partition, this one shows the volume-key menu and starts Kali from
	# USB/SD, internal storage or NBD.  "Boot Android" is a plain reboot.
	# The stick is already inserted at power-on, so a shorter wait is enough.
	mk "$img" "$BASE kali=auto bootmenu KALI_WAIT=60"                    "$TOP/out/boot-kali-$rev-dualboot.img"
	mk "$img" "$BASE kali=auto bootmenu KALI_WAIT=60 $KEEP"              "$TOP/out/boot-kali-$rev-dualboot-keep.img"
	# Menu-first ("Tow-Boot-like") image for the normal boot partition:
	# this menu appears on every power-on.  Android lives in the recovery
	# partition; "Boot Android" writes command=boot-recovery to misc and the
	# patched Android init clears it again (android_on_recovery).
	mk "$img" "$BASE kali=auto bootmenu android_on_recovery KALI_WAIT=60"       "$TOP/out/boot-kali-$rev-bootmenu.img"
	mk "$img" "$BASE kali=auto bootmenu android_on_recovery KALI_WAIT=60 $KEEP" "$TOP/out/boot-kali-$rev-bootmenu-keep.img"
done
