#!/bin/bash
# Build the aircrack-ng Realtek USB drivers (monitor mode + packet injection)
# against the bullhead kernel and install them into out/modules.
#
# The in-tree rtl8xxxu driver claims the same USB IDs as these two but needs
# external firmware and has no injection support, so it is blacklisted at boot
# by rootfs/usr/share/learn/kali-usb.sh and these take over:
#   - rtl8188eus: RTL8188EU / RTL8188EUS (e.g. TP-Link TL-WN722N v2/v3)
#   - rtl8192eu:  RTL8192EU (many dual-antenna 802.11n sticks)
#
# Sources are vendored as git-archive tarballs in drivers-wifi/ (no .git, no
# build artifacts).  8188eu already carries the Linux 6.12 cfg80211 API fix;
# both embed their firmware, so no /lib/firmware files are required.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
KSRC=$TOP/src/linux-6.12.112-bullhead
KOUT=$TOP/out/kernel
KVER=${1:-$(cat "$KOUT/include/config/kernel.release")}
SRC=$TOP/out/wifi-src
DEST=$TOP/out/modules/lib/modules/$KVER/kernel/drivers/net/wireless/realtek
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-

[ -f "$KOUT/include/config/kernel.release" ] || {
	echo "build-wifi-drivers: build the kernel first (./scripts/build-kernel.sh)" >&2
	exit 1
}

rm -rf "$SRC"
mkdir -p "$SRC" "$DEST"

build_one() { # <tarball-name> <module-name> <dest-subdir>
	local name=$1 mod=$2 sub=$3
	echo "build-wifi-drivers: $mod"
	mkdir -p "$SRC/$name"
	tar -C "$SRC/$name" -xJf "$TOP/drivers-wifi/$name.tar.xz"
	make -C "$SRC/$name" -j"$(nproc)" KSRC="$KSRC" KBUILD_OUTPUT="$KOUT" modules
	install -D -m 644 "$SRC/$name/$mod.ko" "$DEST/$sub/$mod.ko"
	${CROSS_COMPILE}strip --strip-debug "$DEST/$sub/$mod.ko"
}

build_one rtl8188eus 8188eu 8188eu
build_one rtl8192eu 8192eu 8192eu

echo "build-wifi-drivers: installed modules for $KVER:"
for m in "$DEST/8188eu/8188eu.ko" "$DEST/8192eu/8192eu.ko"; do
	modinfo -F name "$m"
done
