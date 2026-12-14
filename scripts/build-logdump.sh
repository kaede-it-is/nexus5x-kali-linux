#!/bin/bash
# Build the one-shot "logdump" boot image.  It uses the normal initramfs but
# runs usr/share/learn/logdump.sh as PID 1 instead of /init, so it does not
# try to start Kali: it copies the previous boot's initramfs log into the
# cache partition and powers off.  Boot it with `fastboot boot`.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
K=$TOP/out/kernel/arch/arm64/boot

cat "$K/Image.gz" "$K/dts/qcom/msm8992-lg-bullhead-rev-10-learn.dtb" \
	> "$TOP/out/Image.gz-dtb-rev-10"

python3 "$TOP/scripts/mkbootimg.py" \
	--kernel "$TOP/out/Image.gz-dtb-rev-10" \
	--ramdisk "$TOP/out/initramfs.cpio.gz" \
	--cmdline "console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused cma=320M msm.vram=256m msm.allow_vram_carveout=1 consoleblank=0 fbcon=font:TER16x32 arm64.late_cpu_conflicts=warn mitigations=off usbcore.autosuspend=-1 net.ifnames=0 panel_lg_bullhead_jd35695b.keep=1 rdinit=/usr/share/learn/logdump.sh" \
	-o "$TOP/out/boot-logdump.img"
ls -l "$TOP/out/boot-logdump.img"
