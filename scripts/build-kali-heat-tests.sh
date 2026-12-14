#!/bin/bash
# Experimental boot images that drop the legacy "keep what LK left on" flags.
#
# The real display driver now owns the panel, its clocks, regulators and the
# MDSS GDSC, so these flags may no longer be needed.  Boot one image at a
# time and compare idle temperature and whether the panel still comes up.
#
#   keep        = current known-good command line (all three flags)
#   noreg       = drop regulator_ignore_unused
#   nopd        = drop pd_ignore_unused
#   noclk       = drop clk_ignore_unused
#   nolegacy    = drop all three
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
K=$TOP/out/kernel/arch/arm64/boot

BASE="console=tty0 earlycon cma=320M msm.vram=256m msm.allow_vram_carveout=1 consoleblank=0 fbcon=font:TER16x32 arm64.late_cpu_conflicts=warn mitigations=off usbcore.autosuspend=-1 net.ifnames=0 rdinit=/init kali=auto panel_lg_bullhead_jd35695b.keep=1"

cat "$K/Image.gz" "$K/dts/qcom/msm8992-lg-bullhead-rev-10-learn.dtb" > "$TOP/out/Image.gz-dtb-rev-10"

build() {
	local name=$1 flags=$2
	python3 "$TOP/scripts/mkbootimg.py" \
		--kernel "$TOP/out/Image.gz-dtb-rev-10" \
		--ramdisk "$TOP/out/initramfs.cpio.gz" \
		--cmdline "$flags $BASE" \
		-o "$TOP/out/boot-kali-rev-10-keep-$name.img"
}

build noreg    "clk_ignore_unused pd_ignore_unused"
build nopd     "clk_ignore_unused regulator_ignore_unused"
build noclk    "pd_ignore_unused regulator_ignore_unused"
build nolegacy ""
ls -l "$TOP"/out/boot-kali-rev-10-keep-*.img
