#!/bin/sh
# sources.sh <out-dir>: the source of every Debian package in an image built by build.sh, by the exact versions
# in <out-dir>/manifest.txt, into <out-dir>/sources/ (Debian source packages: .dsc, .orig and .debian files).
# With nvidia/ (NVIDIA's module source and Jacket's patch, from build.sh), that is the source for everything
# open-source in the image; it is published next to each image release. Runs as root with mmdebstrap.
set -eu
OUT=$(cd "${1:?out dir}" && pwd)
M=$OUT/manifest.txt
[ -f "$M" ] || { echo "sources.sh: no $M (run build.sh first)"; exit 1; }
SUITE=$(sed -n 's/^suite //p' "$M"); MIRROR=$(sed -n 's/^mirror //p' "$M")
W=$OUT/srcwork
rm -rf "$W" && mkdir -p "$OUT/sources"
mmdebstrap --mode=root --variant=apt --components=main \
  --setup-hook='echo "deb-src [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] '"$MIRROR $SUITE"' main" >> "$1/etc/apt/sources.list"' \
  "$SUITE" "$W" "$MIRROR"
mount -t proc proc "$W/proc"; trap 'umount "$W/proc" 2>/dev/null || true' EXIT
mkdir -p "$W/sources"
sed -n 's/.* source=\([^ ]*\) \(.*\)$/\1=\2/p' "$M" | sort -u > "$W/list"
echo "$(wc -l < "$W/list") source packages"
MISSING=0
while read -r s; do
  chroot "$W" sh -c "cd /sources && apt-get source --download-only -qq '$s'" >/dev/null 2>&1 \
    || { echo "not found: $s"; MISSING=$((MISSING + 1)); }
done < "$W/list"
mv "$W"/sources/* "$OUT/sources/"
umount "$W/proc"; trap - EXIT; rm -rf "$W"
du -sh "$OUT/sources"
[ "$MISSING" = 0 ] || { echo "sources.sh: $MISSING not found (use a snapshot.debian.org MIRROR to pin)"; exit 1; }
