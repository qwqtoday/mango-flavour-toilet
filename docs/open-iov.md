# Open-IOV in this image

This image carries Open-IOV `1.0.13`'s `vgsp.ko` kernel module. Open-IOV lets
ordinary NVIDIA drivers in Linux and Windows KVM guests use a shared physical
GPU through VFIO mediated devices (mdev). The module is built for the exact
kernel in each Bazzite base image.

> [!IMPORTANT]
> This is an experimental integration. Open-IOV upstream has not validated
> Bazzite, its OGC kernel, or Bazzite's NVIDIA driver/firmware combinations.
> Do not expect every supported Open-IOV GPU to work on this image.

## What is installed

- `/usr/lib/modules/<kernel-release>/extra/open-iov/vgsp.ko`: signed when the
  image was published from `main`, otherwise possibly unsigned.
- `/usr/src/open-iov-1.0.13`: the corresponding module source used for the
  build.
- `/usr/share/licenses/open-iov/LICENSE` and
  `/usr/share/doc/open-iov/README.md`.
- `/usr/share/open-iov/open-iov-module-signing.der`: the DER-encoded public
  Secure Boot signing certificate, when module signing is configured.
- `/usr/share/open-iov/build-info`: the exact version, kernel, source, base
  image, and module signing state.

Open-IOV's userspace library, NVIDIA firmware, and a board-specific launcher
are **not** included. Bazzite DX already provides the QEMU/libvirt
virtualization stack. Use the GSP firmware installed by Bazzite's NVIDIA
driver packages.

The module is deliberately **not loaded at boot**. A normal boot keeps the
stock NVIDIA desktop. `/usr/lib/modprobe.d/open-iov.conf` blacklists `vgsp`
so udev cannot claim a GPU with default parameters; an explicit
`sudo modprobe vgsp` still works.

## Build and signing setup

Open-IOV is compiled against the base image's exact kernel. The base image's
matching headers are used when present; otherwise the build installs them
from the matching Universal Blue akmods image. The base and akmods images are
pinned to digests for each build, and a failed module build stops publication
rather than publishing an image without the module.

Secure Boot needs a kernel-module signing key separate from the image cosign
key:

```bash
./scripts/open-iov-signing-key.sh "$HOME/.config/open-iov/signing"
git add certs/open-iov-module-signing.der
gh secret set OPEN_IOV_MODULE_SIGNING_KEY < \
    "$HOME/.config/open-iov/signing/open-iov-module-signing.key"
```

The generated `.der` file is public and must be committed. The `.key` file is
private: keep it out of Git and add it as the GitHub Actions secret
`OPEN_IOV_MODULE_SIGNING_KEY`. The existing cosign key (`SIGNING_SECRET`)
continues to sign the container image and is not used for kernel modules.
Production builds fail if the signing key is unavailable or does not match the
committed certificate. Pull-request builds validate compilation without
receiving the secret, so their modules are unsigned.

The signing key is not available while the upstream code is compiled. A
separate signing stage, based on the trusted kernel headers, receives the
finished module and signs it without running the upstream build.

`just build` uses the current `BASE_IMAGE` tag, resolves it and its matching
akmods image to digests, and builds every stage from those digests. A local
build is unsigned unless `OPEN_IOV_SIGNING_KEY_FILE` points to a private key
file. To hold a known-good base temporarily, put a digest reference in
`BASE_IMAGE` in `image.env`.

## Secure Boot

If Secure Boot is enabled, enroll the image's public certificate once:

```bash
sudo mokutil --import /usr/share/open-iov/open-iov-module-signing.der
```

Reboot and confirm the enrollment in the MOK manager. Verify with
`mokutil --list-enrolled`. Without this, the kernel refuses the module under
Secure Boot even though the container image's cosign signature is valid.
Enrollment is a host trust decision and is not removed by an image rollback.

Local unsigned builds can only load the module with Secure Boot disabled.

## Running guests

Open-IOV takes ownership of the physical GPU. It does not integrate with the
Bazzite desktop or host display output in this image. Use a temporary
headless boot; do not try to reclaim the GPU from a running graphical session.

1. Make sure CPU virtualization and the IOMMU are enabled in firmware. If
   Linux does not enable the IOMMU by default, add the appropriate
   `intel_iommu=on` or `amd_iommu=on` argument (and usually `iommu=pt`) to the
   boot entry.
2. At Bazzite's boot menu, make a **temporary** edit to the boot entry. Keep
   Bazzite's existing `nouveau` blacklist, and add
   `systemd.unit=multi-user.target` and
   `module_blacklist=nvidia,nvidia_modeset,nvidia_uvm,nvidia_drm`.
   Bazzite's NVIDIA initramfs force-loads the NVIDIA modules, so
   `rd.driver.blacklist` and `modprobe.blacklist` alone do not stop them;
   `module_blacklist` blocks those explicit loads at the kernel level. This
   also starts a non-graphical session; use a local console or SSH. Do not
   persist these arguments; a normal Bazzite boot still needs the NVIDIA
   desktop and its display server.
3. After booting, confirm `lsmod | grep '^nvidia'` is empty. Load `vgsp` and
   create the mdev using Open-IOV's instructions, with the module parameters,
   GSP firmware path, and mdev profile appropriate for your GPU. Start with
   the [Open-IOV 1.0.13 install guide](https://github.com/arthurrasmusson/open-iov/blob/1.0.13/docs/02-getting-started/01-install-and-first-run.md)
   and check your card in the [hardware/software matrix](https://github.com/arthurrasmusson/open-iov/blob/1.0.13/docs/06-portability/hardware-software-matrix.md).
   Module parameters and firmware paths are board- and driver-specific and
   change between Open-IOV releases; they are intentionally not hard-coded in
   this image.
4. Attach the mdev to a KVM guest and use the stock NVIDIA driver inside the
   guest. On teardown, stop the guest, remove the mdev, and unload `vgsp`, or
   simply reboot.
5. Reboot normally to return to Bazzite's desktop. The normal boot still has
   the NVIDIA driver and does not load `vgsp`.

Open-IOV uses VFIO mdev, not whole-GPU passthrough. Do **not** bind the NVIDIA
GPU to `vfio-pci` with Bazzite's GPU-isolation/passthrough setup (for example
an isolation option in `ujust setup-virtualization`). That removes the
physical device from both Open-IOV and the normal NVIDIA host stack.

## Rollback and updates

No systemd service, boot argument, or NVIDIA driver blacklist is added to the
image; only `vgsp` itself is blacklisted from automatic loading. A normal
reboot returns to the stock NVIDIA boot path. To remove the module from an
installed system, roll back to a previous deployment without it.

The Open-IOV version and source checksum are pinned in
`image.env`. Updating them is a reviewed change and must be followed
by a hardware test. The daily image rebuild picks up new Bazzite kernels and
NVIDIA drivers; if the module cannot be built for the new kernel, the build
fails and no new image is published.
