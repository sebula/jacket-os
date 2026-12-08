#!/bin/sh
# Run once in the guest (as root): keep everything but CUDA programs off the card-visible NUMA node, so
# services, shells and their file cache do not fill the window. Persistent (systemd drop-ins).
# CUDA programs start through jacket-run, which allows both nodes. Also installs jacket-gpu.service
# (boot/jacket-guest-boot.sh): the card's vendor driver loaded at boot and unloaded cleanly at shutdown.
# Run from a copy of this repository's guest/ folder: bin/, boot/ and boot/vendors/.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
install -m 755 "$HERE/boot/jacket-guest-boot.sh" /usr/local/sbin/jacket-guest-boot.sh
install -m 644 "$HERE/boot/jacket-gpu.service" /etc/systemd/system/jacket-gpu.service
install -d /usr/local/lib/jacket
for v in "$HERE"/boot/vendors/*.sh; do                  # one start/stop script per GPU vendor
  install -m 755 "$v" "/usr/local/lib/jacket/vendor-$(basename "$v")"
done
install -m 755 "$HERE/bin/jacket-run" /usr/local/bin/jacket-run
install -m 755 "$HERE/bin/jacket-inventory" /usr/local/bin/jacket-inventory   # GPU software, for Jacket's app
install -m 755 "$HERE/bin/jacket-cuda" /usr/local/bin/jacket-cuda             # CUDA toolkits, from the app
mkdir -p /opt/jacket/bin
NODE=${1:-1}
for unit in system.slice user.slice init.scope; do
  systemctl set-property "$unit" AllowedMemoryNodes=0
done
# The card's link locked at the speed it has when the driver loads, Gen2 to Gen4 allowed (Jacket holds it at the
# most the card and the box can do, image/files/etc/default/jacket-gpu). Needs the card behind jacket-root-port
# (Jacket's ROOTPORT=1).
[ -f /etc/default/jacket-gpu ] || echo 'NV_EXTRA="NVreg_RegistryDwords=RMPcieLinkSpeed=0x80000015"' > /etc/default/jacket-gpu
systemctl daemon-reload
systemctl enable jacket-gpu.service
echo "node $NODE is now kept for jacket-run programs:"
for unit in system.slice user.slice init.scope; do
  printf '  %-13s %s\n' "$unit" "$(cat /sys/fs/cgroup/$unit/cpuset.mems.effective 2>/dev/null)"
done
