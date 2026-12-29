#!/bin/bash

set -ouex pipefail

# Copy the repository's system files into the image.
cp -avf "/ctx/system_files"/. /

# Use the GSP firmware installed by the base image's NVIDIA driver.
firmware="$(find /usr/lib/firmware/nvidia -type f -name 'gsp_ga10x.bin' 2>/dev/null | sort -V | tail -n 1 || true)"
if [[ -z "${firmware}" ]]; then
    echo "Open-IOV: no gsp_ga10x.bin firmware found; cannot configure the default GA10x profile" >&2
    exit 1
fi
firmware="${firmware#/usr/lib/firmware/}"
options="/usr/lib/modprobe.d/open-iov-options.conf"
sed -i "s|@OPEN_IOV_GSP_FIRMWARE@|${firmware}|" "${options}"
if grep -q '@OPEN_IOV_GSP_FIRMWARE@' "${options}"; then
    echo "Open-IOV: failed to substitute the GSP firmware path in ${options}" >&2
    exit 1
fi
echo "Open-IOV default firmware: ${firmware}"

# Start loading vgsp automatically at the default multi-user boot.
install -d /usr/lib/systemd/system/multi-user.target.wants
ln -sf ../open-iov.service /usr/lib/systemd/system/multi-user.target.wants/open-iov.service
