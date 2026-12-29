#!/usr/bin/env bash
# Exercise the resolver's success and failure paths and the signing-key helper.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mock_podman="$repo_root/tests/mock-podman"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_eq() {
    local actual="$1" expected="$2" label="$3"
    [[ "$actual" == "$expected" ]] ||
        fail "$label: expected '$expected', got '$actual'"
}

printf '%s\n' '== shell syntax =='
while IFS= read -r script; do
    bash -n "$script" || fail "syntax error in $script"
done < <(find "$repo_root/build_files" "$repo_root/scripts" "$repo_root/tests" \
    -maxdepth 2 -type f \( -name '*.sh' -o -name 'mock-podman' \) -print | sort)

printf '%s\n' '== default boot configuration =='
python3 - "$repo_root" <<'PY'
import sys
import tomllib
from pathlib import Path

root = Path(sys.argv[1])
kargs_file = root / "system_files/usr/lib/bootc/kargs.d/10-open-iov.toml"
kargs = " ".join(tomllib.loads(kargs_file.read_text())["kargs"])
required = [
    "module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm,nouveau",
    "systemd.unit=multi-user.target",
]
for item in required:
    if item not in kargs:
        raise SystemExit(f"missing kernel argument: {item}")

options = (root / "system_files/usr/lib/modprobe.d/open-iov-options.conf").read_text()
for item in (
    "gsp_phys_gpu=1",
    "gsp_phys_hazard_ack=1",
    "gsp_phys_boot=1",
    "gsp_phys_fw=@OPEN_IOV_GSP_FIRMWARE@",
    "gsp_phys_verbatim_gl=2",
):
    if item not in options:
        raise SystemExit(f"missing module option: {item}")

service = (root / "system_files/usr/lib/systemd/system/open-iov.service").read_text()
for item in (
    "ExecStart=/usr/bin/modprobe vgsp",
    "ConditionKernelCommandLine=!open-iov.disable",
    "WantedBy=multi-user.target",
):
    if item not in service:
        raise SystemExit(f"missing service configuration: {item}")
PY

printf '%s\n' '== resolver success =='
set +e
BASE_IMAGE=ghcr.io/ublue-os/bazzite-dx-nvidia:stable \
OPEN_IOV_KERNEL_FLAVOR=ogc \
PODMAN="$mock_podman" \
    "$repo_root/build_files/resolve-open-iov-build.sh" >"$tmp/resolved" 2>"$tmp/resolved.err"
status=$?
set -e
[[ $status -eq 0 ]] || { cat "$tmp/resolved.err" >&2; fail "resolver failed"; }
# shellcheck disable=SC1090,SC1091
source "$tmp/resolved"
assert_eq "$RESOLVED_BASE_IMAGE" \
    "ghcr.io/ublue-os/bazzite-dx-nvidia@sha256:1111111111111111111111111111111111111111111111111111111111111111" \
    "base image ref"
assert_eq "$RESOLVED_AKMODS_IMAGE" \
    "ghcr.io/ublue-os/akmods@sha256:2222222222222222222222222222222222222222222222222222222222222222" \
    "akmods image ref"
assert_eq "$RESOLVED_KERNEL_RELEASE" "7.3.9-ogc1.1.fc45.x86_64" "kernel"
assert_eq "$RESOLVED_FEDORA_VERSION" "45" "fedora version"

expect_resolver_failure() {
    local expected="$1"
    shift
    if env BASE_IMAGE=ghcr.io/ublue-os/bazzite-dx-nvidia:stable \
        OPEN_IOV_KERNEL_FLAVOR=ogc \
        PODMAN="$mock_podman" \
        "$@" "$repo_root/build_files/resolve-open-iov-build.sh" \
        >"$tmp/failure.out" 2>"$tmp/failure.err"; then
        fail "resolver unexpectedly succeeded"
    fi
    grep -q "$expected" "$tmp/failure.err" ||
        { cat "$tmp/failure.err" >&2; fail "missing error containing: $expected"; }
}

printf '%s\n' '== resolver failures =='
expect_resolver_failure "does not match configured flavor" \
    MOCK_BASE_KERNEL=7.3.9-1.fc45.x86_64
expect_resolver_failure "does not match base kernel" \
    MOCK_AKMODS_KERNEL=7.3.8-ogc1.1.fc45.x86_64
expect_resolver_failure "supported only on x86_64" \
    OPEN_IOV_PLATFORM=linux/arm64

printf '%s\n' '== signing-key helper =='
key_dir="$tmp/signing"
cert_path="$tmp/public-cert.der"
"$repo_root/scripts/open-iov-signing-key.sh" "$key_dir" "$cert_path" >/dev/null
[[ -f "$key_dir/open-iov-module-signing.key" ]] || fail "private key was not created"
[[ -f "$cert_path" ]] || fail "certificate was not created"
[[ "$(stat -c '%a' "$key_dir/open-iov-module-signing.key")" == "600" ]] ||
    fail "private key mode is not 600"
[[ "$(stat -c '%a' "$cert_path")" == "644" ]] ||
    fail "certificate mode is not 644"

key_pub="$(openssl pkey -in "$key_dir/open-iov-module-signing.key" -pubout)"
cert_pub="$(openssl x509 -inform DER -in "$cert_path" -pubkey -noout)"
[[ "$key_pub" == "$cert_pub" ]] || fail "generated key and certificate do not match"
openssl x509 -inform DER -in "$cert_path" -noout -checkend 0 >/dev/null ||
    fail "generated certificate is expired"
openssl x509 -inform DER -in "$cert_path" -noout -text >"$tmp/certificate.txt"
grep -q 'Code Signing' "$tmp/certificate.txt" ||
    fail "generated certificate lacks the codeSigning usage"

if "$repo_root/scripts/open-iov-signing-key.sh" "$key_dir" "$cert_path" >/dev/null 2>&1; then
    fail "signing-key helper overwrote an existing key pair"
fi

printf '%s\n' 'All Open-IOV tooling tests passed.'
