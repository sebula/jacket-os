#!/bin/sh
# vendors/nvidia.sh start|stop: NVIDIA's driver in the guest, run by jacket-guest-boot.sh for an NVIDIA
# card (jacket-gpu.service).
#   start: if the forwarded card is there, load nvidia.ko (NVreg_EnableMSI=0 jacket_window_node=1, and the sleep
#          options below) and nvidia-uvm.ko, and make the /dev/nvidia* nodes. Does nothing when the card is absent
#          or the driver already loaded.
#          NVreg_EnableSystemMemoryPools=0: the driver's cache of freed system pages would keep the card's ~2 GB
#          window (node 1) after programs free it, and it is only given back under memory pressure, which the rest
#          of the machine rarely has: a game then fails to allocate (NV_ERR_NO_MEMORY) with the window full of
#          cached pages (1.76 GB held after Wukong's benchmark exited, 2026-12-09).
#          Not set: RMInstLoc=0x01000001 (each program's page tables for the card in system memory, not written
#          through the card's BAR). With a forwarded BAR (TinyGPU: 42-64 us per access) it made single allocations
#          fast (64 MB of card memory 120 ms -> 2.1 ms), but Wukong's benchmark then froze for 3-17 s seven times
#          in 107 s, where it had ~100 ms hitches without it (RTX 5060, 2026-12-10). Cause not found.
# Sleep: the Mac's sleep cuts the card off, so Jacket suspends the driver first (jacket-sleep): its suspend file
# (/proc/driver/nvidia/suspend, which needs NVreg_UseKernelSuspendNotifiers=0), with what is on the card saved to
# /var/tmp and put back on resume (NVreg_PreserveVideoMemoryAllocations=1), so programs using the card go on.
#   stop:  unload nvidia-uvm and nvidia, which shuts the card's GSP down cleanly; a guest stopped with the
#          driver loaded leaves GSP running, and the card then needs a reset before the next boot.
#   install <NVIDIA-Linux-aarch64-VERSION.run>: NVIDIA's driver software (libraries, nvidia-smi, GSP firmware)
#          from NVIDIA's installer, which the user downloaded from NVIDIA in Jacket's app. Not the kernel
#          modules (the image has them, with Jacket's patch), so the installer's version must match theirs.
# The patched modules: installed with the kernel (Jacket's image: modprobe finds them), or built by hand in
# NV_DIR (default /home/ubuntu/nv/kernel-open) on a guest set up with setup.sh.
# /etc/default/jacket-gpu may set NV_DIR and NV_EXTRA (more nvidia.ko options, e.g.
# NV_EXTRA="NVreg_RegistryDwords=RMPcieLinkSpeed=0x15").
[ -f /etc/default/jacket-gpu ] && . /etc/default/jacket-gpu
NV_DIR=${NV_DIR:-/home/ubuntu/nv/kernel-open}
log() { echo "jacket-gpu: $*"; }
# load <module> <options...>: the installed module if there is one, else the one built in NV_DIR.
load() {
  M=$1; shift
  if modinfo "$M" >/dev/null 2>&1; then modprobe "$M" "$@"
  else modprobe ecdh_generic; modprobe ecc; insmod "$NV_DIR/$M.ko" "$@"; fi
}

case "$1" in
start)
  if grep -q '^nvidia ' /proc/modules; then log "nvidia already loaded"; else
    SLEEP="NVreg_UseKernelSuspendNotifiers=0 NVreg_PreserveVideoMemoryAllocations=1 NVreg_TemporaryFilePath=/var/tmp"
    # The driver's registry values go in one option: JACKET_NV_DWORDS (none by default), then any in NV_EXTRA.
    DWORDS=${JACKET_NV_DWORDS-}; EXTRA=
    for o in $NV_EXTRA; do
      case "$o" in NVreg_RegistryDwords=*) DWORDS="${DWORDS:+$DWORDS;}${o#NVreg_RegistryDwords=}" ;; *) EXTRA="$EXTRA $o" ;; esac
    done
    OPTS="NVreg_EnableMSI=0 NVreg_EnableSystemMemoryPools=0 jacket_window_node=1 $SLEEP${DWORDS:+ NVreg_RegistryDwords=$DWORDS}$EXTRA"
    log "loading nvidia $OPTS"
    load nvidia $OPTS || { log "nvidia failed to load"; exit 1; }
  fi
  # uvm_jacket_window_node: UVM's own CPU pages (managed memory) on the card-visible node too.
  UNODE=${JACKET_WINDOW_NODE:-1}
  P=/sys/module/nvidia_uvm/parameters/uvm_jacket_window_node
  grep -q '^nvidia_uvm ' /proc/modules ||
    load nvidia-uvm uvm_jacket_window_node=$UNODE || { log "nvidia-uvm failed to load"; exit 1; }
  # At boot the first load, given the option, came up without it (-1; cause not known), and managed memory failed
  # ("DMA addr ... overflow, bus limit fbffffff"); loaded again it has it (2026-12-12). Unused yet: load it again.
  if [ "$(cat "$P" 2>/dev/null)" != "$UNODE" ]; then
    log "nvidia-uvm: window node $(cat "$P" 2>/dev/null) after loading, loading it again"
    rmmod nvidia_uvm && load nvidia-uvm uvm_jacket_window_node=$UNODE
    [ "$(cat "$P" 2>/dev/null)" = "$UNODE" ] || log "nvidia-uvm: still without the window node: managed memory will fail"
  fi
  # nvidia-drm with mode setting: the card's DRM device (/dev/dri/renderD128), for a Wayland compositor and
  # programs drawing on the card (EGL/GBM). Nothing is shown on a monitor by it.
  grep -q '^nvidia_drm ' /proc/modules || load nvidia-drm modeset=1 fbdev=0 || log "nvidia-drm failed to load: no DRM device"
  major() { awk -v n="$1" '$2 == n { print $1 }' /proc/devices; }
  M=$(major nvidia); U=$(major nvidia-uvm)
  [ -e /dev/nvidiactl ] || mknod -m 666 /dev/nvidiactl c "$M" 255
  [ -e /dev/nvidia0 ] || mknod -m 666 /dev/nvidia0 c "$M" 0
  [ -e /dev/nvidia-uvm ] || mknod -m 666 /dev/nvidia-uvm c "$U" 0
  [ -e /dev/nvidia-uvm-tools ] || mknod -m 666 /dev/nvidia-uvm-tools c "$U" 1
  # NVIDIA's Vulkan and EGL need nvidia-modeset's node to show pictures in windows (otherwise Vulkan swapchains
  # fail on X and Wayland: VK_ERROR_UNKNOWN); the driver cannot make it itself without root.
  grep -q '^nvidia_modeset ' /proc/modules && { [ -e /dev/nvidia-modeset ] || mknod -m 666 /dev/nvidia-modeset c "$M" 254; }
  if command -v nvidia-smi >/dev/null; then log "ready: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>&1)"
  else log "kernel driver loaded; NVIDIA's driver software is not installed yet"; fi
  ;;
stop)
  # nvidia-drm and nvidia-modeset hold nvidia: they go first, or nvidia stays and GSP keeps running.
  grep -q '^nvidia_drm ' /proc/modules && rmmod nvidia_drm
  grep -q '^nvidia_modeset ' /proc/modules && rmmod nvidia_modeset
  grep -q '^nvidia_uvm ' /proc/modules && rmmod nvidia_uvm
  grep -q '^nvidia ' /proc/modules && { rmmod nvidia && log "nvidia unloaded, GSP shut down" || log "nvidia did not unload (in use?)"; }
  exit 0
  ;;
install)
  RUN=${2:?NVIDIA-Linux-aarch64-VERSION.run}
  HAVE=$(modinfo -F version nvidia 2>/dev/null || true)
  case "$RUN" in *"-$HAVE.run") ;; *) log "the kernel modules are $HAVE; the installer must be that version"; exit 1 ;; esac
  sh "$RUN" --silent --no-kernel-modules --no-kernel-module-source --skip-module-load --skip-depmod \
    --no-x-check --no-opengl-files --no-wine-files --no-drm --no-peermem --no-libglx-indirect \
    --no-install-libglvnd --no-nvidia-modprobe --no-distro-scripts --no-rpms --no-check-for-alternate-installs \
    --tmpdir=/var/tmp --log-file-name=/var/log/nvidia-installer.log || { log "NVIDIA's installer failed: /var/log/nvidia-installer.log"; exit 1; }
  # The card could not start without the firmware when the driver loaded at boot: reload it.
  "$0" stop && "$0" start
  ;;
*) echo "usage: $0 start|stop|install <run-file>" >&2; exit 2 ;;
esac
