#!/usr/bin/env bash
# Build vgsp.ko for the kernel installed in the base image.
#
# Inputs (environment):
#   KERNEL_RELEASE, OPEN_IOV_VERSION, OPEN_IOV_SRPM_URL, OPEN_IOV_SRPM_SHA256
#
# This stage never receives the module-signing key. Signing happens in a
# separate stage that consumes only the built module.

set -euo pipefail

KERNEL_RELEASE="${KERNEL_RELEASE:?}"
OPEN_IOV_VERSION="${OPEN_IOV_VERSION:?}"
OPEN_IOV_SRPM_URL="${OPEN_IOV_SRPM_URL:?}"
OPEN_IOV_SRPM_SHA256="${OPEN_IOV_SRPM_SHA256:?}"

die() {
    printf 'open-iov-build: error: %s\n' "$*" >&2
    exit 1
}

[[ "$(uname -m)" == "x86_64" ]] || die "Open-IOV is supported only on x86_64"
[[ "$OPEN_IOV_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)*$ ]] ||
    die "invalid OPEN_IOV_VERSION: $OPEN_IOV_VERSION"
[[ "$OPEN_IOV_SRPM_SHA256" =~ ^[0-9a-f]{64}$ ]] ||
    die "OPEN_IOV_SRPM_SHA256 must be a lowercase SHA-256 digest"
[[ "$OPEN_IOV_SRPM_URL" == https://* ]] || die "OPEN_IOV_SRPM_URL must use HTTPS"

installed_kernel="$(rpm -q kernel --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -u)"
[[ "$installed_kernel" == "$KERNEL_RELEASE" ]] ||
    die "built kernel is '$installed_kernel', expected '$KERNEL_RELEASE'"

headers="/usr/src/kernels/$KERNEL_RELEASE"
[[ -f "$headers/Makefile" ]] || die "kernel headers are missing at $headers"
[[ -f "$headers/Module.symvers" ]] || die "kernel Module.symvers is missing"

work="/tmp/open-iov-build"
src="$work/src/open-iov-$OPEN_IOV_VERSION"
out="/out"
mkdir -p "$work/src" "$out"

srpm="$work/open-iov-$OPEN_IOV_VERSION.src.rpm"
curl --fail --location --silent --show-error --output "$srpm" "$OPEN_IOV_SRPM_URL"
printf '%s  %s\n' "$OPEN_IOV_SRPM_SHA256" "$srpm" | sha256sum --check --status ||
    die "source RPM checksum does not match OPEN_IOV_SRPM_SHA256"

bsdtar -xf "$srpm" -C "$work/src"
source_archive="$(find "$work/src" -maxdepth 1 -name 'open-iov-*.tar.gz' -print -quit)"
[[ -n "$source_archive" ]] || die "source RPM has no Open-IOV source archive"
bsdtar -xf "$source_archive" -C "$work/src"
[[ -d "$src" ]] || die "source archive does not contain open-iov-$OPEN_IOV_VERSION"
[[ -f "$src/kernel/Makefile" ]] || die "unexpected Open-IOV source layout"

# Keep an unmodified copy of the corresponding source for the final image.
rm -rf "$out/open-iov-source"
cp -a "$src" "$out/open-iov-source"

make -C "$src/kernel" \
    KDIR="$headers" \
    KVER="$KERNEL_RELEASE" \
    VGSP_DEBUG=0 \
    -j"$(nproc)"

module="$src/kernel/vgsp.ko"
[[ -f "$module" ]] || die "module build did not produce vgsp.ko"

[[ "$(modinfo -F name "$module")" == "vgsp" ]] || die "unexpected module name"
[[ "$(modinfo -F version "$module")" == "$OPEN_IOV_VERSION" ]] ||
    die "module version does not match $OPEN_IOV_VERSION"
[[ "$(modinfo -F license "$module")" == "GPL" ]] || die "unexpected module license"
vermagic="$(modinfo -F vermagic "$module")"
[[ "$vermagic" == "$KERNEL_RELEASE "* ]] ||
    die "module vermagic '$vermagic' does not match kernel $KERNEL_RELEASE"

install -Dpm0644 "$module" "$out/vgsp.ko"
