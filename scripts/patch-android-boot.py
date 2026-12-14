#!/usr/bin/env python3
"""Remove Android's install-recovery service from a boot image's ramdisk.

Stock Android starts ``flash_recovery`` from init.rc on every boot; it applies
/system/recovery-from-boot.p and puts the stock recovery back.  That is why a
custom recovery flashed with fastboot disappears after the next Android boot
(and why the Nexus 5X dual-boot menu "does nothing").

This rewrites the boot ramdisk, and optionally the kernel (--kernel), leaving
the addresses, command line and the rest of the header verbatim.  The system
partition is not touched, so dm-verity is unaffected.

    scripts/patch-android-boot.py boot.img boot-norestore.img
    scripts/patch-android-boot.py boot.img boot-nethunter.img \
        --kernel arch/arm64/boot/Image.gz-dtb

The output can be flashed with ``fastboot flash boot`` or tried with
``fastboot boot`` first.
"""
import gzip
import hashlib
import os
import struct
import subprocess
import sys
import tempfile


def pages(n, page):
    return (n + page - 1) // page * page


def remove_service(init_rc):
    """Delete a `service flash_recovery ...` block, keep everything else."""
    with open(init_rc, "r", encoding="utf-8", errors="surrogateescape") as f:
        lines = f.readlines()
    out = []
    skip = False
    removed = 0
    for line in lines:
        if line.startswith("service flash_recovery "):
            skip = True
            removed += 1
            continue
        if skip:
            if line[:1] in (" ", "\t"):
                continue
            if line.strip() == "":
                skip = False
                out.append(line)
                continue
            skip = False
        out.append(line)
    if not removed:
        return 0
    with open(init_rc, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.writelines(out)
    return removed


def main():
    args = [a for a in sys.argv[1:]]
    kernel_file = None
    if "--kernel" in args:
        i = args.index("--kernel")
        try:
            kernel_file = args[i + 1]
        except IndexError:
            sys.exit("--kernel needs a file")
        del args[i:i + 2]
    if len(args) != 2:
        sys.exit("usage: patch-android-boot.py IN_BOOT.img OUT_BOOT.img "
                 "[--kernel Image.gz-dtb]")
    src, dst = args
    img = open(src, "rb").read()
    if img[:8] != b"ANDROID!":
        sys.exit(f"{src}: not an Android boot image")

    (ksize, kaddr, rsize, raddr, ssize, saddr, tags, page,
     hdrver, osver) = struct.unpack_from("<10I", img, 8)
    if hdrver != 0:
        sys.exit(f"{src}: header version {hdrver} is not supported (v0 only)")

    off = page + pages(ksize, page)
    kernel = img[page:page + ksize]
    ramdisk = img[off:off + rsize]
    off += pages(rsize, page)
    second = img[off:off + ssize]
    if kernel_file:
        kernel = open(kernel_file, "rb").read()
        if not kernel:
            sys.exit(f"{kernel_file}: empty kernel")

    with tempfile.TemporaryDirectory() as td:
        cpio = gzip.decompress(ramdisk)
        subprocess.run(["cpio", "-idmu", "--no-absolute-filenames", "--quiet"],
                       input=cpio, cwd=td, check=True)
        init_rc = os.path.join(td, "init.rc")
        if not os.path.exists(init_rc):
            sys.exit("init.rc not found in the boot ramdisk")
        removed = remove_service(init_rc)
        if not removed:
            sys.exit("flash_recovery service not found (already patched?)")
        listing = subprocess.run(["find", ".", "-mindepth", "1", "-print0"], cwd=td,
                                 stdout=subprocess.PIPE, check=True).stdout
        cpio = subprocess.run(
            ["cpio", "--null", "-o", "-H", "newc", "--owner=0:0",
             "--reproducible", "--quiet"],
            input=listing, cwd=td, stdout=subprocess.PIPE, check=True).stdout
        new_ramdisk = gzip.compress(cpio, compresslevel=9, mtime=0)

    hdr = bytearray(img[:page])
    struct.pack_into("<I", hdr, 16, len(new_ramdisk))
    sha = hashlib.sha1()
    for blob in (kernel, new_ramdisk, second, b""):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    hdr[576:576 + 20] = sha.digest()

    out = bytes(hdr)
    out += kernel.ljust(pages(len(kernel), page), b"\0")
    out += new_ramdisk.ljust(pages(len(new_ramdisk), page), b"\0")
    if second:
        out += second.ljust(pages(len(second), page), b"\0")
    with open(dst, "wb") as f:
        f.write(out)

    print(f"{dst}: kernel {len(kernel)} B, ramdisk {len(ramdisk)} -> "
          f"{len(new_ramdisk)} B, image {len(out)} B")


if __name__ == "__main__":
    main()
