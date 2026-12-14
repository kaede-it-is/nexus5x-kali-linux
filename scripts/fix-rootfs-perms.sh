#!/bin/bash
# Restore the setuid/setgid bits and group ownership that Debian's packages
# install, on a Kali arm64 root filesystem tree.
#
# Why this exists: pack-kali-image.sh runs "chown -R 0:0" so mke2fs sees the
# ownership the phone needs.  chown(2) clears S_ISUID/S_ISGID on regular files,
# even when root does the chown, so packing a root-owned tree silently strips
# sudo/su/passwd/pkexec/fusermount and every other privileged helper.  Run this
# after any chown and before mke2fs (inside the same fakeroot when packing
# without root).
#
#   sudo ./scripts/fix-rootfs-perms.sh /mnt/kali-root
#   sudo ./scripts/fix-rootfs-perms.sh /mnt/kali-img
#
# The list is the mode/owner the installed packages install (verified against
# the exact .deb versions in the image), not a guess from the old image.
set -euo pipefail

ROOT=${1:?usage: $0 ROOTFS}
[ -d "$ROOT/etc" ] || { echo "fix-rootfs-perms: $ROOT is not a rootfs" >&2; exit 1; }

gid_of() {
	local g
	g=$(awk -F: -v name="$1" '$1 == name { print $3; exit }' "$ROOT/etc/group")
	[ -n "$g" ] || g=0
	echo "$g"
}

apply() {
	local mode=$1 group=$2 path=$3 gid
	gid=$(gid_of "$group")
	[ -e "$ROOT/$path" ] || [ -L "$ROOT/$path" ] || return 0
	# chown first: it clears the setuid/setgid bits, so chmod has to follow.
	chown 0:"$gid" "$ROOT/$path"
	chmod "$mode" "$ROOT/$path"
}

# setuid helpers installed by their package data
apply 4755 root	usr/bin/sudo
apply 4755 root	usr/bin/su
apply 4755 root	usr/bin/passwd
apply 4755 root	usr/bin/chfn
apply 4755 root	usr/bin/chsh
apply 4755 root	usr/bin/gpasswd
apply 4755 root	usr/bin/mount
apply 4755 root	usr/bin/umount
apply 4755 root	usr/bin/fusermount3
apply 4755 root	usr/lib/openssh/ssh-keysign
apply 4755 root	usr/sbin/mount.cifs
apply 4755 root	usr/sbin/mount.nfs
apply 4755 root	usr/bin/ntfs-3g

# setuid set by the package's postinst (dpkg-statoverride / chmod)
apply 2755 shadow	usr/bin/chage
apply 4755 root		usr/bin/pkexec
apply 4755 root		usr/lib/polkit-1/polkit-agent-helper-1
apply 4754 messagebus	usr/lib/dbus-1.0/dbus-daemon-launch-helper
apply 2755 plocate	usr/bin/plocate
apply 2755 shadow	usr/sbin/unix_chkpwd
apply 4755 root		usr/lib/mysql/plugin/auth_pam_tool_dir/auth_pam_tool

# Kismet installs its capture helpers setuid-root, mode 4754 root:kismet.
for p in "$ROOT"/usr/bin/kismet_cap_* "$ROOT"/usr/bin/kismet_usbserial; do
	[ -e "$p" ] || continue
	apply 4754 kismet "${p#"$ROOT"/}"
done

# Group-readable system databases.  A chown -R 0:0 also takes the shadow
# group away; put it back so unix_chkpwd/passwd keep working.
for p in etc/shadow etc/shadow- etc/gshadow etc/gshadow-; do
	[ -e "$ROOT/$p" ] || continue
	chown 0:"$(gid_of shadow)" "$ROOT/$p"
	chmod 640 "$ROOT/$p"
done

# systemd-journald's directory is setgid so admins can read the journal.
if [ -d "$ROOT/var/log/journal" ]; then
	chown 0:"$(gid_of systemd-journal)" "$ROOT/var/log/journal"
	chmod 2755 "$ROOT/var/log/journal"
fi
