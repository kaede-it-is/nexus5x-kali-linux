#!/bin/bash
# nbd-root.sh [IMG] [--overlay]: serve the phone's Kali disk (out/kali-bullhead.img
# by default) over the USB network with qemu-nbd: export "kali",
# 172.16.42.2:10809. Only the USB address listens; nothing is reachable from
# the LAN. No root needed.
#
# The phone takes it as /dev/nbd0 (rootfs/usr/share/learn/kali-nbd.sh, boot
# with kali=nbd). Keep this running while Kali runs on the phone: it is the
# phone's root disk. The phone is 172.16.42.1 (it runs udhcpd); the PC gets
# 172.16.42.2, which is why the server starts only once that address is up.
#
# With --overlay, the image is not modified: a qcow2 overlay (recreated each
# run) sits on top of it, so a test writes only to a scratch file.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/../.." && pwd)
IMG=$TOP/out/kali-bullhead.img
OVERLAY=
for a in "$@"; do
	case $a in
	--overlay) OVERLAY=$TOP/out/kali-nbd-overlay.qcow2 ;;
	*) IMG=$a ;;
	esac
done

[ -f "$IMG" ] || { echo "no image at $IMG"; exit 1; }
FMT=raw
if [ -n "$OVERLAY" ]; then
	rm -f "$OVERLAY"
	qemu-img create -q -f qcow2 -b "$IMG" -F raw "$OVERLAY"
	echo "read-only base $IMG, writes go to $OVERLAY"
	IMG=$OVERLAY
	FMT=qcow2
fi

up() { ip -4 addr show | grep -q 'inet 172\.16\.42\.2/'; }
while true; do
	until up; do sleep 1; done
	echo "serving $IMG on 172.16.42.2:10809 (export kali)"
	qemu-nbd -f "$FMT" -x kali -b 172.16.42.2 -p 10809 -t --cache=writeback "$IMG" &
	Q=$!
	while up && kill -0 $Q 2>/dev/null; do sleep 1; done
	kill $Q 2>/dev/null && echo "USB link gone: stopped serving"
	wait $Q 2>/dev/null || true
done
