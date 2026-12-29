# Bazzite DX NVIDIA with Open-IOV

This repository builds a custom [bootc](https://github.com/bootc-dev/bootc)
image based on `ghcr.io/ublue-os/bazzite-dx-nvidia:stable`. It ships Open-IOV's
`vgsp.ko` kernel module, built for the exact Bazzite kernel and signed for
Secure Boot.

The image is configured to boot as a **headless Open-IOV VM host** by default:
NVIDIA and nouveau are blocked in the image-provided kernel arguments,
systemd starts the multi-user target, and `open-iov.service` loads `vgsp` with
physical GPU ownership. The Bazzite desktop and NVIDIA stack are not active in
this mode.

> [!IMPORTANT]
> On a single-GPU machine this means no local desktop after reboot. See
> [`docs/open-iov.md`](docs/open-iov.md) for the disable switch and the
> temporary NVIDIA-desktop recovery boot. With Secure Boot enabled, enroll the
> module-signing certificate **before switching**; otherwise `vgsp` cannot load
> while NVIDIA is blocked, and the default boot has no usable GPU.

The default module profile targets Ampere GA10x (RTX 3070). Builds pick the
GSP firmware installed by the base image's NVIDIA driver and fail if
`gsp_ga10x.bin` is unavailable.

The GitHub Actions workflow publishes images to
`ghcr.io/qwqtoday/mango-flavour-toilet`. Container images are signed with the
repository's cosign key (`cosign.pub`); the kernel module uses a separate
signing key.

## Build

Requirements: Podman, [just](https://just.systems), OpenSSL, jq, and network
access to pull the Bazzite/akmods images and the pinned Open-IOV source.

`just build` resolves the base image and its matching kernel-header image,
pins both by digest, builds `vgsp.ko` for that exact kernel, and builds the
final image. The base image, kernel flavor, Open-IOV release, and source
checksum are configured in [`image.env`](image.env).

The image build also generates the default module options with the firmware
path from the installed NVIDIA driver. The build fails if that firmware is
missing.

```bash
just build
```

A local build produces an unsigned module unless `OPEN_IOV_SIGNING_KEY_FILE`
points to a private key:

```bash
OPEN_IOV_SIGNING_KEY_FILE="$HOME/.config/open-iov/signing/open-iov-module-signing.key" just build
```

The build fails instead of publishing an image without the module if the
matching headers or source are unavailable, the module cannot be built, or
signing is requested but fails.

The GitHub Actions workflow also requires a committed public certificate and
the `OPEN_IOV_MODULE_SIGNING_KEY` secret for main-branch builds. Pull requests
build without the secret and are never published.

## Kernel-module signing

Generate the module signing key pair and add the private key to GitHub:

```bash
./scripts/open-iov-signing-key.sh "$HOME/.config/open-iov/signing"
git add certs/open-iov-module-signing.der
gh secret set OPEN_IOV_MODULE_SIGNING_KEY < \
    "$HOME/.config/open-iov/signing/open-iov-module-signing.key"
```

Commit the generated `.der` certificate. Keep the `.key` file out of Git. The
existing cosign key (`SIGNING_SECRET`/`cosign.key`) continues to sign the
container image and is not used for kernel modules.

On a Secure Boot system, this enrollment is **required for the default boot**:
without it the kernel refuses `vgsp`, and because NVIDIA is blocked the GPU
remains unavailable. The `.der` file can be copied from this repository to the
current system before switching, or read from `/usr/share/open-iov/` after
booting the new image. Then enroll it and complete the MOK manager prompt at
reboot:

```bash
sudo mokutil --import /usr/share/open-iov/open-iov-module-signing.der
```

## Using Open-IOV

The default boot claims the physical GPU and is headless. To skip
`open-iov.service` for a boot, add `open-iov.disable=1` to the kernel command
line or create `/etc/open-iov/disable`. That still leaves NVIDIA blocked; it is
a debugging/off switch, not a desktop mode. For a temporary NVIDIA desktop
boot, edit the boot entry to remove the NVIDIA blacklist and the multi-user
target override and add `open-iov.disable=1`.

The complete mode description, module options, guest workflow, Secure Boot
notes, and recovery procedure are in [`docs/open-iov.md`](docs/open-iov.md).

## Switching to the image

After a successful main-branch build:

```bash
sudo bootc switch ghcr.io/qwqtoday/mango-flavour-toilet:latest
```

The next boot is the default headless Open-IOV mode. Read the recovery section
of the Open-IOV documentation before switching on a machine whose local
desktop you need.

## Development

```bash
just test-open-iov
just lint
just check
```

The tests cover the kernel-header resolver, signing-key helper, and default
boot configuration. CI builds the image, verifies the module, and requires a
signed module on main.
The configuration test requires Python 3.11 or newer.

## Repository layout

- `Containerfile` — image build and isolated module build/sign stages
- `image.env` — base image, image identity, and pinned Open-IOV inputs
- `build_files/` — kernel resolution, module build, signing, installation, and image customizations
- `docs/open-iov.md` — setup, Secure Boot, activation, and rollback
- `scripts/` — signing-key generation and image verification
- `certs/` — public module-signing certificate (generated during setup)
- `system_files/` — files copied into the final image
- `tests/` — tooling tests and the mock Podman used by them
- `.github/workflows/build.yml` — build, verification, publishing, and image signing

## License

The repository is licensed under the Apache License 2.0; see
[`LICENSE`](LICENSE). The packaged Open-IOV kernel module retains its own
license files in the image under `/usr/src/open-iov-*` and
`/usr/share/licenses/open-iov/`.
