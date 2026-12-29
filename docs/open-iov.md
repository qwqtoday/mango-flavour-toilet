# Open-IOV in this image

This image carries Open-IOV `1.0.13`'s `vgsp.ko` kernel module. Open-IOV lets
ordinary NVIDIA drivers in Linux and Windows KVM guests use a shared physical
GPU through VFIO mediated devices (mdev). The module is built for the exact
kernel in each Bazzite base image.

The image is configured to boot as a **headless Open-IOV VM host** by default.
Open-IOV owns the physical GPU; Bazzite's NVIDIA desktop is not available in
the default mode.

> [!IMPORTANT]
> - This is an experimental integration. Open-IOV upstream has not validated
>   Bazzite, its OGC kernel, or Bazzite's NVIDIA driver/firmware combinations.
> - Claiming the physical GPU can leave the GPU unresponsive or hard-freeze
>   the host. Open-IOV requires an explicit hazard acknowledgement even for
>   this automatic mode. Read the recovery section before switching a machine
>   whose local console or desktop you need.
> - With Secure Boot enabled, the module-signing certificate must be enrolled.
>   Without enrollment the kernel refuses `vgsp`, NVIDIA remains blocked, and
>   the GPU is unavailable.

## Default boot

New deployments apply these image defaults:

- `/usr/lib/bootc/kargs.d/10-open-iov.toml` adds
  `module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm,nouveau` and
  `systemd.unit=multi-user.target`. Bazzite force-loads NVIDIA in its
  initramfs, so the kernel-level module blacklist is required to keep NVIDIA
  from claiming the GPU first.
- `open-iov.service` is enabled and runs `modprobe vgsp` before libvirt starts.
  It is skipped when the kernel command line contains `open-iov.disable=1` or
  when `/etc/open-iov/disable` exists.
- `/usr/lib/modprobe.d/open-iov-blacklist.conf` still blacklists `vgsp` so
  udev cannot load it with default parameters. The service loads it
  explicitly.
- `/usr/lib/modprobe.d/open-iov-options.conf` contains the default module
  options, including the physical-GPU claim and firmware path.

The result is a non-graphical system with the GPU owned by `vgsp`. Use SSH or
a serial/local text console. The Bazzite display manager is not started.

Check the service and module after boot:

```bash
systemctl status open-iov.service
lsmod | grep '^vgsp'
sudo dmesg | grep -i vgsp | tail -40
```

If the service failed, inspect `journalctl -u open-iov.service`.

## Default module profile

The shipped options are for Ampere GA10x hardware, including the RTX 3070
(`10de:2488`) used for the default configuration:

```text
gsp_phys_gpu=1 gsp_phys_hazard_ack=1 gsp_phys_boot=1
gsp_phys_fw=nvidia/<installed-driver>/gsp_ga10x.bin
gsp_phys_gddr6_vram=1 gsp_phys_perf_boost=1
gsp_phys_verbatim_gl=2 gsp_phys_verbatim_ce=1 gsp_phys_verbatim_cuda=1
bar1_mmu=1
```

The firmware path is filled in at image build time from the `gsp_ga10x.bin`
installed by Bazzite's NVIDIA driver. A build fails if that file is missing.
The current option set is tied to Open-IOV `1.0.13`; re-check it when updating
the module.

To change the profile, create `/etc/modprobe.d/open-iov-options.conf` with a
complete `options vgsp ...` line. It takes precedence over the file in
`/usr/lib/modprobe.d/`. You may need a different firmware file and flags for
another GPU family; use the [Open-IOV 1.0.13 install guide](https://github.com/arthurrasmusson/open-iov/blob/1.0.13/docs/02-getting-started/01-install-and-first-run.md)
and [hardware/software matrix](https://github.com/arthurrasmusson/open-iov/blob/1.0.13/docs/06-portability/hardware-software-matrix.md).
The `gsp_phys_fw` value is relative to `/usr/lib/firmware` (for example
`nvidia/620.85.02/gsp_ga10x.bin`).

## What is installed

- `/usr/lib/modules/<kernel-release>/extra/open-iov/vgsp.ko`
- `/usr/lib/systemd/system/open-iov.service` and its `multi-user.target.wants`
  enablement link
- `/usr/lib/bootc/kargs.d/10-open-iov.toml`
- `/usr/lib/modprobe.d/open-iov-blacklist.conf` and
  `open-iov-options.conf`
- `/usr/src/open-iov-1.0.13`, `/usr/share/licenses/open-iov/LICENSE`, and
  `/usr/share/doc/open-iov/README.md`
- `/usr/share/open-iov/open-iov-module-signing.der` when module signing is
  configured
- `/usr/share/open-iov/build-info`

Open-IOV's userspace library is not included, and Bazzite DX already provides
QEMU/libvirt. NVIDIA GSP firmware is **not** bundled separately: the image
references the firmware installed by Bazzite's NVIDIA driver.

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

This enrollment is required for the default boot to load `vgsp`. Because the
default kernel arguments block NVIDIA, an unenrolled Secure Boot system will
boot without a usable GPU. The `.der` certificate is also in the repository at
`certs/open-iov-module-signing.der` if it must be enrolled before the image is
installed. Enrollment is a host trust decision and is not removed by an image
rollback.

Local unsigned builds can only load the module with Secure Boot disabled.

## Using guests

Open-IOV takes ownership of the physical GPU. The default boot is already a
headless VM host, so no extra kernel arguments or manual module load are
needed. Ensure CPU virtualization and the IOMMU are enabled in firmware (and
add `intel_iommu=on` or `amd_iommu=on`, usually with `iommu=pt`, if Linux does
not enable the IOMMU by default).

1. Confirm that `open-iov.service` succeeded and `vgsp` is loaded, as shown
   above.
2. Create an mdev using the [Open-IOV 1.0.13 install guide](https://github.com/arthurrasmusson/open-iov/blob/1.0.13/docs/02-getting-started/01-install-and-first-run.md)
   with the mdev profile appropriate for your GPU. The physical GPU backend is
   already configured by the default module profile.
3. Attach the mdev to a KVM guest and use the stock NVIDIA driver inside the
   guest.
4. To stop using the GPU, stop the guest and remove the mdev. The module stays
   loaded and owns the GPU until you use the recovery/off-switch procedure and
   reboot into a mode that does not load it.

Open-IOV uses VFIO mdev, not whole-GPU passthrough. Do **not** bind the NVIDIA
GPU to `vfio-pci` with Bazzite's GPU-isolation/passthrough setup (for example
an isolation option in `ujust setup-virtualization`). That removes the
physical device from both Open-IOV and the normal NVIDIA host stack.

## Off switch and recovery

**Skip Open-IOV only.** Boot with `open-iov.disable=1` or create
`/etc/open-iov/disable`. `open-iov.service` is then skipped. NVIDIA remains
blocked and the multi-user target remains active, so the system stays headless
with no GPU owner. This is useful for diagnosing a failed module load.

**Temporary NVIDIA-desktop boot.** Edit the current boot entry at the boot
menu:

- remove `module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm,nouveau`
- replace `systemd.unit=multi-user.target` with
  `systemd.unit=graphical.target`
- add `open-iov.disable=1`

Bazzite's initramfs then loads NVIDIA as normal and the display manager can
start. These kernel arguments are supplied by the image through
`/usr/lib/bootc/kargs.d`; editing the boot entry is a temporary recovery
method. Image updates reapply the defaults, and removing image-provided
arguments is not a supported bootc API. For a permanent NVIDIA desktop,
switch back to stock Bazzite DX NVIDIA or an image built without these
defaults:

```bash
sudo bootc switch ghcr.io/ublue-os/bazzite-dx-nvidia:stable
```

If the default mode hangs before login, use the boot menu edit above or a
previous deployment. Because `vgsp` runs as a systemd service after the root
filesystem is mounted, the disable argument can also be used to get a headless
shell for inspecting logs.

## Rollback and updates

The image ships no local configuration for this mode; its kernel arguments,
service, and module options are image content. Rolling back to a previous
deployment removes them. A normal boot of this image, however, re-enters the
headless Open-IOV mode.

The Open-IOV version and source checksum are pinned in `image.env`. Updating
them is a reviewed change and must be followed by a hardware test. The daily
image rebuild picks up new Bazzite kernels and NVIDIA drivers; the firmware
path in the default module profile is regenerated from the installed driver,
and the build fails if no matching `gsp_ga10x.bin` is available. If the module
cannot be built for a new kernel, the build fails and no new image is
published.
