# Jacket OS

The Linux machine that Jacket runs on a Mac to give it an external GPU: Debian minimal for
arm64, Debian's arm64 kernel (with DRM, for the card's display driver), NVIDIA's open kernel modules with Jacket's patch built for that kernel, and Jacket's
guest tools. Jacket's app ships this image and starts it with Jacket's QEMU
([jacket-qemu](https://github.com/sebula/jacket-qemu)).

NVIDIA's driver software (`libcuda`, `nvidia-smi`, the GPU's firmware) is not in the image. The user installs it
from Jacket's app, from NVIDIA, under NVIDIA's licence.

## Layout

```
build.sh                 builds the image (root, arm64 Debian or Ubuntu, mmdebstrap)
sources.sh               fetches the source of every Debian package in a built image
image/
  packages               Debian packages on top of minbase
  files/                 configuration copied into the image (network, SSH, fstab, jacket-seed, ...)
nvidia/
  VERSION                NVIDIA's open-gpu-kernel-modules release the modules are built from
  window-node.patch      Jacket's patch: system memory for the card on the card-visible NUMA node
  link-rate.patch        Jacket's patch: CUDA starts when the PCIe link's speed is unknown (RTX 50 behind QEMU's port)
guest/                   Jacket's tools in the guest
  bin/                   jacket-run, jacket-inventory, jacket-cuda (CUDA toolkits side by side)
  boot/                  jacket-gpu.service, jacket-guest-boot.sh and one script per GPU vendor (vendors/)
  lib/jacket_reg.c       libjacketreg.so, an LD_PRELOAD for CUDA programs
  user.sh                the Mac user's twin in the guest (installed as jacket-user)
  setup.sh               installs the tools on an existing guest instead of this image
```

## Building

```sh
sudo ./build.sh out      # out/jacket-os.qcow2, vmlinuz, initrd.img, machine.conf, manifest.txt, nvidia/
sudo ./sources.sh out    # out/sources/: Debian source packages for exactly what is in the image
```

`SUITE` (default `trixie`), `MIRROR` (a `snapshot.debian.org` URL pins every package) and `SIZE` (the sparse
disk, default 256G: a limit; the file grows only with what is written) change the build. CI builds the image on every push; a `v*` tag publishes a release with the
image and all its sources.

## Booting

The disk is one ext4 file system (`root=/dev/vda`); `machine.conf` names the files. At each boot `jacket-seed`
reads the Mac's settings from QEMU's fw_cfg (`opt/jacket/seed`: `user=`, `uid=`, `gid=`, `share=`, `key=` lines)
and makes the Mac user's twin with that SSH key, mounts the shared Mac folder, and makes SSH host keys on first
boot.

## Licences

Jacket's own files here: MIT (`LICENSE`). `nvidia/*.patch` change NVIDIA's open kernel modules and are
under their licence (MIT/GPL-2.0). The image holds Debian's packages, each under its own licence
(`/usr/share/doc/*/copyright` in the image); every release publishes their source.
