#!/bin/bash
# Turn a debootstrapped Kali arm64 rootfs directory into a bootable image,
# without root: the filesystem is built with mke2fs -d, and fakeroot makes
# mke2fs see the ownership the phone needs (proot/debootstrap leave the tree
# owned by the build user, which would leave sudo setuid to that uid).
#
#   ./scripts/pack-kali-image.sh --root /tmp/opencode/kali-build/root \
#       --output out/kali-bullhead.img --size 12G
#
# The result is a bare ext4 filesystem (no partition table) labelled
# KALI_ROOT, which is what rootfs/usr/share/learn/kali-usb.sh looks for. It
# can be written to a stick with dd, or mounted as a loop device.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)

die() { echo "pack-kali-image: $*" >&2; exit 1; }
usage() {
	cat >&2 <<EOF
usage: $0 --root DIR --output FILE [--size 12G] [--no-modules]
  --root DIR       rootfs directory to pack
  --output FILE    image file to create (must not exist)
  --size SIZE      filesystem size (default: data + 20%, at least 4G)
  --no-modules     do not install this kernel's modules/firmware
EOF
	exit 2
}

ROOT=
OUT=
SIZE=
MODULES=1
while [ $# -gt 0 ]; do
	case "$1" in
	--root) ROOT=$2; shift 2 ;;
	--output) OUT=$2; shift 2 ;;
	--size) SIZE=$2; shift 2 ;;
	--no-modules) MODULES=0; shift ;;
	-h|--help) usage ;;
	*) die "unknown argument $1" ;;
	esac
done
[ -n "$ROOT" ] && [ -n "$OUT" ] || usage
[ -d "$ROOT" ] || die "$ROOT is not a directory"
[ -e "$OUT" ] && die "$OUT exists; remove it first"
for t in mke2fs fakeroot depmod du; do
	command -v "$t" >/dev/null || die "missing $t"
done
FIXPERMS=$TOP/scripts/fix-rootfs-perms.sh
[ -x "$FIXPERMS" ] || die "missing $FIXPERMS"

KVER=$(cat "$TOP/out/kernel/include/config/kernel.release" 2>/dev/null || true)

# Repo helper scripts and DuckyScript payloads (idempotent, root-owned).
mkdir -p "$ROOT/usr/local/bin" "$ROOT/usr/local/share"
cp -a "$TOP/overlay/." "$ROOT/"
chmod 755 "$ROOT/usr/local/bin/badusb" "$ROOT/usr/local/bin/usb-gadget" \
	"$ROOT/usr/local/bin/wifi-monitor" 2>/dev/null || true

if [ "$MODULES" = 1 ]; then
	[ -n "$KVER" ] || die "build the kernel first (./scripts/build-kernel.sh)"
	[ -d "$TOP/out/modules/lib/modules/$KVER" ] ||
		die "no modules in out/modules; run ./scripts/build-kernel.sh"

	echo "pack-kali-image: installing modules $KVER"
	mkdir -p "$ROOT/lib/modules"
	# A rebuilt image must not keep an older kernel's module tree around: it
	# makes `uname -r` lookups confusing and was the reason an out-of-tree
	# driver could wipe out the in-tree Wi-Fi modules.
	for d in "$ROOT"/lib/modules/*; do
		[ -d "$d" ] || continue
		[ "$(basename "$d")" = "$KVER" ] || rm -rf "$d"
	done
	rm -rf "$ROOT/lib/modules/$KVER"
	cp -a "$TOP/out/modules/lib/modules/$KVER" "$ROOT/lib/modules/"
	# depmod runs on the host but only reads module metadata, so the
	# x86 depmod handles arm64 .ko files fine.
	depmod -b "$ROOT" "$KVER"

	FW=$ROOT/lib/firmware
	L="$TOP/downloads/linux-firmware"
	install -D -m 644 "$L/firmware-6.bin" "$FW/ath10k/QCA6174/hw3.0/firmware-6.bin"
	install -D -m 644 "$L/notice_ath10k_firmware-6.txt" "$FW/ath10k/QCA6174/hw3.0/notice.txt"
	install -D -m 644 "$L/regulatory.db" "$FW/regulatory.db"
	install -D -m 644 "$L/regulatory.db.p7s" "$FW/regulatory.db.p7s"
	install -D -m 644 "$L/a420_pm4.fw" "$FW/qcom/a420_pm4.fw"
	install -D -m 644 "$L/a420_pfp.fw" "$FW/qcom/a420_pfp.fw"
	install -D -m 644 "$L/LICENSE.qcom" "$FW/qcom/LICENSE.qcom"
fi

# Mount points and build leftovers: the kernel mounts devtmpfs/proc/sys/run
# over these at boot, and proot leaves host-rootfs/dissect-root mounts behind.
# Some of those are mode 000 inside the build, so make them accessible first.
for d in dev proc sys run tmp host-rootfs; do
	[ -d "$ROOT/$d" ] || continue
	chmod -R u+rwX "$ROOT/$d" 2>/dev/null || true
done
for d in dev proc sys run tmp; do
	mkdir -p "$ROOT/$d"
	find "$ROOT/$d" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
done
rm -rf "$ROOT/host-rootfs" "$ROOT/run/systemd/dissect-root" 2>/dev/null || true
rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/tmp/setup.sh" 2>/dev/null || true
rm -f "$ROOT/etc/machine-id" "$ROOT/var/lib/dbus/machine-id" 2>/dev/null || true
: >"$ROOT/etc/machine-id"
chmod 644 "$ROOT/etc/machine-id"

# The initramfs passes the root filesystem by label; without this systemd
# cannot remount it read-write after switch_root.
if ! grep -qs 'KALI_ROOT' "$ROOT/etc/fstab"; then
	echo "pack-kali-image: writing /etc/fstab"
	cat >"$ROOT/etc/fstab" <<'EOF'
# <file system>	<mount point>	<type>	<options>		<dump>	<pass>
LABEL=KALI_ROOT	/		ext4	rw,noatime,commit=60,errors=remount-ro	0	1
tmpfs		/tmp		tmpfs	nosuid,nodev			0	0
EOF
fi

# Make the pack self-contained even if the rootfs was built by hand: ssh on,
# time across reboots (no RTC), and the dead nfs rpc_pipefs mount masked so
# systemd does not report "degraded".
mkdir -p "$ROOT/etc/systemd/system/multi-user.target.wants" \
	"$ROOT/etc/systemd/system/sysinit.target.wants"
ln -sf /usr/lib/systemd/system/ssh.service \
	"$ROOT/etc/systemd/system/multi-user.target.wants/ssh.service"
[ -e "$ROOT/usr/lib/systemd/system/systemd-timesyncd.service" ] && \
	ln -sf /usr/lib/systemd/system/systemd-timesyncd.service \
	"$ROOT/etc/systemd/system/sysinit.target.wants/systemd-timesyncd.service"
[ -e "$ROOT/usr/lib/systemd/system/fake-hwclock.service" ] && \
	ln -sf /usr/lib/systemd/system/fake-hwclock.service \
	"$ROOT/etc/systemd/system/multi-user.target.wants/fake-hwclock.service"
ln -sf /dev/null "$ROOT/etc/systemd/system/run-rpc_pipefs.mount"
rm -f "$ROOT/etc/systemd/system/multi-user.target.wants/nfs-client.target"

# Everything in a Debian rootfs is root-owned except the first user's home
# (Kali's installer uses uid/gid 1000). mke2fs must see those as real root
# ownership, hence fakeroot.
KALI_UID=$(awk -F: '$1=="kali"{print $3}' "$ROOT/etc/passwd" 2>/dev/null || true)
KALI_UID=${KALI_UID:-1000}
KALI_GID=$(awk -F: '$1=="kali"{print $4}' "$ROOT/etc/group" 2>/dev/null || true)
KALI_GID=${KALI_GID:-1000}

DATA_KB=$(du -sk --exclude=dev --exclude=proc --exclude=sys \
	--exclude=run --exclude=tmp "$ROOT" 2>/dev/null | awk '{print $1}')
[ -n "${DATA_KB:-}" ] && [ "$DATA_KB" -gt 0 ] || die "cannot size $ROOT"
if [ -z "$SIZE" ]; then
	# 20% headroom for the journal, inode tables and first-boot apt work
	SIZE=$(((DATA_KB * 12 / 10 + 262144) / 1024 / 1024 + 1))G
	[ "${SIZE%G}" -ge 4 ] 2>/dev/null || SIZE=4G
fi

echo "pack-kali-image: $ROOT is ${DATA_KB} KiB, image $SIZE"
fakeroot -- /bin/bash -euc '
	root=$1; out=$2; size=$3; kuid=$4; kgid=$5; fixperms=$6
	chown -R 0:0 "$root"
	if [ -d "$root/home/kali" ]; then
		chown -R "$kuid:$kgid" "$root/home/kali"
	fi
	# chown -R cleared every setuid/setgid bit (sudo, su, passwd, ...) and
	# reset group ownership; put them back before mke2fs snapshots the tree.
	"$fixperms" "$root"
	chmod 1777 "$root/tmp" "$root/var/tmp" 2>/dev/null || true
	mke2fs -q -F -t ext4 -L KALI_ROOT \
		-E root_owner=0:0,lazy_itable_init=0,lazy_journal_init=0 \
		-d "$root" "$out" "$size"
' _ "$ROOT" "$OUT" "$SIZE" "$KALI_UID" "$KALI_GID" "$FIXPERMS"

if command -v e2fsck >/dev/null; then
	e2fsck -fn "$OUT" >/dev/null && echo "pack-kali-image: filesystem check OK"
fi
echo "pack-kali-image: wrote $OUT ($(du -h "$OUT" | cut -f1) on disk, $SIZE filesystem)"
echo "  write it:  sudo dd if=$OUT of=/dev/sdX bs=4M conv=fsync status=progress"
echo "  boot it:   fastboot boot out/boot-kali-rev-10.img"
