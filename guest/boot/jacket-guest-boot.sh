#!/bin/sh
# jacket-guest-boot.sh start|stop|install <file>: the forwarded card's driver in the guest; start and stop run by
# jacket-gpu.service, install by Jacket's app (the vendor's driver software the user downloaded). Finds the
# graphics card's vendor and runs that vendor's script (/usr/local/lib/jacket/vendor-<name>.sh start|stop):
#   nvidia  vendors/nvidia.sh, installed as vendor-nvidia.sh (NVIDIA's driver, nvidia-uvm, device nodes; a clean unload at stop)
#   amd, intel: not supported yet.
log() { echo "jacket-gpu: $*"; }
# A system update Jacket's app staged (jacket-system): into place before the GPU's modules load.
[ "${1:-}" = start ] && [ -x /usr/local/bin/jacket-system ] && { /usr/local/bin/jacket-system apply || log "the system update did not apply"; }
VENDOR=
for d in /sys/bus/pci/devices/*; do
  case "$(cat "$d/class" 2>/dev/null)" in 0x03*) ;; *) continue ;; esac
  case "$(cat "$d/vendor")" in
    0x10de) VENDOR=nvidia ;;
    0x1002) VENDOR=amd ;;
    0x8086) VENDOR=intel ;;
  esac
  [ -n "$VENDOR" ] && break
done
[ -n "$VENDOR" ] || { log "no graphics card in this guest"; exit 0; }
S=/usr/local/lib/jacket/vendor-$VENDOR.sh
[ -x "$S" ] || { log "$VENDOR card: not supported yet"; exit 0; }
exec "$S" "$@"
