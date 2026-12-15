#!/bin/sh
# user.sh <name> <uid> <gid> [share-path]: run once in the guest, as root.
# Makes the guest user Jacket's commands run as, matching the Mac user (same name and uid, so files made on
# either side have the right owner), with its own home inside the guest (Linux caches and binaries do not
# land in the Mac's home), and mounts the Mac folder QEMU shares (tag macshare) at the same path as on the
# Mac (default /Users). KEYS (default /home/ubuntu/.ssh/authorized_keys) is the file of SSH keys authorised for it.
set -e
NAME=${1:?name}; UID_=${2:?uid}; GID_=${3:?gid}; SHARE=${4:-/Users}
getent group "$GID_" >/dev/null || groupadd -g "$GID_" "mac$GID_"
id -u "$NAME" >/dev/null 2>&1 || useradd -m -d "/home/$NAME" -s /bin/bash -u "$UID_" -g "$GID_" "$NAME"
echo "$NAME ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/jacket-$NAME"; chmod 440 "/etc/sudoers.d/jacket-$NAME"
install -d -m 700 -o "$NAME" -g "$GID_" "/home/$NAME/.ssh"
install -m 600 -o "$NAME" -g "$GID_" "${KEYS:-/home/ubuntu/.ssh/authorized_keys}" "/home/$NAME/.ssh/authorized_keys"
mkdir -p "$SHARE"
# The Mac folder: virtio-fs (tag macfs, QEMU's virtio-fs-mac), or with SHAREFS=9p QEMU's 9p (tag macshare).
# Written only when it changes, and systemd told then: an fstab newer than systemd's last reload makes every
# later mount (each project command makes several) print a hint.
if [ "${SHAREFS:-virtiofs}" = 9p ]; then
  LINE="macshare $SHARE 9p trans=virtio,version=9p2000.L,msize=4194304,cache=mmap,nofail,x-systemd.device-timeout=5 0 0"
else
  LINE="macfs $SHARE virtiofs nofail,x-systemd.device-timeout=5 0 0"
fi
if ! grep -qxF "$LINE" /etc/fstab || [ "$(grep -c " $SHARE " /etc/fstab)" != 1 ]; then
  sed -i "\| $SHARE |d" /etc/fstab
  echo "$LINE" >> /etc/fstab
  systemctl daemon-reload 2>/dev/null || true
fi
mountpoint -q "$SHARE" || mount "$SHARE" || true
# The Mac's other drives (external, network), when the Mac shares them (tag macvol, QEMU's reserve=Jacket): at
# /Volumes, the same paths as on the Mac. /Volumes/Jacket stays this machine's own disk (jacket-handd binds / there,
# the path the Mac has it at): QEMU shows an empty folder of that name, and it is bound again here when the drives'
# mount came after jacket-handd's. Mounted here, not in fstab, so a machine started without them waits for nothing.
if [ "${SHAREFS:-virtiofs}" != 9p ] && [ "$(findmnt -n -o FSTYPE /Volumes 2>/dev/null)" != virtiofs ]; then
  mkdir -p /Volumes
  if mount -t virtiofs macvol /Volumes 2>/dev/null; then
    mountpoint -q /Volumes/Jacket || mount --bind / /Volumes/Jacket || true
  fi
fi
echo "user $NAME ($(id -u "$NAME"):$(id -g "$NAME")), $SHARE: $(mountpoint "$SHARE"), /Volumes: $(findmnt -n -o FSTYPE /Volumes || echo not shared)"
