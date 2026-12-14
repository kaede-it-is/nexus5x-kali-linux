#!/bin/bash
# Build mainline Linux for the Nexus 5X (and for QEMU "virt": same Image).
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
KSRC=$TOP/src/linux-6.12.112-bullhead
KOUT=$TOP/out/kernel
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-

# kernel.org 6.12.112 + patches/ (display, SMP), regenerated each build.
"$TOP/scripts/prepare-kernel.sh"

# Our device trees live outside the kernel tree; drop them in at build time.
cp "$TOP"/dts/*.dts* "$KSRC/arch/arm64/boot/dts/qcom/"

mkdir -p "$KOUT"
make -C "$KSRC" O="$KOUT" defconfig
"$KSRC/scripts/kconfig/merge_config.sh" -m -O "$KOUT" "$KOUT/.config" "$TOP/scripts/kernel.config"
make -C "$KSRC" O="$KOUT" olddefconfig
make -C "$KSRC" O="$KOUT" -j"$(nproc)" Image.gz
for rev in rev-101 rev-10; do
	make -C "$KSRC" O="$KOUT" qcom/msm8992-lg-bullhead-$rev-learn.dtb
done
# Only the modules the initramfs carries (defconfig's other =m are not built),
# installed with their modules.dep into out/modules.
MODS="lib/crypto/libarc4.ko net/rfkill/rfkill.ko net/wireless/cfg80211.ko net/mac80211/mac80211.ko
	lib/crc-ccitt.ko
	drivers/net/wireless/ath/ath.ko drivers/net/wireless/ath/ath10k/ath10k_core.ko
	drivers/net/wireless/ath/ath10k/ath10k_pci.ko
	drivers/net/wireless/ath/ath9k/ath9k_hw.ko drivers/net/wireless/ath/ath9k/ath9k_common.ko
	drivers/net/wireless/ath/ath9k/ath9k_htc.ko
	drivers/net/wireless/realtek/rtl8xxxu/rtl8xxxu.ko
	drivers/net/wireless/mediatek/mt7601u/mt7601u.ko
	drivers/net/wireless/ralink/rt2x00/rt2x00lib.ko
	drivers/net/wireless/ralink/rt2x00/rt2x00usb.ko
	drivers/net/wireless/ralink/rt2x00/rt2800lib.ko
	drivers/net/wireless/ralink/rt2x00/rt2800usb.ko
	drivers/net/wireless/realtek/rtl818x/rtl8187/rtl8187.ko
	drivers/misc/eeprom/eeprom_93cx6.ko
	drivers/net/wireless/ath/carl9170/carl9170.ko
	drivers/net/wireless/zydas/zd1211rw/zd1211rw.ko
	drivers/net/wireless/ath/ath10k/ath10k_usb.ko
	drivers/net/wireless/mediatek/mt76/mt76.ko
	drivers/net/wireless/mediatek/mt76/mt76-usb.ko
	drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko
	drivers/net/wireless/mediatek/mt76/mt76x02-lib.ko
	drivers/net/wireless/mediatek/mt76/mt76x02-usb.ko
	drivers/net/wireless/mediatek/mt76/mt76x0/mt76x0-common.ko
	drivers/net/wireless/mediatek/mt76/mt76x0/mt76x0u.ko
	drivers/net/wireless/mediatek/mt76/mt76x2/mt76x2-common.ko
	drivers/net/wireless/mediatek/mt76/mt76x2/mt76x2u.ko
	drivers/net/wireless/mediatek/mt76/mt792x-lib.ko
	drivers/net/wireless/mediatek/mt76/mt792x-usb.ko
	drivers/net/wireless/mediatek/mt76/mt7921/mt7921-common.ko
	drivers/net/wireless/mediatek/mt76/mt7921/mt7921u.ko	drivers/net/wireless/realtek/rtw88/rtw88_core.ko
	drivers/net/wireless/realtek/rtw88/rtw88_usb.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8822b.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8822bu.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8821c.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8821cu.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8723x.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8723d.ko
	drivers/net/wireless/realtek/rtw88/rtw88_8723du.ko
	drivers/usb/class/cdc-acm.ko
	drivers/usb/serial/usbserial.ko
	drivers/usb/serial/ftdi_sio.ko
	drivers/usb/serial/pl2303.ko
	drivers/usb/serial/cp210x.ko
	drivers/usb/serial/ch341.ko
	drivers/media/v4l2-core/v4l2-cci.ko
	drivers/media/common/uvc.ko
	drivers/media/common/videobuf2/videobuf2-vmalloc.ko
	drivers/media/i2c/ov5693.ko
	drivers/media/usb/uvc/uvcvideo.ko"
make -C "$KSRC" O="$KOUT" -j"$(nproc)" $MODS
KVER=$(cat "$KOUT/include/config/kernel.release")
rm -rf "$TOP/out/modules"
mkdir -p "$TOP/out/modules/lib/modules/$KVER/kernel"
for m in $MODS; do
	install -D -m 644 "$KOUT/$m" "$TOP/out/modules/lib/modules/$KVER/kernel/$m"
	${CROSS_COMPILE}strip --strip-debug "$TOP/out/modules/lib/modules/$KVER/kernel/$m"
done
# Realtek USB adapters: aircrack-ng drivers with monitor mode and injection.
# They conflict with the in-tree rtl8xxxu, which is blacklisted at boot in
# rootfs/usr/share/learn/kali-usb.sh.
"$TOP/scripts/build-wifi-drivers.sh" "$KVER"
# no full modules_install here, so give depmod the lists it expects
touch "$TOP/out/modules/lib/modules/$KVER"/modules.{order,builtin,builtin.modinfo}
depmod -b "$TOP/out/modules" "$KVER"
# a dependency that is =m but not in MODS would be missing on the phone
for m in $MODS; do
	for d in $(modinfo -F depends "$KOUT/$m" | tr , ' '); do
		grep -q "/$d.ko" <<<"$MODS" || echo "WARNING: $m needs $d.ko, not in MODS"
	done
done
# Show any fragment option that did not stick (missing dependency). A disabled
# option may also vanish from .config entirely, which is fine.
grep -E '^CONFIG_' "$TOP/scripts/kernel.config" | while read -r opt; do
	grep -qxF "$opt" "$KOUT/.config" || echo "WARNING: not set: $opt"
done
sed -nE 's/^# (CONFIG_[A-Z0-9_]+) is not set/\1/p' "$TOP/scripts/kernel.config" | while read -r opt; do
	if grep -q "^$opt=[ym]" "$KOUT/.config"; then echo "WARNING: still enabled: $opt"; fi
done
# LK (aboot) loads a 64-bit kernel at 0x80000 and the DTB at 0x1e00000.
# The arm64 Image header (offset 16) holds the full in-memory size incl. BSS.
size=$(od -An -t u8 -j 16 -N 8 "$KOUT/arch/arm64/boot/Image" | tr -d ' ')
printf 'kernel image_size: %d bytes (%d MiB), limit %d\n' "$size" $((size >> 20)) $((0x1e00000 - 0x80000))
[ "$size" -lt $((0x1e00000 - 0x80000)) ] || echo "WARNING: kernel overlaps LK's DTB/ramdisk area"
ls -la "$KOUT/arch/arm64/boot/Image.gz" "$KOUT"/arch/arm64/boot/dts/qcom/*learn.dtb
