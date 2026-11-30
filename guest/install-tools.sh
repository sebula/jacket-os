#!/bin/sh
# install-tools.sh <version>: Jacket's tools into this GPU machine, from the folder this script is in (Jacket.app
# copies its own tools there, on the Mac folder the machine shares, and runs this as root when the machine's
# version differs). Takes effect at once, except the vendor boot scripts and the services, at the next start.
#   bin/ -> /usr/local/bin   boot/ -> jacket-gpu.service, jacket-guest-boot.sh, vendors/   user.sh -> jacket-user
#   jacket-seed -> /usr/local/sbin
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
V=${1:?version}
for b in "$HERE"/bin/*; do if [ -f "$b" ]; then install -m 755 "$b" "/usr/local/bin/$(basename "$b")"; fi; done
install -m 755 "$HERE/boot/jacket-guest-boot.sh" /usr/local/sbin/jacket-guest-boot.sh
install -d /usr/local/lib/jacket
for v in "$HERE"/boot/vendors/*.sh; do install -m 755 "$v" "/usr/local/lib/jacket/vendor-$(basename "$v")"; done
install -m 755 "$HERE/user.sh" /usr/local/sbin/jacket-user
[ -f "$HERE/jacket-seed" ] && install -m 755 "$HERE/jacket-seed" /usr/local/sbin/jacket-seed
if ! cmp -s "$HERE/boot/jacket-gpu.service" /etc/systemd/system/jacket-gpu.service; then
  install -m 644 "$HERE/boot/jacket-gpu.service" /etc/systemd/system/jacket-gpu.service
  systemctl daemon-reload
fi
mkdir -p /var/lib/jacket && echo "$V" > /var/lib/jacket/tools-version
echo "Jacket's tools $V installed"
