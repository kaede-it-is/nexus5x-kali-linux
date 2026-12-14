#!/bin/bash
# Routed by make-kali-usb.sh inside the new arm64 rootfs (qemu binfmt), as
# root. Turns a debootstrapped Kali minbase into a Nexus 5X system: user,
# fstab by label, NetworkManager, ssh, serial console, no modem services.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

cat >/etc/apt/sources.list <<'EOF'
deb [signed-by=/usr/share/keyrings/kali-archive-keyring.gpg] http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware
EOF

# A working resolver: the host's resolv.conf may point at a stub that does not
# exist inside the chroot.
cat >/etc/resolv.conf <<'EOF'
nameserver 1.1.1.1
nameserver 9.9.9.9
EOF

apt-get update
apt-get -y install --no-install-recommends \
	systemd-sysv dbus sudo locales \
	network-manager wpasupplicant kmod rfkill iw wireless-tools \
	openssh-server iproute2 iputils-ping less vim-tiny bash-completion \
	ca-certificates usbutils pciutils

# The Kali tool set. Override with KALI_PACKAGES="" for a bare system, or
# KALI_PACKAGES="kali-linux-default" if the stick is big enough.
if [ -n "${KALI_PACKAGES:-}" ]; then
	# shellcheck disable=SC2086
	apt-get -y install --no-install-recommends $KALI_PACKAGES
fi

# dnsmasq-base comes with NetworkManager on some pulls and tries to start;
# the policy-rc.d written by the outer script keeps services from running.

echo bullhead >/etc/hostname
cat >/etc/hosts <<'EOF'
127.0.0.1	localhost
127.0.1.1	bullhead
::1		localhost ip6-localhost ip6-loopback
EOF

# The initramfs finds the root by this label and passes it on; no UUID is
# needed, and the fstab entry lets systemd remount it rw.
cat >/etc/fstab <<'EOF'
# <file system>	<mount point>	<type>	<options>		<dump>	<pass>
LABEL=KALI_ROOT	/		ext4	rw,noatime,commit=60,errors=remount-ro	0	1
tmpfs		/tmp		tmpfs	nosuid,nodev			0	0
EOF

# No RTC on this board: the clock starts at 1970 and is set by NTP.
systemctl enable systemd-timesyncd.service || true
systemctl enable NetworkManager.service ssh.service || true
systemctl enable getty@tty1.service serial-getty@ttyMSM0.service || true
systemctl set-default multi-user.target
systemctl disable systemd-networkd.service 2>/dev/null || true
systemctl mask ModemManager.service 2>/dev/null || true

# First boot generates fresh SSH host keys (the image must not ship one set
# for every device).
cat >/etc/systemd/system/ssh-host-keys.service <<'EOF'
[Unit]
Description=Generate SSH host keys on first boot
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable ssh-host-keys.service

# zram swap instead of a 2 GiB swapfile: the phone has only 2 GiB RAM and
# removable media is slow.
cat >/etc/systemd/zram-generator.conf <<'EOF'
[zram0]
zram-size = min(ram / 2, 2048)
# The kernel only has the in-tree lzo-rle backend; crypto-zstd is a module
# that is not part of the initramfs, so zstd here silently disabled swap.
compression-algorithm = lzo-rle
EOF
# CONFIG_ZRAM=y, so the vendor modules-load.d entry would make systemd try to
# load a zram module that does not exist.  Shadow it with an empty override.
install -d /etc/modules-load.d
printf '%s\n' '# CONFIG_ZRAM=y: the module is built into the kernel' \
	>/etc/modules-load.d/20-zram-generator.conf

# First-boot Wi-Fi bootstrap. The USB-C port is in host mode for the root
# stick, so the phone has neither its USB network gadget nor a keyboard: the
# only way in is Wi-Fi + ssh. If /KALI_WIFI exists (put it on the stick before
# booting) with KALI_SSID= and KALI_PSK=, join that network and start ssh.
cat >/usr/local/sbin/kali-firstboot <<'EOF'
#!/bin/sh
# Optional: /KALI_WIFI on the root filesystem, e.g.
#   KALI_SSID="MyNetwork"
#   KALI_PSK="MyPassword"
[ -r /KALI_WIFI ] || exit 0
. /KALI_WIFI
[ -n "$KALI_SSID" ] || exit 0
log() {
	echo "kali-firstboot: $*" >/dev/tty1 2>/dev/null
	echo "kali-firstboot: $*"
	logger -t kali-firstboot "$*" 2>/dev/null
}
log "start, ssid=$KALI_SSID"
modprobe ath10k_pci 2>/dev/null || true
rfkill unblock all 2>/dev/null || true
nmcli radio wifi on 2>/dev/null || true
# The PCIe probe and firmware load can take a few seconds.
i=0
while [ $i -lt 40 ]; do
	[ -e /sys/class/net/wlan0 ] && break
	i=$((i + 1))
	sleep 2
done
[ -e /sys/class/net/wlan0 ] || log "wlan0 MISSING (module, firmware or PCIe probe)"
i=0
while [ $i -lt 3 ]; do
	if nmcli connection up "$KALI_SSID" >/dev/null 2>&1; then
		log "connected (keyfile)"
		break
	fi
	if [ -n "$KALI_PSK" ]; then
		ERR=$(nmcli device wifi connect "$KALI_SSID" password "$KALI_PSK" 2>&1)
	else
		ERR=$(nmcli device wifi connect "$KALI_SSID" 2>&1)
	fi
	if [ $? -eq 0 ]; then
		log "connected (nmcli)"
		break
	fi
	log "attempt $i failed: $ERR"
	i=$((i + 1))
	sleep 5
done
ssh-keygen -A 2>/dev/null || true
systemctl restart ssh.service 2>/dev/null || systemctl start ssh.service 2>/dev/null || true
IP=$(nmcli -g IP4.ADDRESS device show 2>/dev/null | head -n1 | cut -d/ -f1)
if [ -n "$IP" ]; then
	log "online: ssh kali@$IP"
else
	log "no IPv4 address; see nmcli device status"
fi
EOF
chmod 755 /usr/local/sbin/kali-firstboot
cat >/etc/systemd/system/kali-firstboot.service <<'EOF'
[Unit]
Description=Join Wi-Fi from /KALI_WIFI and start ssh
After=NetworkManager.service bullhead-rfkill.service
Wants=NetworkManager.service bullhead-rfkill.service
ConditionPathExists=/KALI_WIFI

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/kali-firstboot
StandardOutput=tty
StandardError=tty
TTYPath=/dev/tty1

[Install]
WantedBy=multi-user.target
EOF
systemctl enable kali-firstboot.service

# The QCA6174 starts rfkill-blocked on some boots. No After=multi-user.target:
# that would create an ordering cycle with the WantedBy edge and systemd would
# silently delete the kali-firstboot job instead.
cat >/etc/systemd/system/bullhead-rfkill.service <<'EOF'
[Unit]
Description=Unblock Wi-Fi/Bluetooth radios
Before=kali-firstboot.service

[Service]
Type=oneshot
ExecStart=/usr/sbin/rfkill unblock all
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable bullhead-rfkill.service

# nfs-common (pulled in by kali-linux-headless) enables nfs-client.target, whose
# run-rpc_pipefs.mount can never work here; it only makes systemd report
# "degraded". Mask it and turn the target back off.
systemctl disable nfs-client.target 2>/dev/null || true
systemctl mask run-rpc_pipefs.mount 2>/dev/null || true

# No RTC on this board: keep time across reboots and sync it over the network.
systemctl enable systemd-timesyncd.service 2>/dev/null || true
systemctl enable fake-hwclock.service 2>/dev/null || true

if ! id kali >/dev/null 2>&1; then
	useradd -m -s /bin/bash -G sudo kali
fi
echo 'kali:kali' | chpasswd
echo 'root:kali' | chpasswd

sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen
locale-gen || true
update-locale LANG=en_US.UTF-8 || true

# ---------------------------------------------------------------------------
# Mobile graphical shell (Phosh), closest thing to Ubuntu Touch in Kali.
#
# The Adreno 418 has no IOMMU on this port, so the stock Mesa refuses it.  A
# patched Mesa with the A418 id is installed later in /opt/mesa-a418 and
# start-phosh selects freedreno (with llvmpipe/pixman fallbacks).
# There is no display manager: getty autologins `kali` on tty1 and the login
# profile execs the session, so the phone comes up graphical with no keyboard.
# ---------------------------------------------------------------------------
apt-get -y install --install-recommends \
	phosh phoc phosh-osk-stevia gnome-session-bin gnome-settings-daemon \
	upower kmscube mesa-utils gnome-terminal grim \
	dconf-cli libglib2.0-bin \
	gnome-control-center phosh-mobile-settings

# kali-linux-headless ships almost no .desktop files, so Phosh's app grid
# shows only Terminal/Vim/minicom/lstopo.  These are the phone-sized GNOME
# apps (all GTK4/libadwaita where possible) plus a browser and file manager.
apt-get -y install --no-install-recommends \
	gnome-calculator gnome-text-editor gnome-clocks gnome-calendar \
	gnome-contacts gnome-weather gnome-maps gnome-system-monitor \
	gnome-disk-utility gnome-characters gnome-font-viewer \
	eog evince file-roller seahorse nautilus epiphany-browser \
	gnome-connections

# DRM master + GPU/input device access without a seat manager.
usermod -aG video,render,input kali

# ---------------------------------------------------------------------------
# Wireless and USB attack tooling. The kernel side is enabled in
# scripts/kernel.config; these are the userspace tools and helpers.
# ---------------------------------------------------------------------------
# Wireshark's dumpcap is the only supported way to capture as a non-root
# user: it needs cap_net_raw/cap_net_admin and membership in the wireshark
# group.  Preseed the debconf question so the package's postinst installs
# the capabilities (otherwise every capture fails with "You do not have
# permission to capture on device wlan0").
echo "wireshark-common wireshark-common/install-setuid boolean true" |
	debconf-set-selections
apt-get -y install --no-install-recommends \
	aircrack-ng hcxdumptool hcxtools reaver bully mdk4 wifite bettercap \
	kismet hostapd iw wireless-tools wireshark tshark macchanger pixiewps \
	cowpatty rfkill ethtool net-tools tcpdump \
	usbutils usbrip usbguard dfu-util usb-modeswitch python3-usb \
	libusb-1.0-0 dnsmasq-base picocom socat \
	firmware-atheros firmware-mediatek firmware-realtek \
	firmware-zd1211 firmware-carl9170 firmware-linux-free \
	bluetooth bluez bluez-tools btscanner bluelog bluesnarfer spooftooph \
	libcap2-bin

# Group created by wireshark-common; the caps are set by its postinst.
usermod -aG wireshark kali 2>/dev/null || true

# Helpers and DuckyScript payloads. make-kali-usb.sh copies the same overlay
# into the rootfs; this keeps a hand-built chroot in sync too.
if [ -d /tmp/kali-overlay ]; then
	cp -a /tmp/kali-overlay/. /
fi

# sudo resets PATH to secure_path (Debian omits /usr/local/bin).  Keep local
# helpers reachable as root even on a rootfs built before the drop-in.
install -d /usr/local/sbin
for h in wifi-monitor airmon-ng waydroid-setup badusb usb-gadget usb-net; do
	[ -x "/usr/local/bin/$h" ] && ln -sf "/usr/local/bin/$h" "/usr/local/sbin/$h"
done
if [ -f /etc/sudoers.d/90-local-path ]; then
	chown root:root /etc/sudoers.d/90-local-path
	chmod 0440 /etc/sudoers.d/90-local-path
	visudo -cf /etc/sudoers.d/90-local-path >/dev/null 2>&1 || true
fi

# ---------------------------------------------------------------------------
# Android on the 6.12 kernel (Waydroid).  The container engine is installed
# now; the ~1.5 GB Android image is downloaded on the phone by
# `waydroid-setup` (or on first boot if /KALI_WAYDROID exists) so the image
# build stays small and the download happens on the network you choose.
# Kernel side: CONFIG_ANDROID_BINDER_IPC/BINDERFS/PSI in scripts/kernel.config.
# ---------------------------------------------------------------------------
apt-get -y install --no-install-recommends waydroid lxc nftables
systemctl enable waydroid-container.service 2>/dev/null || true
systemctl enable waydroid-setup.service 2>/dev/null || true

install -d /etc/phosh /usr/local/bin
cat >/etc/phosh/phoc.ini <<'EOF'
# Nexus 5X panel: 1080x1920 on 65x115 mm -> scale 2 for phone-sized UI.
[output:DSI-1]
scale = 2
EOF

cat >/usr/local/bin/start-phosh <<'EOF'
#!/bin/sh
# Start the mobile shell on the phone's panel.
#
# The Adreno 418 has no mainline IOMMU driver on this port.  drm/msm still
# initialises it from the VRAM carveout (msm.allow_vram_carveout=1) and Mesa
# only needs its GPU id in the freedreno device table.  That patched Mesa is
# installed in /opt/mesa-a418, next to the system Mesa.  If it cannot create
# a context, fall back to llvmpipe, then to wlroots' pixman renderer.
#
# Do NOT start a private dbus-run-session: gnome-session needs the systemd
# user bus that pam_systemd already provided, otherwise it aborts with
# "Name org.freedesktop.systemd1 does not exist" and phoc restarts it forever.
export XDG_SESSION_TYPE=wayland
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
if [ -S "$XDG_RUNTIME_DIR/bus" ]; then
	export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
fi

# Keep the renderer decision and the session's own messages on the rootfs, so
# a failed GPU session can be diagnosed after the phone is powered off.
LOG="${HOME:-/home/kali}/start-phosh.log"
exec >>"$LOG" 2>&1
echo "=== start-phosh $(date 2>/dev/null || echo 'no clock') ==="
echo "HOME=$HOME USER=$(id -un) XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR"
ls -l /dev/dri 2>/dev/null || true

try_session() {
	echo "start-phosh: starting with $1 renderer"
	/usr/bin/phosh-session
	echo "start-phosh: session exited with $?"
}

# Keep the systemd user manager in sync with the environment below.  On this
# image phosh is a systemd user service, so its unit environment matters as
# much as the shell's environment.
set_user_env() {
	command -v systemctl >/dev/null 2>&1 &&
		systemctl --user set-environment "$@" 2>/dev/null || true
}
unset_user_env() {
	command -v systemctl >/dev/null 2>&1 &&
		systemctl --user unset-environment "$@" 2>/dev/null || true
}

# Run the freedreno session.  A failed GPU path is caught by the EGL
# preflight above; if phoc still exits (or the user logs out) the software
# fallbacks below get a turn.
try_gpu_session() {
	echo "start-phosh: starting with freedreno A418 renderer"
	/usr/bin/phosh-session
	echo "start-phosh: session exited with $?"
}

MESA=/opt/mesa-a418
if [ -f "$MESA/lib/libgallium-26.0.3.so" ] &&
   { [ -e /dev/dri/renderD128 ] || [ -e /dev/dri/card0 ]; } &&
   [ -x /usr/bin/eglinfo ]; then
	export LD_LIBRARY_PATH="$MESA/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
	export GBM_BACKENDS_PATH="$MESA/lib/gbm"
	export MESA_LOADER_DRIVER_OVERRIDE=msm
	# Tiled (GMEM) rendering draws garbage on the A418 as this port sets it up;
	# sysmem mode is the tested, correct path.
	export FD_MESA_DEBUG=sysmem
	export WLR_RENDERER=gles2
	export WLR_RENDERER_ALLOW_SOFTWARE=0
	unset LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER
	set_user_env \
		LD_LIBRARY_PATH="$MESA/lib" \
		GBM_BACKENDS_PATH="$MESA/lib/gbm" \
		MESA_LOADER_DRIVER_OVERRIDE=msm \
		FD_MESA_DEBUG=sysmem \
		WLR_RENDERER=gles2 \
		WLR_RENDERER_ALLOW_SOFTWARE=0

	# Test the same path phoc uses.  eglinfo's gbm platform opens the DRM
	# device and creates a GLES context through GBM; the surfaceless platform
	# is only a second opinion (it is not always compiled in).
	gpu_ok=0
	for platform in gbm surfaceless; do
		echo "start-phosh: EGL preflight on the $platform platform"
		if timeout 20 eglinfo -B -p "$platform" 2>&1 |
			grep -qiE 'FD418|freedreno|Adreno'; then
			gpu_ok=1
			break
		fi
	done
	if [ "$gpu_ok" = 1 ]; then
		try_gpu_session
		echo "start-phosh: freedreno session ended"
	else
		echo "start-phosh: EGL preflight did not find freedreno"
	fi

	# The GPU session ended (or never started): drop its environment before
	# trying software rendering.
	unset LD_LIBRARY_PATH GBM_BACKENDS_PATH MESA_LOADER_DRIVER_OVERRIDE FD_MESA_DEBUG
	unset WLR_RENDERER_ALLOW_SOFTWARE
	unset_user_env LD_LIBRARY_PATH GBM_BACKENDS_PATH FD_MESA_DEBUG
fi

export WLR_RENDERER_ALLOW_SOFTWARE=1
export WLR_RENDERER=gles2
export LIBGL_ALWAYS_SOFTWARE=1
export MESA_LOADER_DRIVER_OVERRIDE=swrast
export GALLIUM_DRIVER=llvmpipe
set_user_env \
	MESA_LOADER_DRIVER_OVERRIDE=swrast \
	GALLIUM_DRIVER=llvmpipe \
	LIBGL_ALWAYS_SOFTWARE=1 \
	WLR_RENDERER=gles2 \
	WLR_RENDERER_ALLOW_SOFTWARE=1
try_session llvmpipe

unset LIBGL_ALWAYS_SOFTWARE MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER
unset WLR_RENDERER_ALLOW_SOFTWARE
unset_user_env LIBGL_ALWAYS_SOFTWARE MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER
export WLR_RENDERER=pixman
set_user_env WLR_RENDERER=pixman
try_session pixman

echo "start-phosh: no renderer worked; log: $LOG" >/dev/tty1 2>/dev/null ||
	echo "start-phosh: no renderer worked; log: $LOG" >/dev/console 2>/dev/null || true
if [ -w /dev/tty1 ]; then
	exec </dev/tty1 >/dev/tty1 2>&1
else
	exec </dev/console >/dev/console 2>&1
fi
exec bash -l
EOF
chmod 755 /usr/local/bin/start-phosh

cat >/home/kali/.bash_profile <<'EOF'
# Start the mobile shell on the phone's display (tty1) automatically.
if [ "$(tty)" = "/dev/tty1" ] && [ -z "$WAYLAND_DISPLAY" ]; then
	exec /usr/local/bin/start-phosh
fi
EOF
chown kali:kali /home/kali/.bash_profile
chmod 644 /home/kali/.bash_profile

# Autologin on tty1. Remove first: a leftover /dev/null symlink would silently
# turn this into a mask.
install -d /etc/systemd/system/getty@tty1.service.d
rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf
cat >/etc/systemd/system/getty@tty1.service.d/autologin.conf <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin kali --noclear %I $TERM
EOF

# There is no passcode: start Phosh unlocked, and never lock or blank it.
install -d /etc/systemd/user/mobi.phosh.Shell.service.d
cat >/etc/systemd/user/mobi.phosh.Shell.service.d/unlocked.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/libexec/phosh --unlocked
EOF

install -d /etc/dconf/db/local.d /etc/dconf/profile
cat >/etc/dconf/profile/user <<'EOF'
user-db:user
system-db:local
EOF
cat >/etc/dconf/db/local.d/00-bullhead <<'EOF'
[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/desktop/lockdown]
disable-lock-screen=true

[org/gnome/desktop/session]
idle-delay=uint32 0

[org/gnome/desktop/interface]
enable-animations=false

[mobi/phosh/shell/lockscreen]
require-unlock=false
EOF
dconf update || true

# Prefer latency over battery life; the USB root stick is the slow part.
cat >/usr/local/bin/bullhead-perf <<'EOF'
#!/bin/sh
# Balanced responsiveness/thermals for this development port.
# Disable with bullhead_perf=0 on the kernel command line.
if grep -qw 'bullhead_perf=0' /proc/cmdline 2>/dev/null; then
	exit 0
fi

# schedutil only raises the clocks when there is work to do, so the clusters
# fall back to their low OPPs (and low core voltage) when the shell is idle.
# This is the biggest single win for heat; "performance" used to pin both
# clusters at their top OPP around the clock.
for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
	[ -w "$f" ] && echo schedutil >"$f" 2>/dev/null || true
done

# Let the GPU idle at 180 MHz and ramp to 300 MHz on demand instead of
# sitting at the top OPP all the time.
for f in /sys/class/devfreq/*/governor; do
	case "$f" in
	*gpu*|*fdb*|*msm*) echo simple_ondemand >"$f" 2>/dev/null || true ;;
	esac
done

# The rootfs is on a slow USB 2.0 stick.  Keep metadata cached, and write
# back in small steady chunks instead of a large burst that stalls the
# compositor for seconds at a time.
sysctl -q -w vm.vfs_cache_pressure=50 2>/dev/null || true
sysctl -q -w vm.dirty_background_bytes=16777216 2>/dev/null || true
sysctl -q -w vm.dirty_bytes=67108864 2>/dev/null || true
sysctl -q -w vm.dirty_expire_centisecs=1500 2>/dev/null || true
sysctl -q -w vm.dirty_writeback_centisecs=500 2>/dev/null || true
# Zram-backed swap: prefer swapping cold anonymous pages to compressed RAM,
# and do not read ahead on the compressed device.
sysctl -q -w vm.swappiness=100 2>/dev/null || true
sysctl -q -w vm.page-cluster=0 2>/dev/null || true

# BFQ keeps the UI responsive while background work shares the USB stick.
root=$(findmnt -no SOURCE / 2>/dev/null) || root=
case "$root" in
/dev/*)
	queue=/sys/block/${root#/dev/}/queue
	[ -e "$queue/scheduler" ] && echo bfq >"$queue/scheduler" 2>/dev/null || true
	# A little readahead helps sequential app/library loading on USB 2.0.
	blockdev --setra 2048 "$root" 2>/dev/null || true
	;;
esac

# The device tree throttles the CPU from 50/60 degC and the GPU from 70 degC.
# Log the thermal zones at boot so a hot phone can be diagnosed from ssh:
#   journalctl -t bullhead-perf
for z in /sys/class/thermal/thermal_zone*; do
	[ -r "$z/type" ] || continue
	printf '%s: %s\n' "$(cat "$z/type" 2>/dev/null)" \
		"$(cat "$z/temp" 2>/dev/null)" >&2
done
EOF
chmod 755 /usr/local/bin/bullhead-perf
cat >/etc/systemd/system/bullhead-perf.service <<'EOF'
[Unit]
Description=Bullhead responsiveness tuning
After=local-fs.target
ConditionPathExists=/proc/cmdline

[Service]
Type=oneshot
ExecStart=/usr/local/bin/bullhead-perf
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable bullhead-perf.service

# The GUI has to stay responsive on a 2 GiB phone with an 8 MB/s USB stick.
# Everything below is periodic background I/O or CPU work started at boot:
# - localsearch/tracker re-indexes the whole rootfs on every boot until it
#   finishes, which renders the shell unusable for minutes.
# - apt/plocate/man-db/e2scrub timers fire on a clock the phone does not have
#   and then crawl the disk.
# Mask them all; the tools still work when run by hand.
systemctl mask \
	apt-daily.timer apt-daily-upgrade.timer \
	man-db.timer plocate-updatedb.timer \
	dpkg-db-backup.timer e2scrub_all.timer fstrim.timer \
	phpsessionclean.timer 2>/dev/null || true
systemctl --global mask \
	localsearch-3.service localsearch-control-3.service \
	localsearch-writeback-3.service 2>/dev/null || true
# Also stop the desktop autostart entry from spawning the indexer directly.
install -d /etc/xdg/autostart
if [ -f /etc/xdg/autostart/localsearch-3.desktop ]; then
	printf '%s\n' 'Hidden=true' >>/etc/xdg/autostart/localsearch-3.desktop
fi

# The journal lives on the slow stick too; cap it instead of letting every
# boot grow it without bound.
install -d /etc/systemd/journald.conf.d
cat >/etc/systemd/journald.conf.d/bullhead.conf <<'EOF'
[Journal]
SystemMaxUse=64M
RuntimeMaxUse=32M
SyncIntervalSec=5m
EOF

# Keep the image small; Kali can apt update over Wi-Fi on first boot.
apt-get clean
rm -rf /var/lib/apt/lists/*
rm -f /etc/machine-id
touch /etc/machine-id
