#!/bin/sh
# build.sh <out-dir>: builds Jacket's GPU machine: Debian minimal (arm64), Debian's arm64 kernel, NVIDIA's open
# kernel modules with Jacket's patches built for that kernel, and Jacket's guest tools. NVIDIA's driver software
# (libcuda, nvidia-smi, GSP firmware) is not in the image: the user installs it from Jacket's app.
#
# Runs as root on arm64 Debian or Ubuntu with mmdebstrap, qemu-utils, e2fsprogs, curl and patch.
# Writes to <out-dir>:
#   jacket-os.qcow2   the disk (ext4, no partition table; root=/dev/vda)
#   vmlinuz (gzipped), initrd.img
#   machine.conf      which files Jacket's app boots
#   manifest.txt      every package and version in the image, and the kernel and NVIDIA module versions
#   system.tar.gz     the system update for machines made from an earlier image (guest/bin/jacket-system): the
#                     kernel's modules (Jacket's NVIDIA modules among them) and libjacketreg.so; with vmlinuz,
#                     initrd.img and machine.conf, Jacket's app updates such a machine in place at its next start
#   nvidia/           NVIDIA's module source as fetched, and Jacket's patches (the modules' source; MIT/GPL-2.0)
# sources.sh <out-dir> then fetches the source of every Debian package in the image.
#
# SUITE (default trixie), MIRROR (default deb.debian.org; a snapshot.debian.org URL pins the packages),
# SIZE (the disk's size as Linux sees it, default 256G: a limit, not a reservation; the file on the Mac grows only
# with what is written).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(mkdir -p "${1:?out dir}" && cd "$1" && pwd)
SUITE=${SUITE:-trixie}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
SIZE=${SIZE:-256G}
NV=$(cat "$HERE/nvidia/VERSION")
[ "$(id -u)" = 0 ] || { echo "build.sh: run as root"; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "build.sh: needs an arm64 machine"; exit 1; }
W=$OUT/work
say() { echo "== $*"; }
# inroot <dir> <command...>: a command in a built tree, with /proc and the few device nodes it needs. No bind
# mounts of the host's /dev, so removing the work folder can never reach the host's devices.
inroot() {
  d=$1; shift
  for n in null:1:3 zero:1:5 random:1:8 urandom:1:9; do
    f=$d/dev/${n%%:*}; [ -e "$f" ] || mknod -m 666 "$f" c "$(echo "$n" | cut -d: -f2)" "${n##*:}"
  done
  mountpoint -q "$d/proc" || mount -t proc proc "$d/proc"
  chroot "$d" "$@"
}
unmount_all() { for m in "$W"/*/proc; do mountpoint -q "$m" 2>/dev/null && umount "$m"; done; return 0; }
trap unmount_all EXIT
unmount_all; rm -rf "$W" && mkdir -p "$W"

# Docs, man pages and translations stay out; each package's copyright file stays (licences).
NODOC="--dpkgopt=path-exclude=/usr/share/doc/* --dpkgopt=path-include=/usr/share/doc/*/copyright
 --dpkgopt=path-exclude=/usr/share/man/* --dpkgopt=path-exclude=/usr/share/info/*
 --dpkgopt=path-exclude=/usr/share/locale/* --dpkgopt=path-include=/usr/share/locale/locale.alias"

say "root file system ($SUITE)"
PKGS=$(grep -v '^#' "$HERE/image/packages" | grep . | paste -sd, -)
set -f   # NODOC's patterns are for dpkg, not the shell
# shellcheck disable=SC2086
mmdebstrap --mode=root --variant=minbase --include="$PKGS" $NODOC \
  --components=main "$SUITE" "$W/root" "$MIRROR"
set +f
R=$W/root
KVER=$(ls "$R/lib/modules")
say "kernel $KVER"

say "build tools for kernel $KVER"
mmdebstrap --mode=root --variant=buildd --include="linux-headers-$KVER,ca-certificates" \
  --components=main "$SUITE" "$W/build" "$MIRROR"

say "NVIDIA open kernel modules $NV with Jacket's patches"
mkdir -p "$OUT/nvidia"
TAR=$OUT/nvidia/open-gpu-kernel-modules-$NV.tar.gz
[ -s "$TAR" ] || curl -sfL -o "$TAR" "https://github.com/NVIDIA/open-gpu-kernel-modules/archive/refs/tags/$NV.tar.gz"
cp "$HERE"/nvidia/*.patch "$OUT/nvidia/"
mkdir -p "$W/build/src"
tar -xzf "$TAR" -C "$W/build/src"
NVSRC=/src/open-gpu-kernel-modules-$NV
for P in "$HERE"/nvidia/*.patch; do (cd "$W/build$NVSRC" && patch -p1 -s < "$P"); done
cp "$HERE/guest/lib/jacket_reg.c" "$W/build/src/"
inroot "$W/build" sh -c "cd $NVSRC && make -s -j$(nproc) modules KERNEL_UNAME=$KVER >/src/make.log 2>&1 \
  || { tail -40 /src/make.log; exit 1; }
  gcc -O2 -shared -fPIC -I$NVSRC/src/common/sdk/nvidia/inc -I$NVSRC/src/nvidia/arch/nvalloc/unix/include \
    -I$NVSRC/kernel-open/common/inc \
    -o /src/libjacketreg.so /src/jacket_reg.c"
D=$R/lib/modules/$KVER/updates/nvidia
mkdir -p "$D"
for m in "$W/build$NVSRC"/kernel-open/*.ko; do
  strip --strip-debug -o "$D/$(basename "$m")" "$m"
done
# jacket_naa (guest/modules/jacket-naa, GPL-2.0): no alignment faults for ordered loads and stores that cross 16
# bytes, which x86 emulation (FEX) uses for every x86 memory access. Loaded at boot.
cp -r "$HERE/guest/modules/jacket-naa" "$W/build/src/"
inroot "$W/build" sh -c "make -s -C /lib/modules/$KVER/build M=/src/jacket-naa modules >/src/naa.log 2>&1 \
  || { tail -20 /src/naa.log; exit 1; }"
mkdir -p "$R/lib/modules/$KVER/updates/jacket" "$R/etc/modules-load.d"
strip --strip-debug -o "$R/lib/modules/$KVER/updates/jacket/jacket_naa.ko" "$W/build/src/jacket-naa/jacket_naa.ko"
echo jacket_naa > "$R/etc/modules-load.d/jacket-naa.conf"
# jacket_idlepoll (guest/modules/jacket-idlepoll, GPL-2.0): idle CPUs poll before halting (adaptive, up to 200 us,
# only on CPUs woken soon after they halt), as a halted virtual CPU is slow to wake. Loaded at boot.
cp -r "$HERE/guest/modules/jacket-idlepoll" "$W/build/src/"
inroot "$W/build" sh -c "make -s -C /lib/modules/$KVER/build M=/src/jacket-idlepoll modules >/src/idlepoll.log 2>&1 \
  || { tail -20 /src/idlepoll.log; exit 1; }"
strip --strip-debug -o "$R/lib/modules/$KVER/updates/jacket/jacket_idlepoll.ko" "$W/build/src/jacket-idlepoll/jacket_idlepoll.ko"
echo jacket_idlepoll > "$R/etc/modules-load.d/jacket-idlepoll.conf"
# Debian's arm64 kernel (not the cloud one: that has no DRM, which the card's display driver, nvidia-drm, and a
# Wayland compositor on the card need) carries nouveau, which would take the card before NVIDIA's driver does.
# Removed from the modules, so a machine updated in place (system.tar.gz) has none either.
rm -rf "$R/lib/modules/$KVER/kernel/drivers/gpu/drm/nouveau"
inroot "$R" depmod "$KVER"

say "Jacket's guest tools"
G=$HERE/guest
install -m 755 "$G/boot/jacket-guest-boot.sh" "$R/usr/local/sbin/jacket-guest-boot.sh"
install -m 644 "$G/boot/jacket-gpu.service" "$R/etc/systemd/system/jacket-gpu.service"
install -d "$R/usr/local/lib/jacket"
for v in "$G"/boot/vendors/*.sh; do install -m 755 "$v" "$R/usr/local/lib/jacket/vendor-$(basename "$v")"; done
for b in "$G"/bin/*; do   # files only (a stray __pycache__ folder failed CI)
  if [ -f "$b" ]; then install -m 755 "$b" "$R/usr/local/bin/$(basename "$b")"; fi
done
install -m 755 "$G/user.sh" "$R/usr/local/sbin/jacket-user"
install -m 644 "$W/build/src/libjacketreg.so" "$R/usr/local/lib/libjacketreg.so"
install -d "$R/opt/jacket/bin" "$R/mnt/data"
cp -R "$HERE/image/files/." "$R/"

# The system's version: the kernel, NVIDIA's modules, and Jacket's changes to them. A machine on another version is
# updated (jacket-system) when Jacket's app carries this image.
SYSTEM="$KVER/$NV/$(cat "$HERE"/nvidia/*.patch "$HERE/guest/lib/jacket_reg.c" | sha256sum | cut -c1-8)"
install -d "$R/var/lib/jacket"
echo "$SYSTEM" > "$R/var/lib/jacket/system-version"

say "configuration"
inroot "$R" systemctl enable -q systemd-networkd systemd-resolved jacket-seed jacket-gpu
inroot "$R" systemctl mask -q systemd-networkd-wait-online
ln -sf /run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
rm -f "$R"/etc/ssh/ssh_host_*                    # made at first boot (jacket-seed)
: > "$R/etc/machine-id"                           # made at first boot
inroot "$R" update-initramfs -u -k "$KVER" >/dev/null
inroot "$R" apt-get clean
rm -rf "$R"/var/lib/apt/lists/* "$R"/var/log/*.log "$R"/var/cache/debconf/*-old

{
  echo "suite $SUITE"; echo "mirror $MIRROR"; echo "kernel $KVER"; echo "nvidia-open-modules $NV (+ $(cd "$HERE/nvidia" && ls *.patch | paste -sd, -))"
  echo; inroot "$R" dpkg-query -W -f '${binary:Package} ${Version} source=${source:Package} ${source:Version}\n'
} > "$OUT/manifest.txt"
unmount_all

say "system update ($SYSTEM)"
S=$W/system
rm -rf "$S" && mkdir -p "$S/modules" "$S/lib"
cp -a "$R/lib/modules/$KVER" "$S/modules/"
cp -p "$R/usr/local/lib/libjacketreg.so" "$S/lib/"
echo "$SYSTEM" > "$S/SYSTEM"
tar -C "$S" --owner=0 --group=0 -czf "$OUT/system.tar.gz" SYSTEM modules lib

say "disk"
gzip -9 -n -c "$R/boot/vmlinuz-$KVER" > "$OUT/vmlinuz"   # QEMU boots a gzipped arm64 kernel: 31 MB -> 12 MB
cp "$R/boot/initrd.img-$KVER" "$OUT/initrd.img"
rm -f "$W/disk.raw"
truncate -s "$SIZE" "$W/disk.raw"
mke2fs -q -t ext4 -L jacketroot -E lazy_itable_init=1,lazy_journal_init=1 -d "$R" "$W/disk.raw"
qemu-img convert -c -O qcow2 "$W/disk.raw" "$OUT/jacket-os.qcow2"
cat > "$OUT/machine.conf" <<EOF
# Jacket GPU machine ($SUITE, kernel $KVER, NVIDIA modules $NV). Read by Jacket's app.
DISK=jacket-os.qcow2
KERNEL=vmlinuz
INITRD=initrd.img
ROOT=/dev/vda
SYSTEM=$SYSTEM
EOF
du -sh "$R" | sed 's/^/root file system: /'
ls -l "$OUT/jacket-os.qcow2" "$OUT/vmlinuz" "$OUT/initrd.img" | awk '{print $5, $9}'
unmount_all; rm -rf "$W"
say "done: $OUT"
