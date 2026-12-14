#!/bin/sh
# Bring the USB-C port up as a USB *device* and expose a USB network card
# (NCM). This is what makes the phone appear on the PC as a USB Ethernet
# interface even when there is no working kernel module tree in the rootfs:
# the DWC3 controller and the NCM function are built into the kernel, so the
# initramfs can do this before switch_root and the gadget keeps running.
#
#   usb-net-up.sh [phone-ip]
#
# The phone becomes 172.16.42.1/24 and a tiny DHCP server hands the PC
# 172.16.42.2 (rootfs/etc/udhcpd.conf), which is the same address the NBD
# helper tools expect. Exits 1 when the port cannot be a device (for example
# when a USB stick is booting in host mode); callers treat that as harmless.
#
# A warm reboot can leave the FUSB301 Type-C controller in the previous
# OTG/host state (VBUS boost on, no device pull-up), so the controller is
# unbound and the DWC3 role is forced to peripheral before the gadget is
# bound, exactly like the NBD path does.
G=/sys/kernel/config/usb_gadget/bullhead-net
PHONE_IP=${1:-172.16.42.1}

log() { echo "usb-net: $*"; }

mountpoint -q /sys/kernel/config 2>/dev/null ||
	mkdir -p /sys/kernel/config 2>/dev/null
mountpoint -q /sys/kernel/config 2>/dev/null ||
	mount -t configfs none /sys/kernel/config 2>/dev/null || true

UDC=
i=0
while [ "$i" -lt 60 ]; do
	UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
	[ -n "$UDC" ] && break
	i=$((i + 1))
	sleep 1
done
if [ -z "$UDC" ]; then
	log "no USB device controller"
	exit 1
fi

# Let the FUSB301 i2c driver settle, then leave host/OTG mode.
sleep 1
for d in /sys/bus/i2c/drivers/fusb301/*-*; do
	[ -e "$d" ] || continue
	echo "${d##*/}" >/sys/bus/i2c/drivers/fusb301/unbind 2>/dev/null || true
done
for r in /sys/class/usb_role/*/role /sys/class/typec/port*/data_role; do
	[ -e "$r" ] && echo device >"$r" 2>/dev/null || true
done
sleep 1

# Recreate the gadget from scratch; a failed earlier attempt would otherwise
# leave stale functions linked into the config.
if [ -d "$G" ]; then
	echo "" >"$G/UDC" 2>/dev/null || true
	find "$G/configs" -type l -delete 2>/dev/null || true
	for f in "$G"/functions/*; do
		[ -e "$f" ] && rmdir "$f" 2>/dev/null || true
	done
	rmdir "$G"/configs/* "$G" 2>/dev/null || true
fi

mkdir -p "$G" || { log "cannot create $G (configfs?)"; exit 1; }
cd "$G" || exit 1
echo 0x1d6b >idVendor		# Linux Foundation
echo 0x0104 >idProduct		# Multifunction Composite Gadget
echo 0x0100 >bcdDevice
echo 0x0200 >bcdUSB
mkdir -p strings/0x409
echo bullhead >strings/0x409/serialnumber
echo "LG Electronics" >strings/0x409/manufacturer
echo "Nexus 5X" >strings/0x409/product
mkdir -p configs/c.1/strings/0x409 functions/ncm.usb0
echo NCM >configs/c.1/strings/0x409/configuration
echo 250 >configs/c.1/MaxPower
# Locally administered addresses; the phone is ...42:01, the PC ...42:02.
echo "02:00:00:00:42:01" >functions/ncm.usb0/dev_addr 2>/dev/null || true
echo "02:00:00:00:42:02" >functions/ncm.usb0/host_addr 2>/dev/null || true
ln -s functions/ncm.usb0 configs/c.1/ 2>/dev/null || true

if ! echo "$UDC" >UDC 2>/dev/null; then
	log "cannot bind $UDC (state $(cat /sys/class/udc/"$UDC"/state 2>/dev/null))"
	exit 1
fi
log "bound to $UDC"

i=0
while [ "$i" -lt 30 ]; do
	[ -e /sys/class/net/usb0 ] && break
	i=$((i + 1))
	sleep 1
done
if [ ! -e /sys/class/net/usb0 ]; then
	log "usb0 did not appear"
	exit 1
fi

ifconfig usb0 "$PHONE_IP" netmask 255.255.255.0 up 2>/dev/null ||
	ip addr add "$PHONE_IP"/24 dev usb0 2>/dev/null ||
	true

# NetworkManager manages ethernet-looking interfaces, and a DHCP attempt on
# usb0 would fight with the fixed address above. /run is moved into the new
# root by kali-usb.sh, so NetworkManager sees this on the real system.
mkdir -p /run/NetworkManager/conf.d
cat >/run/NetworkManager/conf.d/99-usb0-unmanaged.conf <<EOF
[keyfile]
unmanaged-devices=interface-name:usb0
EOF

# The PC gets 172.16.42.2 from the phone. The daemon is small and already
# loaded, so it survives switch_root; even if it does not, the address is
# fixed and can be configured by hand on the PC.
if command -v udhcpd >/dev/null 2>&1 && [ -r /etc/udhcpd.conf ]; then
	mkdir -p /var/run /var/lib/misc /run
	udhcpd /etc/udhcpd.conf 2>/dev/null &
	log "DHCP on usb0 (PC gets 172.16.42.2)"
fi

log "ready: phone is $PHONE_IP/24 on usb0"
exit 0
