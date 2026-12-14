#!/bin/bash
# check-release-secrets.sh IMAGE
#
# Read-only audit of a Kali ext4 image before it is published.  It looks for
# the files a booted system leaves behind: Wi-Fi keys, NetworkManager state,
# SSH material, shell history, machine-id, journals and login records.
#
# It cannot prove that deleted data is gone from free blocks.  A released
# image should be built fresh from a clean rootfs, not cleaned in place.
set -euo pipefail

IMG=${1:?usage: $0 IMAGE}
[ -f "$IMG" ] || { echo "no image at $IMG" >&2; exit 2; }
command -v debugfs >/dev/null 2>&1 || {
	echo "debugfs is required (e2fsprogs)" >&2; exit 2; }

bad=0
found() { printf '  FOUND  %s\n' "$*"; bad=1; }

# stat a path; succeeds only when the inode exists
exists() {
	debugfs -R "stat $1" "$IMG" 2>/dev/null | grep -q '^Inode:'
}

# non-empty regular file
nonempty() {
	local size
	size=$(debugfs -R "stat $1" "$IMG" 2>/dev/null |
		grep -o 'Size: [0-9]*' | head -n1 | awk '{print $2}')
	[ -n "${size:-}" ] && [ "$size" -gt 0 ]
}

# names in a directory, one per line, without . and ..
entries() {
	debugfs -R "ls -l $1" "$IMG" 2>/dev/null |
		awk '/^[[:space:]]*[0-9]+[[:space:]]/ && $NF != "." && $NF != ".." {print $NF}'
}

echo "checking $IMG"

# Wi-Fi credentials and network state
if exists /KALI_WIFI; then
	found "/KALI_WIFI (contains an SSID/PSK)"
fi
if [ -n "$(entries /etc/NetworkManager/system-connections)" ]; then
	while IFS= read -r f; do
		found "/etc/NetworkManager/system-connections/$f"
		if debugfs -R "cat /etc/NetworkManager/system-connections/$f" "$IMG" \
			2>/dev/null | grep -q 'psk='; then
			found "  ... and it contains psk="
		fi
	done <<<"$(entries /etc/NetworkManager/system-connections)"
fi
for f in seen-bssids timestamps; do
	if nonempty "/var/lib/NetworkManager/$f"; then
		found "/var/lib/NetworkManager/$f"
	fi
done
while IFS= read -r f; do
	case "$f" in
	*.lease) found "/var/lib/NetworkManager/$f" ;;
	esac
done <<<"$(entries /var/lib/NetworkManager)"
if nonempty /etc/wpa_supplicant/wpa_supplicant.conf; then
	found "/etc/wpa_supplicant/wpa_supplicant.conf"
fi

# Machine identity
for f in /etc/machine-id /var/lib/dbus/machine-id; do
	if nonempty "$f"; then
		found "$f"
	fi
done

# SSH keys and known hosts
while IFS= read -r f; do
	case "$f" in
	ssh_host_*|authorized_keys) found "/etc/ssh/$f" ;;
	esac
done <<<"$(entries /etc/ssh)"
for d in /root/.ssh /home/kali/.ssh; do
	if [ -n "$(entries "$d")" ]; then
		found "$d is not empty"
	fi
done

# History and journals
for f in /root/.bash_history /home/kali/.bash_history \
	/var/log/wtmp /var/log/wtmp.db /var/log/btmp \
	/var/log/initramfs-debug.log; do
	if nonempty "$f"; then
		found "$f"
	fi
done
if [ -n "$(entries /var/log/journal)" ]; then
	found "/var/log/journal is not empty"
fi
if [ -n "$(entries /var/lib/bluetooth)" ]; then
	found "/var/lib/bluetooth has paired-device state"
fi

# Common browser/desktop history
for f in /home/kali/.local/share/recently-used.xbel \
	/home/kali/.config/morph-browser \
	/home/kali/.local/share/morph-browser; do
	if exists "$f"; then
		found "$f"
	fi
done

if [ "$bad" -ne 0 ]; then
	cat >&2 <<'EOF'

FAIL: this image contains personal state and must not be published as-is.
Build a fresh image from a clean rootfs, then run this check again:
  sudo ./scripts/make-kali-usb.sh --image out/kali-release.img --size 12G
  ./scripts/check-release-secrets.sh out/kali-release.img
EOF
	exit 1
fi

cat <<'EOF'
OK: no known personal files were found.
This is a file-level check only; it cannot detect data left in free blocks.
Publish a fresh build, not an image that was booted on a real phone.
EOF
