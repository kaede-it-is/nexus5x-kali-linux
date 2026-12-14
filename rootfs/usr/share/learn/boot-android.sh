#!/bin/sh
# kexec an Android boot image that was unpacked into $1/boot/android.
# Used by /init when this Linux image is the default (boot partition) and the
# user picked Android; when Linux is in the recovery partition, Android is
# simply the next normal boot and no kexec is needed.
ROOT=${1:-/newroot}
D=$ROOT/boot/android

[ -x /sbin/kexec ] || { echo "boot-android: no kexec in initramfs"; exit 1; }
[ -r "$D/Image" ] || { echo "boot-android: no $D/Image"; exit 1; }
[ -r "$D/ramdisk" ] || { echo "boot-android: no $D/ramdisk"; exit 1; }

set -- -l "$D/Image" --initrd="$D/ramdisk"
if [ -r "$D/dtb" ]; then
	set -- "$@" --dtb="$D/dtb"
fi
CMDLINE=$(cat "$D/cmdline" 2>/dev/null)
[ -n "$CMDLINE" ] || CMDLINE="console=tty0 androidboot.hardware=bullhead"
set -- "$@" --command-line="$CMDLINE"

echo "boot-android: kexec $D/Image"
/sbin/kexec "$@" || exit 1
/sbin/kexec -e
exit 1
