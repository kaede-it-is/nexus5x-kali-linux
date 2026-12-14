// SPDX-License-Identifier: GPL-2.0-only
/*
 * bootmenu - tiny framebuffer/evdev boot selector for the Nexus 5X.
 *
 * Runs as the first thing in the initramfs when the kernel command line has
 * "bootmenu".  It draws on /dev/tty0 (fbcon) and reads the phone's volume and
 * power keys straight from evdev, so it works without udev, a GUI or a
 * filesystem.  The choice is written to /run/bootmenu.choice and /init does
 * the actual mounting/booting.
 *
 * This is the "secondary bootloader menu" half of the dual-boot setup: Android
 * stays in the normal boot partition, this Linux image lives in the recovery
 * partition, and the menu starts Kali from a USB stick/SSD or reboots to
 * Android.
 *
 * Build: aarch64-linux-gnu-gcc -static -Os -s -o bootmenu bootmenu.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/input.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define TIMEOUT_SEC 12
#define MAX_DEVS 8
#define CHOICE_FILE "/run/bootmenu.choice"

struct item {
	const char *tag;
	const char *label;
};

static const struct item items[] = {
	{ "usb",      "Kali Linux from USB / SD card" },
	{ "mmc",      "Kali Linux from internal storage" },
	{ "nbd",      "Kali Linux over the USB cable (NBD)" },
	{ "android",  "Boot Android (internal storage)" },
	{ "twrp",     "Recovery tools (TWRP: backup/flash)" },
	{ "fastboot", "Fastboot / bootloader mode" },
	{ "poweroff", "Power off" },
};
#define NITEMS ((int)(sizeof(items) / sizeof(items[0])))
#define IDX_USB 0
#define IDX_ANDROID 3

static int tty = -1;
static int devs[MAX_DEVS];
static int ndevs;
static int selected;
/* Whether a KALI_ROOT filesystem is visible right now, and whether the user
 * has taken over with the volume keys (in which case the selection is no
 * longer adjusted automatically as the USB stick appears). */
static int kali_present;
static int manual;

/* The `misc` partition holds Android's bootloader message (struct
 * bootloader_message: command[32], status[32], ...).  LK reads it on every
 * reset.  The menu clears it here, and (in the menu-first layout) writes
 * command="boot-recovery" before rebooting into the Android image in the
 * recovery partition. */
static char misc_dev[64];
static int misc_ok;

static int read_file(const char *path, char *buf, int len)
{
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return -1;
	ssize_t n = read(fd, buf, len);
	close(fd);
	if (n < 0)
		return -1;
	buf[n < len ? n : len - 1] = '\0';
	return (int)n;
}

static int find_misc(void)
{
	glob_t g;
	const char *fallback[] = {
		"/dev/block/bootdevice/by-name/misc",
		"/dev/block/mmcblk0p23",
	};
	char uevent[128], buf[512];

	misc_dev[0] = '\0';
	if (glob("/sys/class/block/mmcblk0p*", 0, NULL, &g) == 0) {
		for (size_t i = 0; i < g.gl_pathc; i++) {
			char *nl, *p;
			snprintf(uevent, sizeof(uevent), "%s/uevent", g.gl_pathv[i]);
			if (read_file(uevent, buf, sizeof(buf)) <= 0)
				continue;
			p = strstr(buf, "PARTNAME=");
			if (!p)
				continue;
			p += 9;
			nl = strchr(p, '\n');
			if (nl)
				*nl = '\0';
			if (strcmp(p, "misc"))
				continue;
			const char *base = strrchr(g.gl_pathv[i], '/');
			snprintf(misc_dev, sizeof(misc_dev), "/dev/%s",
				 base ? base + 1 : "mmcblk0p23");
			break;
		}
		globfree(&g);
	}
	if (!misc_dev[0]) {
		for (size_t i = 0; i < sizeof(fallback) / sizeof(fallback[0]); i++) {
			if (access(fallback[i], F_OK) == 0) {
				snprintf(misc_dev, sizeof(misc_dev), "%s", fallback[i]);
				break;
			}
		}
	}
	return misc_dev[0] ? 0 : -1;
}

/* Write command[32]/status[32] (a 64-byte prefix) and read them back.  An
 * empty command is a normal boot. */
static int bcb_set(const char *cmd)
{
	char zero[64] = {0};
	char rb[32] = {0};
	size_t len = cmd ? strlen(cmd) : 0;
	int fd;

	if (!misc_dev[0])
		return -1;
	if (len > sizeof(rb))
		return -1;
	fd = open(misc_dev, O_RDWR);
	if (fd < 0)
		return -1;
	if (write(fd, zero, sizeof(zero)) != (ssize_t)sizeof(zero)) {
		close(fd);
		return -1;
	}
	lseek(fd, 0, SEEK_SET);
	if (len && write(fd, cmd, len) != (ssize_t)len) {
		close(fd);
		return -1;
	}
	fsync(fd);
	lseek(fd, 0, SEEK_SET);
	ssize_t n = read(fd, rb, sizeof(rb));
	close(fd);
	if (n < 0 || memcmp(rb, cmd ? cmd : "", len) != 0)
		return -1;
	return 0;
}

static void draw(const char *status)
{
	char buf[4096];
	int n = 0;

	n += snprintf(buf + n, sizeof(buf) - n,
		"\033[?25l\033[2J\033[H"
		"\033[1;37m"
		"  Nexus 5X  -  boot menu\n"
		"\033[0;37m"
		"  ----------------------\n\n");
	for (int i = 0; i < NITEMS; i++) {
		n += snprintf(buf + n, sizeof(buf) - n,
			"%s %s\033[0m\n",
			i == selected ? "\033[1;32m>" : " ",
			items[i].label);
	}
	if (!kali_present)
		n += snprintf(buf + n, sizeof(buf) - n,
			"\n\033[0;33m  No KALI_ROOT disk detected: Android is preselected\033[0m\n");
	if (misc_dev[0])
		n += snprintf(buf + n, sizeof(buf) - n,
			"\n\033[0;37m  misc: %s%s\033[0m\n",
			misc_dev, misc_ok ? "" : " (write/readback failed)");
	else
		n += snprintf(buf + n, sizeof(buf) - n,
			"\n\033[0;31m  misc: not found (Android will not boot from recovery)\033[0m\n");
	n += snprintf(buf + n, sizeof(buf) - n,
		"\n\033[0;36m  Volume up/down: move    Power: select\n"
		"  %s\033[0m\n", status);
	if (tty >= 0)
		(void)write(tty, buf, n);
}

static void add_dev(const char *path)
{
	if (ndevs >= MAX_DEVS)
		return;
	int fd = open(path, O_RDONLY | O_NONBLOCK);
	if (fd < 0)
		return;
	devs[ndevs++] = fd;
}

static void find_devs(void)
{
	char path[64];
	for (int i = 0; i < 32; i++) {
		snprintf(path, sizeof(path), "/dev/input/event%d", i);
		add_dev(path);
	}
}

static int key_from_fd(int fd)
{
	struct input_event ev[16];
	ssize_t n = read(fd, ev, sizeof(ev));
	if (n <= 0)
		return -1;
	int count = (int)(n / sizeof(ev[0]));
	for (int i = 0; i < count; i++) {
		if (ev[i].type != EV_KEY || ev[i].value != 1)
			continue;
		switch (ev[i].code) {
		case KEY_VOLUMEUP:
		case KEY_UP:
			return KEY_VOLUMEUP;
		case KEY_VOLUMEDOWN:
		case KEY_DOWN:
			return KEY_VOLUMEDOWN;
		case KEY_POWER:
		case KEY_ENTER:
		case KEY_KPENTER:
		case KEY_SELECT:
			return KEY_POWER;
		}
	}
	return -1;
}

/* ext2/3/4 superblock: 0xef53 at byte 0x438, the 16-byte volume label at
 * 0x478.  Reading it here means the menu does not need blkid or udev. */
static int ext4_label_is(const char *path, const char *want)
{
	unsigned char sb[2048];
	char label[17];
	int fd = open(path, O_RDONLY | O_NONBLOCK);

	if (fd < 0)
		return 0;
	ssize_t n = pread(fd, sb, sizeof(sb), 0);
	close(fd);
	if (n < (ssize_t)sizeof(sb))
		return 0;
	if (sb[0x438] != 0x53 || sb[0x439] != 0xef)
		return 0;
	memcpy(label, sb + 0x478, 16);
	label[16] = '\0';
	return !strcmp(label, want);
}

/* A USB stick/SD card or an internal partition carrying the Kali rootfs.  The
 * stick may still be enumerating a second or two after the menu starts, so
 * main() re-checks this while the countdown runs. */
static int scan_kali_root(void)
{
	char path[64];

	for (int i = 0; i < 8; i++) {
		snprintf(path, sizeof(path), "/dev/sd%c", 'a' + i);
		if (ext4_label_is(path, "KALI_ROOT"))
			return 1;
		for (int j = 0; j < 8; j++) {
			snprintf(path, sizeof(path), "/dev/sd%c%c",
				 'a' + i, 'a' + j);
			if (ext4_label_is(path, "KALI_ROOT"))
				return 1;
		}
	}
	for (int d = 0; d < 2; d++) {
		snprintf(path, sizeof(path), "/dev/mmcblk%d", d);
		if (ext4_label_is(path, "KALI_ROOT"))
			return 1;
		for (int p = 0; p < 64; p++) {
			snprintf(path, sizeof(path), "/dev/mmcblk%dp%d", d, p);
			if (ext4_label_is(path, "KALI_ROOT"))
				return 1;
		}
	}
	return 0;
}

/* An underpowered or failing USB stick can make a single pread() hang for
 * minutes inside the kernel (USB reset/retry loops), which would freeze the
 * countdown and the volume keys with it.  The scan therefore runs in a child:
 * the menu only waits for one process at a time and never blocks on it. */
static int have_kali_root(void)
{
	static pid_t scanner;
	static int last;
	int status;

	if (scanner > 0) {
		pid_t r = waitpid(scanner, &status, WNOHANG);
		if (r == 0)
			return last;
		scanner = 0;
		if (WIFEXITED(status))
			last = WEXITSTATUS(status) == 1;
		return last;
	}

	scanner = fork();
	if (scanner == 0) {
		_exit(scan_kali_root());
	}
	if (scanner < 0) {
		scanner = 0;
		return last;
	}
	return last;
}

static void finish(int choice)
{
	int fd = open(CHOICE_FILE, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (fd >= 0) {
		const char *tag = items[choice].tag;
		(void)write(fd, tag, strlen(tag));
		(void)write(fd, "\n", 1);
		close(fd);
	}
	/* Leave a readable trace for the initramfs debug log. */
	fprintf(stderr, "bootmenu: selected %s\n", items[choice].tag);
}

int main(int argc, char **argv)
{
	(void)argc;
	(void)argv;

	/* Single-shot: a second run (e.g. after a failed boot) must not loop. */
	if (access("/run/bootmenu.done", F_OK) == 0) {
		finish(0);
		return 0;
	}
	int done = open("/run/bootmenu.done", O_WRONLY | O_CREAT, 0644);
	if (done >= 0)
		close(done);

	/* Clear a stale "boot-recovery": if we ever power-cycle inside the menu,
	 * LK must return to the normal boot partition, not loop back here.
	 * Doing it here (not only in /init) keeps the BCB state visible on the
	 * screen and makes the write independent of busybox. */
	if (find_misc() == 0)
		misc_ok = bcb_set("") == 0;

	kali_present = have_kali_root();
	if (!kali_present) {
		/* A stick plugged in at power-on can take a moment to enumerate. */
		struct timespec ts = { 0, 200000000 };
		for (int i = 0; i < 10 && !kali_present; i++) {
			nanosleep(&ts, NULL);
			kali_present = have_kali_root();
		}
	}
	selected = kali_present ? IDX_USB : IDX_ANDROID;
	if (argc > 1) {
		manual = 1;
		for (int i = 0; i < NITEMS; i++)
			if (!strcmp(argv[1], items[i].tag))
				selected = i;
	}

	tty = open("/dev/tty0", O_WRONLY | O_NOCTTY);
	find_devs();

	struct timespec start;
	clock_gettime(CLOCK_MONOTONIC, &start);

	for (;;) {
		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		int elapsed = (int)(now.tv_sec - start.tv_sec);
		int left = TIMEOUT_SEC - elapsed;
		if (left <= 0)
			break;

		if (!manual) {
			int present = have_kali_root();
			if (present != kali_present) {
				kali_present = present;
				selected = present ? IDX_USB : IDX_ANDROID;
			}
		}

		char status[96];
		snprintf(status, sizeof(status),
			 "Booting %s in %d s", items[selected].label, left);
		draw(status);

		struct pollfd pfd[MAX_DEVS];
		for (int i = 0; i < ndevs; i++) {
			pfd[i].fd = devs[i];
			pfd[i].events = POLLIN;
			pfd[i].revents = 0;
		}
		int pr = poll(pfd, ndevs, 500);
		if (pr <= 0)
			continue;
		for (int i = 0; i < ndevs; i++) {
			if (!(pfd[i].revents & POLLIN))
				continue;
			int key = key_from_fd(devs[i]);
			if (key == KEY_VOLUMEUP) {
				selected = (selected + NITEMS - 1) % NITEMS;
				manual = 1;
			} else if (key == KEY_VOLUMEDOWN) {
				selected = (selected + 1) % NITEMS;
				manual = 1;
			} else if (key == KEY_POWER) {
				goto out;
			}
		}
	}
out:
	finish(selected);
	if (tty >= 0) {
		static const char clear[] = "\033[2J\033[H\033[?25h";
		(void)write(tty, clear, sizeof(clear) - 1);
	}
	return 0;
}
