#!/usr/bin/env bash
# Generate the X.509 key pair used to sign vgsp.ko for Secure Boot.
# The private key is written outside the repository by default usage.

set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 <private-key-directory> [public-certificate-path]" >&2
    exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
key_dir="$1"
cert_path="${2:-$repo_root/certs/open-iov-module-signing.der}"
key_path="$key_dir/open-iov-module-signing.key"

command -v openssl >/dev/null || {
    echo "openssl is required" >&2
    exit 1
}

[[ ! -e "$key_path" ]] || {
    echo "Refusing to overwrite existing private key: $key_path" >&2
    exit 1
}
[[ ! -e "$cert_path" ]] || {
    echo "Refusing to overwrite existing certificate: $cert_path" >&2
    exit 1
}

mkdir -p "$key_dir" "$(dirname "$cert_path")"
chmod 700 "$key_dir"

key_tmp="$(mktemp "$key_dir/.open-iov-signing-key.XXXXXX")"
cert_tmp="$(mktemp "$(dirname "$cert_path")/.open-iov-signing-cert.XXXXXX")"
error_log="$(mktemp)"
cleanup() {
    rm -f "$key_tmp" "$cert_tmp" "$error_log"
}
trap cleanup EXIT

umask 077
if ! openssl req -x509 -newkey rsa:4096 -nodes -days 3650 -sha256 \
    -subj "/CN=Open-IOV module signing" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=codeSigning" \
    -outform DER -keyout "$key_tmp" -out "$cert_tmp" >/dev/null 2>"$error_log"; then
    cat "$error_log" >&2
    exit 1
fi

key_pub="$(openssl pkey -in "$key_tmp" -pubout)"
cert_pub="$(openssl x509 -inform DER -in "$cert_tmp" -pubkey -noout)"
[[ "$key_pub" == "$cert_pub" ]] || {
    echo "Generated private key and certificate do not match" >&2
    exit 1
}

chmod 600 "$key_tmp"
chmod 644 "$cert_tmp"
mv "$key_tmp" "$key_path"
mv "$cert_tmp" "$cert_path"
trap - EXIT

printf 'Private key: %s\n' "$key_path"
printf 'Public certificate: %s\n' "$cert_path"
printf '\n'
printf 'Next steps:\n'
printf '  1. Commit %s.\n' "$cert_path"
printf '  2. Add %s as the GitHub Actions secret OPEN_IOV_MODULE_SIGNING_KEY.\n' "$key_path"
printf '  3. After installing the image, enroll the certificate with mokutil if Secure Boot is enabled.\n'
