#!/usr/bin/env bash
# Resolve the base image, its exact kernel, and matching kernel headers to a
# consistent set of immutable image references. Prints shell assignments on
# stdout; diagnostics go to stderr.

set -euo pipefail

PODMAN="${PODMAN:-podman}"
PLATFORM="${OPEN_IOV_PLATFORM:-linux/amd64}"
AKMODS_REPO="${OPEN_IOV_AKMODS_REPO:-ghcr.io/ublue-os/akmods}"
BASE_IMAGE="${BASE_IMAGE:-}"
KERNEL_FLAVOR="${OPEN_IOV_KERNEL_FLAVOR:-ogc}"

log() {
    printf 'resolve-open-iov: %s\n' "$*" >&2
}

die() {
    printf 'resolve-open-iov: error: %s\n' "$*" >&2
    exit 1
}

image_repo_digest() {
    local ref="$1"
    "$PODMAN" image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$ref" |
        awk 'NF && !found { print; found=1 }'
}

pull_and_pin() {
    local image="$1" resolved digest

    "$PODMAN" pull --platform "$PLATFORM" "$image" >&2
    resolved="$(image_repo_digest "$image")"
    [[ -n "$resolved" ]] || die "no repository digest found for $image"

    digest="${resolved##*@}"
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] ||
        die "invalid image digest for $image: $digest"

    printf '%s\n' "$resolved"
}

image_label() {
    local ref="$1" key="$2"
    "$PODMAN" image inspect --format "{{ index .Labels \"$key\" }}" "$ref"
}

[[ -n "$BASE_IMAGE" ]] || die "BASE_IMAGE is required"
[[ -n "$KERNEL_FLAVOR" ]] || die "OPEN_IOV_KERNEL_FLAVOR is required"
[[ "$PLATFORM" == "linux/amd64" ]] ||
    die "Open-IOV is supported only on x86_64 (platform is $PLATFORM)"

log "pulling base image"
BASE_REF="$(pull_and_pin "$BASE_IMAGE")"

KERNEL_RELEASE="$(image_label "$BASE_REF" "ostree.linux")"
[[ "$KERNEL_RELEASE" =~ ^[0-9]+\.[0-9]+\.[0-9]+.*\.fc[0-9]+\.x86_64$ ]] ||
    die "base image has no usable x86_64 kernel label (got: ${KERNEL_RELEASE:-<empty>})"
[[ "$KERNEL_RELEASE" == *"-${KERNEL_FLAVOR}"* ]] ||
    die "base kernel $KERNEL_RELEASE does not match configured flavor $KERNEL_FLAVOR"

FEDORA_VERSION="$(sed -nE 's/.*\.fc([0-9]+)\.x86_64$/\1/p' <<<"$KERNEL_RELEASE")"
[[ -n "$FEDORA_VERSION" ]] ||
    die "could not determine the Fedora release from $KERNEL_RELEASE"

AKMODS_TAG="${KERNEL_FLAVOR}-${FEDORA_VERSION}-${KERNEL_RELEASE}"
AKMODS_IMAGE="${AKMODS_REPO}:${AKMODS_TAG}"
log "pulling matching akmods image for kernel $KERNEL_RELEASE"
AKMODS_REF="$(pull_and_pin "$AKMODS_IMAGE")"

AKMODS_KERNEL_RELEASE="$(image_label "$AKMODS_REF" "ostree.linux")"
[[ "$AKMODS_KERNEL_RELEASE" == "$KERNEL_RELEASE" ]] ||
    die "akmods image kernel $AKMODS_KERNEL_RELEASE does not match base kernel $KERNEL_RELEASE"

log "checking the matching kernel-devel packages"
"$PODMAN" run --rm --network=none --platform "$PLATFORM" \
    --entrypoint /bin/sh "$AKMODS_REF" -ec "
        test -f '/kernel-rpms/kernel-devel-${KERNEL_RELEASE}.rpm'
        test -f '/kernel-rpms/kernel-devel-matched-${KERNEL_RELEASE}.rpm'
    " >&2 ||
    die "akmods image does not contain kernel-devel packages for $KERNEL_RELEASE"

printf 'RESOLVED_BASE_IMAGE=%q\n' "$BASE_REF"
printf 'RESOLVED_AKMODS_IMAGE=%q\n' "$AKMODS_REF"
printf 'RESOLVED_KERNEL_RELEASE=%q\n' "$KERNEL_RELEASE"
printf 'RESOLVED_KERNEL_FLAVOR=%q\n' "$KERNEL_FLAVOR"
printf 'RESOLVED_FEDORA_VERSION=%q\n' "$FEDORA_VERSION"
printf 'RESOLVED_BASE_DIGEST=%q\n' "${BASE_REF##*@}"
printf 'RESOLVED_AKMODS_DIGEST=%q\n' "${AKMODS_REF##*@}"
