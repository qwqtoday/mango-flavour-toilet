#!/usr/bin/env bash
# Verify that an image contains the expected Open-IOV module and metadata.

set -euo pipefail

usage() {
    echo "usage: $0 <image-ref> [--require-signature]" >&2
    exit 2
}

[[ $# -ge 1 && $# -le 2 ]] || usage
image="$1"
require_signature=false
if [[ $# -eq 2 ]]; then
    [[ "$2" == "--require-signature" ]] || usage
    require_signature=true
fi

PODMAN="${PODMAN:-podman}"
VERSION_LABEL="io.github.qwqtoday.open-iov.version"
KERNEL_LABEL="io.github.qwqtoday.open-iov.kernel"
SOURCE_LABEL="io.github.qwqtoday.open-iov.source-sha256"
SIGNED_LABEL="io.github.qwqtoday.open-iov.signed"

label_value() {
    "$PODMAN" image inspect --format "{{ index .Labels \"$1\" }}" "$image"
}

version="$(label_value "$VERSION_LABEL")"
kernel="$(label_value "$KERNEL_LABEL")"
source_sha256="$(label_value "$SOURCE_LABEL")"
signed_label="$(label_value "$SIGNED_LABEL")"

[[ -n "$version" && "$version" != "<no value>" ]] || {
    echo "verify-open-iov: $VERSION_LABEL is missing" >&2
    exit 1
}
[[ "$kernel" =~ ^[0-9]+\.[0-9]+\.[0-9]+.*\.fc[0-9]+\.x86_64$ ]] || {
    echo "verify-open-iov: invalid or missing $KERNEL_LABEL: $kernel" >&2
    exit 1
}
[[ "$source_sha256" =~ ^[0-9a-f]{64}$ ]] || {
    echo "verify-open-iov: invalid or missing $SOURCE_LABEL" >&2
    exit 1
}
[[ "$signed_label" == "true" || "$signed_label" == "false" ]] || {
    echo "verify-open-iov: invalid or missing $SIGNED_LABEL" >&2
    exit 1
}
if [[ "$require_signature" == "true" && "$signed_label" != "true" ]]; then
    echo "verify-open-iov: image is not labelled as having a signed module" >&2
    exit 1
fi

require_inside="$require_signature"
if [[ "$signed_label" == "true" ]]; then
    require_inside=true
fi

# The container-side script is intentionally single-quoted.
# shellcheck disable=SC2016
"$PODMAN" run --rm --pull=never --network=none \
    --env EXPECTED_VERSION="$version" \
    --env EXPECTED_KERNEL="$kernel" \
    --env REQUIRE_SIGNATURE="$require_inside" \
    --entrypoint /bin/bash "$image" -euo pipefail -c '
        module="$(find /usr/lib/modules -type f -path "*/extra/open-iov/vgsp.ko" -print -quit)"
        [[ -n "$module" ]] || { echo "vgsp.ko is not installed" >&2; exit 1; }
        [[ "$(modinfo -F name "$module")" == "vgsp" ]] || { echo "wrong module name" >&2; exit 1; }
        [[ "$(modinfo -F version "$module")" == "$EXPECTED_VERSION" ]] || {
            echo "module version does not match $EXPECTED_VERSION" >&2
            exit 1
        }
        [[ "$(modinfo -F license "$module")" == "GPL" ]] || { echo "unexpected module license" >&2; exit 1; }
        [[ "$(modinfo -F vermagic "$module")" == "$EXPECTED_KERNEL "* ]] || {
            echo "module vermagic does not match $EXPECTED_KERNEL" >&2
            exit 1
        }
        installed_kernel="$(rpm -q kernel --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" | sort -u)"
        [[ "$installed_kernel" == "$EXPECTED_KERNEL" ]] || {
            echo "image kernel $installed_kernel does not match $EXPECTED_KERNEL" >&2
            exit 1
        }
        [[ -d "/usr/src/open-iov-$EXPECTED_VERSION" ]] || { echo "module source is not installed" >&2; exit 1; }
        [[ -s /usr/share/licenses/open-iov/LICENSE ]] || { echo "Open-IOV license is not installed" >&2; exit 1; }
        grep -q "^blacklist vgsp$" /usr/lib/modprobe.d/open-iov.conf || {
            echo "vgsp is not blacklisted from automatic loading" >&2
            exit 1
        }
        if [[ "$REQUIRE_SIGNATURE" == "true" ]]; then
            [[ -s /usr/share/open-iov/open-iov-module-signing.der ]] || {
                echo "signed module has no public certificate" >&2
                exit 1
            }
            [[ -n "$(modinfo -F signer "$module")" ]] || {
                echo "vgsp.ko has no module signature" >&2
                exit 1
            }
        fi
        printf "vgsp %s for %s verified%s\n" "$EXPECTED_VERSION" "$EXPECTED_KERNEL" \
            "$([[ "$REQUIRE_SIGNATURE" == "true" ]] && printf " (signed)" || true)"
    '
