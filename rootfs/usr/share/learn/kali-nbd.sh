#!/bin/sh
# Run by /init for "kali=nbd": boot the Kali rootfs that this PC serves over
# the USB network (tools/kali/nbd-root.sh: qemu-nbd exporting "kali" on
# 172.16.42.2:10809), instead of a USB stick, SD card or internal partition.
# Nothing on the phone's storage is used; a reboot returns to Android. Exit 1
# to stay in BusyBox instead.
#
# This is the same hand-over as kali-usb.sh (rootfs/usr/share/learn/kali-usb.sh)
# but the block device is /dev/nbd0 instead of a local disk, so the phone can
# run Kali with the phone and the PC connected by one USB cable: no OTG swap.
NEWROOT=/newroot

log() { echo "kali-nbd: $*"; }

UDC=
for i in $(seq 1 60); do
	UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
	[ -n "$UDC" ] && break
	sleep 1
done
[ -n "$UDC" ] || { log "no USB device controller"; exit 1; }
log "gadget on $UDC"

# A warm reboot can leave the FUSB301 Type-C chip in the previous OTG/host
# state, so the NCM gadget never reaches the PC. Give the i2c driver time to
# probe, drop it (which also turns the OTG boost off), then force the
# controller to peripheral for this boot.
sleep 2
for d in /sys/bus/i2c/drivers/fusb301/*-*; do
	[ -e "$d" ] || continue
	echo "${d##*/}" > /sys/bus/i2c/drivers/fusb301/unbind 2>/dev/null
done
for r in /sys/class/usb_role/*/role; do
	[ -e "$r" ] && echo device > "$r" 2>/dev/null
done
for i in $(seq 1 30); do
	/usr/share/learn/usb-gadget.sh "$UDC" && break
	for r in /sys/class/usb_role/*/role; do
		[ -e "$r" ] && echo device > "$r" 2>/dev/null
	done
	sleep 1
done
ifconfig lo 127.0.0.1 up
for i in $(seq 1 30); do
	[ -e /sys/class/net/usb0 ] && break
	sleep 1
done
# The phone is 172.16.42.1 and hands the PC 172.16.42.2 (rootfs/etc/udhcpd.conf).
ifconfig usb0 172.16.42.1 netmask 255.255.255.0 up || true
udhcpd /etc/udhcpd.conf

# nbd-client -p reconnects if the link drops, but the first connect still fails
# while the PC has no USB address yet: keep starting it until the disk appears.
log "waiting for the PC's Kali disk (tools/kali/nbd-root.sh)"
for i in $(seq 1 600); do
	[ "$(cat /sys/block/nbd0/size 2>/dev/null)" -gt 0 ] 2>/dev/null && break
	pidof nbd-client >/dev/null || nbd-client -p -N kali 172.16.42.2 10809 /dev/nbd0
	[ $((i % 10)) -eq 0 ] && \
		log "${i}s role=$(cat /sys/class/usb_role/*/role 2>/dev/null) udc=$(cat /sys/class/udc/*/state 2>/dev/null) carrier=$(cat /sys/class/net/usb0/carrier 2>/dev/null)"
	sleep 1
done
[ "$(cat /sys/block/nbd0/size 2>/dev/null)" -gt 0 ] 2>/dev/null || {
	log "no disk after 600 s"; nbd-client -d /dev/nbd0; exit 1; }

# No RTC: take the PC's clock (tools/ubuntu/usb-proxy.py), or journald and
# systemd-timesyncd start from 1970.
T=$(wget -q -T 3 -O- http://172.16.42.2:3128/time 2>/dev/null) && \
	date -u -s "@$T" >/dev/null

mkdir -p "$NEWROOT"
mount -t ext4 -o rw,noatime /dev/nbd0 "$NEWROOT" || {
	log "cannot mount /dev/nbd0 (ext4?)"; exit 1; }
if [ ! -x "$NEWROOT/sbin/init" ] && [ ! -L "$NEWROOT/sbin/init" ]; then
	log "no /sbin/init on /dev/nbd0 - is this really a Kali rootfs?"
	umount "$NEWROOT"; exit 1
fi

# The disk should carry the matching modules, but if it was built for another
# kernel revision the initramfs ones are the only ones that fit.
K=$(uname -r)
if [ ! -d "$NEWROOT/usr/lib/modules/$K" ]; then
	log "copying modules $K to the Kali disk"
	mkdir -p "$NEWROOT/usr/lib/modules"
	cp -a "/lib/modules/$K" "$NEWROOT/usr/lib/modules/" || exit 1
fi

# QCA6174 calibration lives on the phone's vendor partition and no image
# carries it; the Adreno 418 microcode may be missing on an older disk.
if [ ! -s "$NEWROOT/usr/lib/firmware/ath10k/QCA6174/hw3.0/board.bin" ]; then
	/usr/share/learn/wlan-board.sh "$NEWROOT/usr/lib/firmware" ||
		log "warning: no Wi-Fi calibration (board.bin)"
fi
if [ ! -f "$NEWROOT/usr/lib/firmware/qcom/a420_pm4.fw" ]; then
	mkdir -p "$NEWROOT/usr/lib/firmware/qcom"
	cp /lib/firmware/qcom/* "$NEWROOT/usr/lib/firmware/qcom/" 2>/dev/null
fi

# Wi-Fi policy for the real rootfs, same as the USB hand-off: keep the
# in-tree rtl8xxxu from claiming the injection adapters, and load the internal
# QCA6174 plus the monitor-capable Realtek drivers.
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

# The disk may predate the current helper. Install it from the initramfs so an
# NBD boot has the same monitor-mode fixes as a USB boot.
if [ -x /usr/local/bin/wifi-monitor ]; then
	install -D -m 0755 /usr/local/bin/wifi-monitor \
		"$NEWROOT/usr/local/bin/wifi-monitor" 2>/dev/null ||
		log "warning: cannot install wifi-monitor"
fi
if [ -x /usr/local/bin/airmon-ng ]; then
	install -D -m 0755 /usr/local/bin/airmon-ng \
		"$NEWROOT/usr/local/bin/airmon-ng" 2>/dev/null ||
		log "warning: cannot install airmon-ng wrapper"
fi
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
if [ -f /usr/share/applications/waydroid.desktop ]; then
	install -D -m 0644 /usr/share/applications/waydroid.desktop \
		"$NEWROOT/usr/share/applications/waydroid.desktop" 2>/dev/null || true
fi

# Bind an already-plugged adapter before switch_root.
for m in cfg80211 8188eu 8192eu; do
	modprobe "$m" 2>/dev/null && log "loaded Wi-Fi driver $m" ||
		log "warning: $m did not load"
done

umount /tmp 2>/dev/null
for m in dev proc sys run; do
	mkdir -p "$NEWROOT/$m"
	mount --move "/$m" "$NEWROOT/$m" || exit 1
done
log "switching to Kali on /dev/nbd0"
# /init (PID 1) runs switch_root for us: this script is a child process, and
# switch_root refuses to run as anything but PID 1.
exit 0
