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
  "$SUITE" "$W" "$MIRROR"
# Source lists for the suite, its updates and its security updates (packages carry the version they were built
# at, which may be in any of them). mmdebstrap removes the package lists when it is done: fetched again here.
K=/usr/share/keyrings/debian-archive-keyring.gpg
SEC=http://security.debian.org/debian-security
case $MIRROR in */snapshot.debian.org/archive/debian/*) SEC=$(echo "$MIRROR" | sed 's|/archive/debian/|/archive/debian-security/|');; esac
{ echo "deb-src [signed-by=$K] $MIRROR $SUITE main"
  echo "deb-src [signed-by=$K] $MIRROR $SUITE-updates main"
  echo "deb-src [signed-by=$K] $SEC $SUITE-security main"; } > "$W/etc/apt/sources.list.d/jacket-src.list"
cp /etc/resolv.conf "$W/etc/resolv.conf"
mount -t proc proc "$W/proc"; trap 'umount "$W/proc" 2>/dev/null || true' EXIT
chroot "$W" apt-get update -qq
mkdir -p "$W/sources"
sed -n 's/.* source=\([^ ]*\) \(.*\)$/\1=\2/p' "$M" | sort -u > "$W/list"
echo "$(wc -l < "$W/list") source packages"
MISSING=0
while read -r s; do
  chroot "$W" sh -c "cd /sources && apt-get source --download-only -qq '$s'" >/dev/null 2>&1 \
    || { echo "not found: $s"; MISSING=$((MISSING + 1)); }
done < "$W/list"
find "$W/sources" -mindepth 1 -maxdepth 1 -exec mv {} "$OUT/sources/" \;
umount "$W/proc"; trap - EXIT; rm -rf "$W"
du -sh "$OUT/sources"
[ "$MISSING" = 0 ] || { echo "sources.sh: $MISSING not found (use a snapshot.debian.org MIRROR to pin)"; exit 1; }
