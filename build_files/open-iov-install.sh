#!/usr/bin/env bash
# Install the prebuilt Open-IOV module, its corresponding source, and its
# signing certificate into the final image.

set -euo pipefail

KERNEL_RELEASE="${KERNEL_RELEASE:?}"
OPEN_IOV_VERSION="${OPEN_IOV_VERSION:?}"
OPEN_IOV_SRPM_URL="${OPEN_IOV_SRPM_URL:?}"
OPEN_IOV_SRPM_SHA256="${OPEN_IOV_SRPM_SHA256:?}"
OPEN_IOV_SIGNED="${OPEN_IOV_SIGNED:?}"
BASE_IMAGE="${BASE_IMAGE:?}"

SOURCE_IMAGE="/out/open-iov-source"
MODULE_SOURCE="/out/vgsp.ko"
CERT_SOURCE="/ctx/certs/open-iov-module-signing.der"
DOC_SOURCE="/ctx/docs/open-iov.md"
MODULE_DEST="/usr/lib/modules/$KERNEL_RELEASE/extra/open-iov/vgsp.ko"
SOURCE_DEST="/usr/src/open-iov-$OPEN_IOV_VERSION"
CERT_DEST="/usr/share/open-iov/open-iov-module-signing.der"

die() {
    printf 'open-iov-install: error: %s\n' "$*" >&2
    exit 1
}

[[ "$(uname -m)" == "x86_64" ]] || die "Open-IOV is supported only on x86_64"
[[ "$OPEN_IOV_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)*$ ]] ||
    die "invalid OPEN_IOV_VERSION: $OPEN_IOV_VERSION"
[[ "$OPEN_IOV_SRPM_SHA256" =~ ^[0-9a-f]{64}$ ]] ||
    die "OPEN_IOV_SRPM_SHA256 must be a lowercase SHA-256 digest"
[[ "$OPEN_IOV_SIGNED" == "true" || "$OPEN_IOV_SIGNED" == "false" ]] ||
    die "OPEN_IOV_SIGNED must be true or false"

installed_kernel="$(rpm -q kernel --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -u)"
[[ "$installed_kernel" == "$KERNEL_RELEASE" ]] ||
    die "image kernel is '$installed_kernel', expected '$KERNEL_RELEASE'"

[[ -f "$MODULE_SOURCE" ]] || die "missing built module"
[[ -d "$SOURCE_IMAGE/kernel" ]] || die "missing corresponding module source"
[[ -s "$SOURCE_IMAGE/LICENSE" ]] || die "missing Open-IOV license"

[[ "$(modinfo -F name "$MODULE_SOURCE")" == "vgsp" ]] || die "unexpected module name"
[[ "$(modinfo -F version "$MODULE_SOURCE")" == "$OPEN_IOV_VERSION" ]] ||
    die "module version does not match $OPEN_IOV_VERSION"
[[ "$(modinfo -F license "$MODULE_SOURCE")" == "GPL" ]] || die "unexpected module license"
vermagic="$(modinfo -F vermagic "$MODULE_SOURCE")"
[[ "$vermagic" == "$KERNEL_RELEASE "* ]] ||
    die "module vermagic '$vermagic' does not match kernel $KERNEL_RELEASE"

signed_module=false
if [[ -n "$(modinfo -F signer "$MODULE_SOURCE")" ]]; then
    signed_module=true
fi

if [[ "$OPEN_IOV_SIGNED" == "true" ]]; then
    [[ "$signed_module" == "true" ]] || die "module is unsigned but signing was required"
    [[ -s "$CERT_SOURCE" ]] || die "signed module has no public certificate to install"
fi

install -Dpm0644 "$MODULE_SOURCE" "$MODULE_DEST"

rm -rf "$SOURCE_DEST"
install -d "$SOURCE_DEST"
cp -a "$SOURCE_IMAGE/." "$SOURCE_DEST/"
find "$SOURCE_DEST" -type d -exec chmod 0755 {} +
find "$SOURCE_DEST" -type f -exec chmod 0644 {} +
install -Dpm0644 "$SOURCE_IMAGE/LICENSE" /usr/share/licenses/open-iov/LICENSE

if [[ -s "$CERT_SOURCE" ]]; then
    install -Dpm0644 "$CERT_SOURCE" "$CERT_DEST"
fi

if [[ -f "$DOC_SOURCE" ]]; then
    install -Dpm0644 "$DOC_SOURCE" /usr/share/doc/open-iov/README.md
fi

install -d /usr/share/open-iov
cat > /usr/share/open-iov/build-info <<EOF
OPEN_IOV_VERSION=$OPEN_IOV_VERSION
KERNEL_RELEASE=$KERNEL_RELEASE
SOURCE_URL=$OPEN_IOV_SRPM_URL
SOURCE_SHA256=$OPEN_IOV_SRPM_SHA256
BASE_IMAGE=$BASE_IMAGE
MODULE_SIGNED=$signed_module
EOF

depmod -a "$KERNEL_RELEASE"
grep -q 'extra/open-iov/vgsp\.ko' "/usr/lib/modules/$KERNEL_RELEASE/modules.dep" ||
    die "depmod did not record vgsp.ko"
