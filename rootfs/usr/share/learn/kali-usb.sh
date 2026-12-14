#!/bin/sh
# Run by /init for "kali=usb" (or kali=auto/mmc/sd): find the ext4 partition
# labeled KALI_ROOT on a USB stick, SD card, or an internal partition (if you
# flashed it there), mount it, hand over the kernel modules + phone-specific
# firmware, and switch_root into Kali. Exit 1 to stay in BusyBox if there is no
# matching root.
NEWROOT=/newroot

log() { echo "kali-usb: $*"; }

want_dev() {
	[ -b "$1" ] || return 1
	blkid "$1" 2>/dev/null | grep -Eq 'LABEL="KALI_ROOT"|PARTLABEL="KALI_ROOT"' && return 0
	[ -n "$KALI_UUID" ] && blkid "$1" 2>/dev/null | grep -q "UUID=\"$KALI_UUID\"" && return 0
	return 1
}

scan_devs() {
	# Prefer an explicit device, then the medium the boot menu asked for.
	[ -n "$KALI_DEV" ] && [ -b "$KALI_DEV" ] && want_dev "$KALI_DEV" && { echo "$KALI_DEV"; return; }
	if [ "$KALI_MODE" = usb ]; then
		for d in /dev/sd? /dev/sd?? /dev/vd? /dev/vd??; do
			want_dev "$d" || continue
			echo "$d"
			return
		done
		return
	fi
	if [ "$KALI_MODE" = mmc ]; then
		for d in /dev/mmcblk?p* /dev/mmcblk?; do
			want_dev "$d" || continue
			echo "$d"
			return
		done
		return
	fi
	findfs LABEL=KALI_ROOT 2>/dev/null && return
	findfs PARTLABEL=KALI_ROOT 2>/dev/null && return
	[ -n "$KALI_UUID" ] && findfs UUID="$KALI_UUID" 2>/dev/null && return
	for d in /dev/sd? /dev/sd?? /dev/vd? /dev/vd?? /dev/nvme?n?p* \
		/dev/mmcblk?p* /dev/mmcblk?; do
		want_dev "$d" || continue
		echo "$d"
		return
	done
}

# The stick does not exist at init time: the FUSB301 has to see the OTG
# adapter's Rd on CC, switch the port to host, turn VBUS on, then xHCI and
# usb-storage probe. fastboot boot needs the PC cable, and the cable has to be
# swapped for the OTG adapter + stick after the bootloader has loaded the image
# (see KALI.md), so wait long enough that missing the window is impossible.
WAIT=$(sed -n 's/.*KALI_WAIT=\([0-9][0-9]*\).*/\1/p' /proc/cmdline)
[ -n "$WAIT" ] || WAIT=${KALI_WAIT:-300}
KALI_DEV=$(sed -n 's/.*kali_dev=\([^ ]*\).*/\1/p' /proc/cmdline)
KALI_UUID=$(sed -n 's/.*kali_uuid=\([^ ]*\).*/\1/p' /proc/cmdline)
DEV=
i=0
while [ $i -lt "$WAIT" ]; do
	DEV=$(scan_devs)
	[ -n "$DEV" ] && break
	if [ $((i % 15)) -eq 0 ]; then
		ROLE=$(cat /sys/class/typec/port0/data_role 2>/dev/null | head -n1)
		log "waiting for a KALI_ROOT (label/partlabel) on USB or SD: ${i}s/${WAIT}s, type-c host role: ${ROLE:-not switched}"
		log "block devices: $(ls /dev/sd* /dev/mmcblk* 2>/dev/null | tr '\n' ' ')"
	fi
	i=$((i + 1))
	sleep 1
done
[ -n "$DEV" ] || {
	log "no KALI_ROOT partition after ${WAIT} s (USB stick / SD card / flashed partition?)"
	log "type-c data_role: $(cat /sys/class/typec/port0/data_role 2>/dev/null)"
	log "block devices: $(ls /dev/sd* /dev/mmcblk* 2>/dev/null | tr '\n' ' ')"
	exit 1
}
log "Kali root partition: $DEV"

mkdir -p "$NEWROOT"
mount -t ext4 -o rw,noatime "$DEV" "$NEWROOT" || {
	log "cannot mount $DEV (ext4? filesystem labeled KALI_ROOT?)"
	exit 1
}
if [ ! -x "$NEWROOT/sbin/init" ] && [ ! -L "$NEWROOT/sbin/init" ]; then
	log "no /sbin/init on $DEV - is this really a Kali rootfs?"
	umount "$NEWROOT"
	exit 1
fi

# An internal (eMMC) root leaves the USB-C port free to be a device, so make
# the phone show up on the PC as a USB network card. This happens before
# switch_root because the DWC3 controller and the NCM function are built into
# the kernel, while the flashed rootfs may have no matching module tree (and
# therefore no working Wi-Fi) at all. The gadget is kernel state and survives
# the hand-over, so ssh becomes reachable on 172.16.42.1 as soon as the real
# system starts. It is skipped for a USB stick, where the port is the host.
case "$DEV" in
/dev/mmcblk*)
	/usr/share/learn/usb-net-up.sh 172.16.42.1 ||
		log "warning: USB network gadget did not come up"
	;;
esac

# Always sync the initramfs module tree onto the Kali disk.  It used to be
# copied only when /usr/lib/modules/$K did not exist, which meant a build that
# added a driver (the RTL8188EU/RTL8192EU monitor-mode modules, for example)
# never reached a disk that had booted this kernel before.  The tree is a few
# MiB and the matching modules.dep is part of it.
K=$(uname -r)
if [ -d "/lib/modules/$K" ]; then
	log "syncing modules $K to the Kali disk"
	mkdir -p "$NEWROOT/usr/lib/modules/$K"
	cp -a "/lib/modules/$K/." "$NEWROOT/usr/lib/modules/$K/" || exit 1
fi

# QCA6174 calibration is a vendor file that lives on the phone's vendor
# partition; every Nexus 5X has it, so no image carries it.  Always install
# it: the rootfs may contain linux-firmware's generic board.bin, which is not
# calibrated for this phone.
/usr/share/learn/wlan-board.sh "$NEWROOT/usr/lib/firmware" ||
	log "warning: no Wi-Fi calibration (board.bin)"
if [ -s "$NEWROOT/usr/lib/firmware/ath10k/QCA6174/hw3.0/board.bin" ]; then
	install -D -m 0644 "$NEWROOT/usr/lib/firmware/ath10k/QCA6174/hw3.0/board.bin" \
		/lib/firmware/ath10k/QCA6174/hw3.0/board.bin
fi
if [ ! -s "$NEWROOT/usr/lib/firmware/ath10k/QCA6174/hw3.0/firmware-6.bin" ]; then
	install -D -m 0644 /lib/firmware/ath10k/QCA6174/hw3.0/firmware-6.bin \
		"$NEWROOT/usr/lib/firmware/ath10k/QCA6174/hw3.0/firmware-6.bin"
fi
# Adreno 418 microcode (the GPU runs the A420 firmware)
if [ ! -f "$NEWROOT/usr/lib/firmware/qcom/a420_pm4.fw" ]; then
	mkdir -p "$NEWROOT/usr/lib/firmware/qcom"
	cp /lib/firmware/qcom/* "$NEWROOT/usr/lib/firmware/qcom/" 2>/dev/null
fi

# Wi-Fi policy for the real rootfs:
#  - rtl8xxxu is the in-tree Realtek driver.  It claims the same USB IDs as
#    the aircrack-ng 8188eu/8192eu drivers but needs firmware that the image
#    does not carry and cannot inject frames, so keep it from binding first.
#  - load the internal QCA6174 and both monitor-capable RTL drivers at boot;
#    udev would do it on hotplug, but loading them early makes the interfaces
#    visible to NetworkManager and iwconfig immediately.
if mkdir -p "$NEWROOT/etc/modprobe.d" "$NEWROOT/etc/modules-load.d" 2>/dev/null; then
	cat >"$NEWROOT/etc/modprobe.d/bullhead-wifi.conf" <<'EOF'
# In-tree rtl8xxxu conflicts with the injection-capable drivers below.
blacklist rtl8xxxu
# Monitor/injection work best with power saving and USB autosuspend off.
options 8188eu rtw_power_mgnt=0 rtw_enusbss=0
options 8192eu rtw_power_mgnt=0 rtw_enusbss=0
EOF
	cat >"$NEWROOT/etc/modules-load.d/bullhead-wifi.conf" <<'EOF'
cfg80211
ath10k_pci
8188eu
8192eu
EOF
fi
# Keep the monitor-mode helper current even on a rootfs built before it.
if [ -x /usr/local/bin/wifi-monitor ]; then
	install -D -m 0755 /usr/local/bin/wifi-monitor \
		"$NEWROOT/usr/local/bin/wifi-monitor" 2>/dev/null ||
		log "warning: cannot install wifi-monitor"
fi
# Fix airmon-ng's Realtek-vendor monitor vif for airodump-ng/wifite.
if [ -x /usr/local/bin/airmon-ng ]; then
	install -D -m 0755 /usr/local/bin/airmon-ng \
		"$NEWROOT/usr/local/bin/airmon-ng" 2>/dev/null ||
		log "warning: cannot install airmon-ng wrapper"
fi

# sudo uses secure_path, which does not include /usr/local/bin on Debian.
# Install the drop-in for new roots and a /usr/local/sbin link for roots that
# already have an old sudoers file (the link alone is enough).
if [ -f /etc/sudoers.d/90-local-path ]; then
	install -D -m 0440 /etc/sudoers.d/90-local-path \
		"$NEWROOT/etc/sudoers.d/90-local-path" 2>/dev/null ||
		log "warning: cannot install sudo PATH drop-in"
fi
if mkdir -p "$NEWROOT/usr/local/sbin" 2>/dev/null; then
	for h in wifi-monitor airmon-ng waydroid-setup badusb usb-gadget usb-net; do
		[ -x "/usr/local/bin/$h" ] || continue
		ln -sf "/usr/local/bin/$h" "$NEWROOT/usr/local/sbin/$h" 2>/dev/null ||
			log "warning: cannot link $h into /usr/local/sbin"
	done
fi

# Waydroid (Android on this 6.12 kernel) works from the initramfs helper even
# on a stick that was written before Waydroid existed.  The optional first
# boot preparation unit is installed but only runs when /KALI_WAYDROID exists.
if [ -x /usr/local/bin/waydroid-setup ]; then
	install -D -m 0755 /usr/local/bin/waydroid-setup \
		"$NEWROOT/usr/local/bin/waydroid-setup" 2>/dev/null ||
		log "warning: cannot install waydroid-setup"
	if [ -f /etc/systemd/system/waydroid-setup.service ] &&
	   mkdir -p "$NEWROOT/etc/systemd/system/multi-user.target.wants"; then
		install -D -m 0644 /etc/systemd/system/waydroid-setup.service \
			"$NEWROOT/etc/systemd/system/waydroid-setup.service" 2>/dev/null || true
		ln -sf /etc/systemd/system/waydroid-setup.service \
			"$NEWROOT/etc/systemd/system/multi-user.target.wants/waydroid-setup.service"
	fi
fi
# Phosh shows .desktop files from the rootfs; install the app-grid entry.
if [ -f /usr/share/applications/waydroid.desktop ]; then
	install -D -m 0644 /usr/share/applications/waydroid.desktop \
		"$NEWROOT/usr/share/applications/waydroid.desktop" 2>/dev/null || true
fi

# Load the aircrack-ng RTL drivers before switch_root, while udev is not
# running: the adapter (if plugged) binds to them and the in-tree rtl8xxxu
# never gets a chance to claim the same USB IDs.  cfg80211 is loaded first so
# the first modprobe never sees unresolved cfg80211 symbols.  QCA6174/ath10k
# is left to modules-load.d after switch_root, when the rootfs' board.bin is
# in place.
for m in cfg80211 8188eu 8192eu; do
	if modprobe "$m" 2>/dev/null; then
		log "loaded Wi-Fi driver $m"
	else
		log "warning: $m did not load"
	fi
done
if [ -d /sys/class/net ]; then
	log "wireless interfaces: $(for i in /sys/class/net/*; do
		[ -e "$i/phy80211" ] && echo "${i##*/}"; done | tr '\n' ' ')"
fi

# Persist a snapshot of the initramfs stage on the Kali root.  If the USB
# gadget does not enumerate we cannot ssh in, but the log can still be read
# from TWRP (mount userdata -> /data/var/log/initramfs-debug.log) or by
# putting the card in a PC.  This is the only way to see DWC3 / role-switch
# / configfs messages without a UART.
DBG="$NEWROOT/var/log/initramfs-debug.log"
if mkdir -p "$NEWROOT/var/log" 2>/dev/null; then
	{
		echo "=== initramfs debug: kernel $(uname -r) root $DEV ==="
		echo "--- /proc/cmdline"
		cat /proc/cmdline 2>&1
		echo "--- dmesg"
		dmesg 2>&1
		echo "--- /sys/class/udc"
		ls -l /sys/class/udc 2>&1
		for u in /sys/class/udc/*; do
			[ -e "$u" ] || continue
			echo "udc ${u##*/}: state=$(cat "$u/state" 2>&1) role=$(cat "$u/role" 2>&1)"
		done
		echo "--- role / typec"
		for f in /sys/class/usb_role/*/role /sys/class/typec/port*/data_role; do
			[ -e "$f" ] && echo "$f=$(cat "$f" 2>&1)"
		done
		echo "--- gadget tree"
		find /sys/kernel/config/usb_gadget -maxdepth 4 2>&1
		echo "--- gadget UDC"
		cat /sys/kernel/config/usb_gadget/bullhead-net/UDC 2>&1
		echo "--- network interfaces"
		ip -br addr 2>&1 || ifconfig -a 2>&1
	} >"$DBG" 2>&1
	chmod 644 "$DBG" 2>/dev/null
	sync
	log "wrote $DBG"
fi

# No RTC: the clock starts in 1970. Kali's systemd-timesyncd fixes it once
# Wi-Fi is up, so nothing to do here.
umount /tmp 2>/dev/null
for m in dev proc sys run; do
	mkdir -p "$NEWROOT/$m"
	mount --move "/$m" "$NEWROOT/$m" || exit 1
done
log "switching to Kali on $DEV"
# /init (PID 1) runs switch_root for us: this script is a child process, and
# switch_root refuses to run as anything but PID 1.
exit 0
