#!/usr/bin/env python3
# Unpack an Android boot image (v0/v1/v2) into raw kernel/ramdisk/dtb/cmdline.
#
#   unpack-android-boot.py boot.img OUTDIR
#
# The kernel is decompressed if it is gzip/xz/lz4 (kexec wants a raw arm64
# Image).  The DTB is taken from the v2 header, the second area, or from the
# end of the kernel, whichever is present.
import gzip
import lzma
import os
import struct
import sys

MAGIC = b"ANDROID!"


def find_fdt(data):
    off = data.find(b"\xd0\x0d\xfe\xed")
    if off < 0:
        return None
    size = struct.unpack(">I", data[off + 4:off + 8])[0]
    if size < 40 or off + size > len(data):
        return None
    return data[off:off + size]


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: unpack-android-boot.py boot.img OUTDIR")
    img = open(sys.argv[1], "rb").read()
    outdir = sys.argv[2]
    os.makedirs(outdir, exist_ok=True)

    if img[:8] != MAGIC:
        sys.exit("not an Android boot image")
    fields = struct.unpack_from("<10I", img, 8)
    ksize, kaddr, rsize, raddr, ssize, saddr, tags, page = fields[:8]
    header_version = fields[8]
    os_version = fields[9]
    name = img[48:64].split(b"\0")[0].decode(errors="replace")
    cmdline = img[64:64 + 512].split(b"\0")[0].decode(errors="replace")
    extra = img[608:608 + 1024].split(b"\0")[0].decode(errors="replace")
    if extra:
        cmdline = (cmdline + " " + extra).strip()

    dtb = b""
    if header_version >= 2:
        dtb_size = struct.unpack_from("<I", img, 1648)[0]
        dtb_addr = struct.unpack_from("<Q", img, 1652)[0]
        hdr_size = struct.unpack_from("<I", img, 1644)[0]
    else:
        dtb_size = 0
        dtb_addr = 0
        hdr_size = 0

    def pages(n):
        return (n + page - 1) // page * page

    off = page
    kernel = img[off:off + ksize]
    off += pages(ksize)
    ramdisk = img[off:off + rsize]
    off += pages(rsize)
    second = img[off:off + ssize]
    off += pages(ssize)
    if header_version >= 2 and dtb_size:
        # v2 puts the DTB after the second stage, page aligned.
        dtb = img[off:off + dtb_size]
    elif ssize:
        dtb = find_fdt(second)
    if not dtb:
        dtb = find_fdt(kernel) or find_fdt(second)

    # A gzipped Android kernel also has the DTB appended after the gzip
    # stream; keep it separately and decompress only the kernel.
    if kernel[:2] == b"\x1f\x8b":
        import zlib
        d = zlib.decompressobj(16 + zlib.MAX_WBITS)
        raw = d.decompress(kernel) + d.flush()
        tail = d.unused_data
        kernel = raw
        if not dtb:
            dtb = find_fdt(tail)
    elif kernel[:6] == b"\xfd7zXZ\x00":
        kernel = lzma.decompress(kernel)
    elif kernel[:4] == b"\x04\x22\x4d\x18":
        try:
            import lz4.frame
            kernel = lz4.frame.decompress(kernel)
        except Exception:
            sys.exit("lz4 kernel but python-lz4 is missing")

    if not cmdline:
        cmdline = "console=tty0 androidboot.hardware=bullhead"

    open(os.path.join(outdir, "Image"), "wb").write(kernel)
    open(os.path.join(outdir, "ramdisk"), "wb").write(ramdisk)
    if dtb:
        open(os.path.join(outdir, "dtb"), "wb").write(dtb)
    open(os.path.join(outdir, "cmdline"), "w").write(cmdline + "\n")
    if second and not dtb:
        open(os.path.join(outdir, "second"), "wb").write(second)

    print(f"name={name!r} page={page} header={header_version} os={os_version}")
    print(f"kernel={len(kernel)} ramdisk={len(ramdisk)} second={len(second)} "
          f"dtb={len(dtb)}")
    print(f"cmdline={cmdline}")
    print(f"wrote {outdir}")


if __name__ == "__main__":
    main()
