#!/usr/bin/env bash
# build-android-kernel.sh - build the NetHunter Android kernel for bullhead and
# pack it into a flashable Android boot image.
#
#   ./scripts/build-android-kernel.sh              # build + repack
#   ./scripts/build-android-kernel.sh --repack     # reuse Image.gz-dtb
#
# Base: Re4son's NetHunter Oreo branch (Linux 3.10.73, the same base Google
# shipped in OPM7.181205.001).  3.10 is the newest kernel Android 8.1 can use
# on this phone: the vendor HALs, KGSL, camera and modem are built against the
# 3.10 ABI.  The Kali side is a separate, modern kernel (6.12 LTS).
#
# The toolchain is the Google aarch64-linux-android 4.9 GCC (Oreo):
#   git clone --depth 1 -b android-8.1.0_r1 \
#     https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9 \
#     downloads/toolchains/gcc49
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
SRC=${SRC:-$TOP/src/android-3.10-nethunter}
TOOLCHAIN=${TOOLCHAIN:-$TOP/downloads/toolchains/gcc49}
CROSS=$TOOLCHAIN/bin/aarch64-linux-android-
STOCK=${STOCK:-$TOP/out/android-images/boot.img}
OUT=${OUT:-$TOP/out/android-boot-nethunter.img}

die() { echo "build-android-kernel: $*" >&2; exit 1; }

REPACK=0
[ "${1:-}" = "--repack" ] && REPACK=1

[ -d "$SRC" ] || die "kernel source missing: $SRC"
[ -x "${CROSS}gcc" ] || die "toolchain missing: ${CROSS}gcc (see header)"
[ -s "$STOCK" ] || die "stock boot image missing: $STOCK"

cd "$SRC"

# Kernel 3.10 predates GCC 10 (-fno-common) and ships a Python 2 helper.
# Both fixes are idempotent so the script works on a fresh clone.
python3 - "$SRC" <<'PY'
import sys, os
src = sys.argv[1]
p = os.path.join(src, "scripts/gcc-wrapper.py")
s = open(p).read()
s = s.replace('print "error, forbidden warning:", m.group(2)',
              'print("error, forbidden warning:", m.group(2))')
s = s.replace('print args[0] + \':\',e.strerror',
              'print(args[0] + \':\', e.strerror)')
s = s.replace("print 'Is your PATH set correctly?'",
              "print('Is your PATH set correctly?')")
s = s.replace("print ' '.join(args), str(e)",
              "print(' '.join(args), str(e))")
open(p, "w").write(s)
m = os.path.join(src, "Makefile")
t = open(m).read()
old = "HOSTCFLAGS   = -Wall -Wmissing-prototypes -Wstrict-prototypes -O2 -fomit-frame-pointer"
if old + " -fcommon" not in t:
    t = t.replace(old, old + " -fcommon", 1)
    open(m, "w").write(t)
p = os.path.join(src, "drivers/net/wireless/rtl8812au/os_dep/linux/rtw_android.c")
if os.path.exists(p):
    t = open(p).read()
    t = t.replace("wifi_control_data->get_country_code(ccode, 0)",
                  "wifi_control_data->get_country_code(ccode)")
    open(p, "w").write(t)
PY

if [ "$REPACK" -eq 0 ]; then
	export PATH="$TOOLCHAIN/bin:$PATH"
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-android- nethunter_defconfig
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-android- \
		LOCALVERSION=-bullhead-nethunter -j"$(nproc)" Image.gz-dtb
fi

KERNEL=$SRC/arch/arm64/boot/Image.gz-dtb
[ -s "$KERNEL" ] || die "build produced no $KERNEL"

"$TOP/scripts/patch-android-boot.py" "$STOCK" "$OUT" --kernel "$KERNEL"
ls -l "$OUT"
echo "Flash with: fastboot flash boot $OUT"
echo "Then verify: adb shell uname -a   (expect 3.10.73-bullhead-nethunter)"
