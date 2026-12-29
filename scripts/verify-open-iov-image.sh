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
        grep -q "^blacklist vgsp$" /usr/lib/modprobe.d/open-iov-blacklist.conf || {
            echo "vgsp is not blacklisted from automatic loading" >&2
            exit 1
        }
        [[ -x /usr/bin/modprobe ]] || { echo "modprobe is missing from the image" >&2; exit 1; }
        [[ -s /usr/lib/systemd/system/open-iov.service ]] || { echo "Open-IOV boot service is not installed" >&2; exit 1; }
        [[ -L /usr/lib/systemd/system/multi-user.target.wants/open-iov.service ]] || {
            echo "Open-IOV boot service is not enabled" >&2
            exit 1
        }
        [[ -s /usr/lib/bootc/kargs.d/10-open-iov.toml ]] || {
            echo "Open-IOV default kernel arguments are not installed" >&2
            exit 1
        }
        grep -q "module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm,nouveau" \
            /usr/lib/bootc/kargs.d/10-open-iov.toml || {
            echo "NVIDIA is not blacklisted in the default kernel arguments" >&2
            exit 1
        }
        grep -q "systemd.unit=multi-user.target" /usr/lib/bootc/kargs.d/10-open-iov.toml || {
            echo "The default multi-user target is not configured" >&2
            exit 1
        }
        options="/usr/lib/modprobe.d/open-iov-options.conf"
        grep -q "^options vgsp " "${options}" || {
            echo "Open-IOV module options are missing" >&2
            exit 1
        }
        if grep -q "@OPEN_IOV_GSP_FIRMWARE@" "${options}"; then
            echo "Open-IOV firmware path was not generated" >&2
            exit 1
        fi
        firmware="$(sed -n "s/.*gsp_phys_fw=\([^ ]*\).*/\1/p" "${options}")"
        [[ -n "${firmware}" && -s "/usr/lib/firmware/${firmware}" ]] || {
            echo "Open-IOV GSP firmware is missing: ${firmware}" >&2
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
