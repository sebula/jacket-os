#!/bin/sh
# install-tools.sh <version>: Jacket's tools into this GPU machine, from the folder this script is in (Jacket.app
# copies its own tools there, on the Mac folder the machine shares, and runs this as root when the machine's
# version differs). Takes effect at once, except the vendor boot scripts and the services, at the next start.
#   bin/ -> /usr/local/bin   boot/ -> jacket-gpu.service, jacket-guest-boot.sh, vendors/   user.sh -> jacket-user
#   jacket-seed -> /usr/local/sbin
#   units/*.service -> /etc/systemd/system, enabled and (re)started: more services of Jacket's (their programs in bin/)
#   packages -> Debian packages those need, one a line, installed when missing (the machine's network, once)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
V=${1:?version}
for b in "$HERE"/bin/*; do if [ -f "$b" ]; then install -m 755 "$b" "/usr/local/bin/$(basename "$b")"; fi; done
# What earlier tools put here and these do not have: llama.cpp, an app plugin now (jacket-app), and its service tool.
rm -f /usr/local/bin/jacket-service; rm -rf /usr/local/llama.cpp
# lib/ -> /usr/local/lib/jacket: libraries of Jacket's that do not come with the image (x86_64/libjacketreg.so)
# Each file only when it changed, and as a new file renamed over the old: never written into in place. Running
# programs have these libraries loaded (libjacketreg.so in every program on the card, apps' and Docker's); one written
# over under them crashes them (Unsloth's server did, at each update, 2026-12-02). A renamed-over file stays theirs.
if [ -d "$HERE/lib" ]; then
  (cd "$HERE/lib" && find . -type d) | while read -r d; do mkdir -p "/usr/local/lib/jacket/$d"; done
  (cd "$HERE/lib" && find . -type f) | while read -r f; do
    cmp -s "$HERE/lib/$f" "/usr/local/lib/jacket/$f" && continue
    cp -p "$HERE/lib/$f" "/usr/local/lib/jacket/$f.new.$$" && mv -f "/usr/local/lib/jacket/$f.new.$$" "/usr/local/lib/jacket/$f"
  done
  # Plugins Jacket no longer carries: gone here too (their installed containers are removed by Jacket's app).
  for d in /usr/local/lib/jacket/apps/*/; do
    [ -d "$d" ] && [ ! -d "$HERE/lib/apps/$(basename "$d")" ] && rm -rf "$d"
  done
fi
install -m 755 "$HERE/boot/jacket-guest-boot.sh" /usr/local/sbin/jacket-guest-boot.sh
install -d /usr/local/lib/jacket
for v in "$HERE"/boot/vendors/*.sh; do install -m 755 "$v" "/usr/local/lib/jacket/vendor-$(basename "$v")"; done
install -m 755 "$HERE/user.sh" /usr/local/sbin/jacket-user
[ -f "$HERE/jacket-seed" ] && install -m 755 "$HERE/jacket-seed" /usr/local/sbin/jacket-seed
if ! cmp -s "$HERE/boot/jacket-gpu.service" /etc/systemd/system/jacket-gpu.service; then
  install -m 644 "$HERE/boot/jacket-gpu.service" /etc/systemd/system/jacket-gpu.service
  systemctl daemon-reload
fi
if [ -f "$HERE/packages" ]; then
  MISSING=$(grep -v '^#' "$HERE/packages" | while read -r p; do
    # (installed, not merely known: a removed package keeps its entry while its configuration files remain)
    [ -z "$p" ] || [ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null)" = installed ] || printf '%s ' "$p"; done)
  if [ -n "$MISSING" ]; then
    echo "installing $MISSING"
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $MISSING
  fi
fi
for u in "$HERE"/units/*.service; do
  [ -f "$u" ] || continue
  install -m 644 "$u" "/etc/systemd/system/$(basename "$u")"
  systemctl daemon-reload
  systemctl enable -q "$(basename "$u")"
  systemctl restart "$(basename "$u")"
done
mkdir -p /var/lib/jacket && echo "$V" > /var/lib/jacket/tools-version
echo "Jacket's tools $V installed"
