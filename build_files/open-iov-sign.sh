#!/usr/bin/env bash
# Sign the already-built vgsp.ko in a clean stage. The upstream build runs
# elsewhere and never has access to this signing key.
#
# A signing key may be mounted at /run/secrets/open_iov_signing_key. The
# matching DER public certificate is read from /ctx/certs.

set -euo pipefail

KERNEL_RELEASE="${KERNEL_RELEASE:?}"
OPEN_IOV_VERSION="${OPEN_IOV_VERSION:?}"
SIGNING_REQUESTED="${SIGNING_REQUESTED:?}"
SECRET_KEY="/run/secrets/open_iov_signing_key"
SIGNING_CERT="/ctx/certs/open-iov-module-signing.der"
MODULE="/out/vgsp.ko"

die() {
    printf 'open-iov-sign: error: %s\n' "$*" >&2
    exit 1
}

[[ -f "$MODULE" ]] || die "missing built module at $MODULE"
[[ "$SIGNING_REQUESTED" == "true" || "$SIGNING_REQUESTED" == "false" ]] ||
    die "SIGNING_REQUESTED must be true or false"
[[ "$(modinfo -F name "$MODULE")" == "vgsp" ]] || die "unexpected module name"
[[ "$(modinfo -F version "$MODULE")" == "$OPEN_IOV_VERSION" ]] ||
    die "module version does not match $OPEN_IOV_VERSION"
[[ "$(modinfo -F license "$MODULE")" == "GPL" ]] || die "unexpected module license"
vermagic="$(modinfo -F vermagic "$MODULE")"
[[ "$vermagic" == "$KERNEL_RELEASE "* ]] ||
    die "module vermagic '$vermagic' does not match kernel $KERNEL_RELEASE"

if [[ "$SIGNING_REQUESTED" == "false" ]]; then
    [[ ! -e "$SECRET_KEY" ]] ||
        die "a signing key is mounted but OPEN_IOV_SIGNED=false"
    printf 'No module signing key supplied; vgsp.ko is unsigned\n'
    exit 0
fi

[[ -e "$SECRET_KEY" ]] ||
    die "OPEN_IOV_SIGNED=true but no signing key was supplied"
[[ -s "$SECRET_KEY" ]] || die "signing key secret is empty"
[[ -s "$SIGNING_CERT" ]] ||
    die "signing key was supplied but the public certificate is missing: $SIGNING_CERT"

key_pub="$(openssl pkey -in "$SECRET_KEY" -pubout 2>/dev/null)" ||
    die "could not read the signing key"
cert_pub="$(openssl x509 -inform DER -in "$SIGNING_CERT" -pubkey -noout 2>/dev/null)" ||
    die "could not read the signing certificate"
[[ "$key_pub" == "$cert_pub" ]] ||
    die "signing key does not match the committed certificate"
openssl x509 -inform DER -in "$SIGNING_CERT" -checkend 0 -noout >/dev/null ||
    die "signing certificate has expired"

sig_hash="$(sed -nE 's/^CONFIG_MODULE_SIG_HASH="([^"]+)"/\1/p' \
    "/usr/lib/modules/$KERNEL_RELEASE/config" 2>/dev/null || true)"
sig_hash="${sig_hash:-sha256}"
sign_file="/usr/src/kernels/$KERNEL_RELEASE/scripts/sign-file"
[[ -x "$sign_file" ]] || die "kernel sign-file tool is missing"

"$sign_file" "$sig_hash" "$SECRET_KEY" "$SIGNING_CERT" "$MODULE"
[[ -n "$(modinfo -F signer "$MODULE")" ]] ||
    die "module was not signed successfully"
printf 'Signed vgsp.ko with the committed certificate (%s)\n' "$sig_hash"
