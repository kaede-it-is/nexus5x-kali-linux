#!/bin/bash
# make-release-assets.sh: collect the small, shareable release files and write
# out/release/SHA256SUMS.  The 12 GiB Kali root filesystem is deliberately not
# copied here: see PUBLISHING.md, it must be a clean rebuild and split into
# <2 GiB parts for a GitHub release.
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
OUT=$TOP/out/release

rm -rf "$OUT"
mkdir -p "$OUT"

assets=(
	boot-kali-rev-10-dualboot-keep.img
	boot-kali-rev-101-dualboot-keep.img
	boot-kali-rev-10-nbd.img
	boot-kali-rev-101-nbd.img
	android-boot-norestore.img
	initramfs.cpio.gz
)

missing=0
for f in "${assets[@]}"; do
	if [ -f "$TOP/out/$f" ]; then
		cp "$TOP/out/$f" "$OUT/$f"
	else
		echo "make-release-assets: missing out/$f" >&2
		missing=1
	fi
done

for f in README.md KALI.md PUBLISHING.md LICENSE; do
	cp "$TOP/$f" "$OUT/$f"
done

(cd "$OUT" && sha256sum -- * > SHA256SUMS)

echo
echo "release assets in $OUT"
ls -lh "$OUT"
echo
echo "next:"
echo "  git tag -a v0.3.0 -m 'Kali, Waydroid, dual-boot and monitor mode'"
echo "  git push origin v0.3.0"
echo "  gh release create v0.3.0 $OUT/* --title 'Kali + Waydroid + dual-boot (6.12.112)' --notes-file RELEASE_NOTES.md"
echo
echo "The Kali root filesystem is not included.  Build a clean one, audit it"
echo "with scripts/check-release-secrets.sh, then compress and split it as"
echo "described in PUBLISHING.md."

exit "$missing"
