# Bazzite DX NVIDIA with Open-IOV

This repository builds a custom [bootc](https://github.com/bootc-dev/bootc)
image based on `ghcr.io/ublue-os/bazzite-dx-nvidia:stable`. It ships Open-IOV's
`vgsp.ko` kernel module, built for the exact Bazzite kernel and signed for
Secure Boot, while normal boots continue to use Bazzite's NVIDIA desktop.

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

After installing the image, if Secure Boot is enabled, enroll the certificate
once and complete enrollment in the MOK manager at reboot:

```bash
sudo mokutil --import /usr/share/open-iov/open-iov-module-signing.der
```

## Using Open-IOV

The module is inactive on normal boots. The full activation path, Secure Boot
notes, Bazzite-specific headless boot procedure, and caveats are in
[`docs/open-iov.md`](docs/open-iov.md).

## Switching to the image

After a successful main-branch build:

```bash
sudo bootc switch ghcr.io/qwqtoday/mango-flavour-toilet:latest
```

## Development

```bash
just test-open-iov
just lint
just check
```

The tests cover the kernel-header resolver and the signing-key helper. CI
builds the image, verifies the installed module, and requires a signed module
on main.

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
