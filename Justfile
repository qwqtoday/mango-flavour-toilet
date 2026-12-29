set dotenv-filename := "image.env"
set dotenv-load

export image_name := env_var("IMAGE_NAME")
export repo_organization := env_var("REPO_ORGANIZATION")
export image_desc := env_var("IMAGE_DESC")
export default_tag := env_var("DEFAULT_TAG")
export base_image := env_var("BASE_IMAGE")
export open_iov_kernel_flavor := env_var("OPEN_IOV_KERNEL_FLAVOR")
export open_iov_version := env_var("OPEN_IOV_VERSION")
export open_iov_srpm_url := env_var("OPEN_IOV_SRPM_URL")
export open_iov_srpm_sha256 := env_var("OPEN_IOV_SRPM_SHA256")

[private]
default:
    @just --list

# Check Just Syntax
[group('Just')]
check:
    #!/usr/bin/env bash
    find . -type f -name "*.just" | while read -r file; do
    	echo "Checking syntax: $file"
    	just --unstable --fmt --check -f $file
    done
    echo "Checking syntax: Justfile"
    just --unstable --fmt --check -f Justfile

# Fix Just Syntax
[group('Just')]
fix:
    #!/usr/bin/env bash
    find . -type f -name "*.just" | while read -r file; do
    	echo "Checking syntax: $file"
    	just --unstable --fmt -f $file
    done
    echo "Checking syntax: Justfile"
    just --unstable --fmt -f Justfile || { exit 1; }

# Generate the Open-IOV kernel-module signing key pair
[group('Open-IOV')]
open-iov-signing-key $secret_dir:
    ./scripts/open-iov-signing-key.sh "{{ secret_dir }}"

# Test the Open-IOV build and input-resolution tooling
[group('Open-IOV')]
test-open-iov:
    ./tests/test-open-iov-tooling.sh

# Build the image, resolving and pinning the base and matching kernel headers
build $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash

    set -euox pipefail

    BUILD_ARGS=()
    LABELS=()
    RESOLVED_FILE="$(mktemp)"
    trap 'rm -f "${RESOLVED_FILE}"' EXIT

    BASE_IMAGE={{ base_image }} \
    OPEN_IOV_KERNEL_FLAVOR={{ open_iov_kernel_flavor }} \
        ./build_files/resolve-open-iov-build.sh >"${RESOLVED_FILE}"
    # shellcheck disable=SC1090
    source "${RESOLVED_FILE}"

    BUILD_ARGS+=("--build-arg" "BASE_IMAGE=${RESOLVED_BASE_IMAGE}")
    BUILD_ARGS+=("--build-arg" "AKMODS_IMAGE=${RESOLVED_AKMODS_IMAGE}")
    BUILD_ARGS+=("--build-arg" "KERNEL_RELEASE=${RESOLVED_KERNEL_RELEASE}")
    BUILD_ARGS+=("--build-arg" "OPEN_IOV_VERSION={{ open_iov_version }}")
    BUILD_ARGS+=("--build-arg" "OPEN_IOV_SRPM_URL={{ open_iov_srpm_url }}")
    BUILD_ARGS+=("--build-arg" "OPEN_IOV_SRPM_SHA256={{ open_iov_srpm_sha256 }}")

    OPEN_IOV_SIGNED=false
    if [[ -n "${OPEN_IOV_SIGNING_KEY_FILE:-}" ]]; then
        [[ -s "${OPEN_IOV_SIGNING_KEY_FILE}" ]] || {
            echo "OPEN_IOV_SIGNING_KEY_FILE is missing or empty: ${OPEN_IOV_SIGNING_KEY_FILE}" >&2
            exit 1
        }
        BUILD_ARGS+=("--secret" "id=open_iov_signing_key,src=${OPEN_IOV_SIGNING_KEY_FILE}")
        OPEN_IOV_SIGNED=true
    fi
    BUILD_ARGS+=("--build-arg" "OPEN_IOV_SIGNED=${OPEN_IOV_SIGNED}")

    if [[ -z "$(git status -s)" ]]; then
        GIT_SHA=$(git rev-parse --short HEAD)
        LABELS+=("--label" "org.opencontainers.image.documentation=https://raw.githubusercontent.com/{{ repo_organization }}/{{ image_name }}/${GIT_SHA}/README.md")
        LABELS+=("--label" "org.opencontainers.image.source=https://github.com/{{ repo_organization }}/{{ image_name }}/blob/${GIT_SHA}/Containerfile")
        LABELS+=("--label" "org.opencontainers.image.url=https://github.com/{{ repo_organization }}/{{ image_name }}/tree/${GIT_SHA}")
        LABELS+=("--label" "org.opencontainers.image.version={{ default_tag }}.$(date +%Y%m%d)-${GIT_SHA}")
    fi

    LABELS+=("--label" "org.opencontainers.image.created=$(date -u +%Y\-%m\-%d\T%H\:%M\:%S\Z)")
    LABELS+=("--label" "org.opencontainers.image.description={{ image_desc }}")
    LABELS+=("--label" "org.opencontainers.image.title={{ image_name }}")
    LABELS+=("--label" "org.opencontainers.image.vendor={{ repo_organization }}")

    PODMAN_BUILD_ARGS=("${BUILD_ARGS[@]}" "${LABELS[@]}" --tag "${target_image}:${tag}" --file Containerfile)

    podman build "${PODMAN_BUILD_ARGS[@]}" .

# Rechunk the image with chunkah
rechunk $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash

    set -xeuo pipefail

    # TODO: pin chunkah image to hash once mature enough
    # You may run into space issues on github runners as we are making a
    # complete copy of the image, which likely has no shared layers, unless your
    # base image is also using chunkah
    CHUNKAH_CONFIG_FILE="$(mktemp)"

    # You may omit the current directory here if you are confident that you
    # won't run out of space on /tmp for your image
    CHUNKAH_OUTPUT_DIR="$(mktemp -d ./"${target_image}"_chunkah_XXXXXX)"

    trap 'rm -f "${CHUNKAH_CONFIG_FILE}"; rm -rf "${CHUNKAH_OUTPUT_DIR}"' EXIT
    podman inspect "${target_image}:${tag}" > "${CHUNKAH_CONFIG_FILE}"

    podman run --rm \
      --mount=type=image,src="${target_image}:${tag}",target=/chunkah \
      -v "${CHUNKAH_CONFIG_FILE}:/chunkah-config.json:ro,Z" \
      -v "${CHUNKAH_OUTPUT_DIR}:/run/out:Z" \
      quay.io/coreos/chunkah:latest \
      build \
      --verbose \
      --compressed \
      --max-layers 128 \
      --prune /sysroot/ \
      --label ostree.commit- --label ostree.final-diffid- \
      --config /chunkah-config.json \
      --output oci:/run/out/chunked

    CHUNKED_IMAGE="$(podman pull "oci:${CHUNKAH_OUTPUT_DIR}/chunked")"
    podman tag "${CHUNKED_IMAGE}" "${target_image}:${tag}"

# Generate Default Tag
[group('Utility')]
generate-default-tag $tag=default_tag:
    #!/usr/bin/env bash
    set -eoux pipefail

    echo "${tag}"

# Generate Tags
[group('Utility')]
generate-build-tags $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash
    set -eoux pipefail

    DATE=$(date +%Y%m%d)
    BUILD_TAGS=()
    if [[ -z "$(git status -s)" ]]; then
        GIT_SHA=$(git rev-parse --short HEAD)
        BUILD_TAGS+=("${tag}-${GIT_SHA}")
        BUILD_TAGS+=("${tag}-${DATE}-${GIT_SHA}")
        BUILD_TAGS+=("${DATE}-${GIT_SHA}")
    fi

    BUILD_TAGS+=("${DATE}")
    BUILD_TAGS+=("${tag}")
    BUILD_TAGS+=("${tag}-${DATE}")

    echo "${BUILD_TAGS[@]}"

# Tag Images
[group('Utility')]
tag-images $target_image=image_name $tag=default_tag tags="":
    #!/usr/bin/env bash
    set -eoux pipefail

    # Get Image, and untag
    IMAGE=$(podman inspect ${target_image}:${tag} | jq -r .[].Id)
    podman untag ${IMAGE}

    # Tag Image
    for tag in {{ tags }}; do
        podman tag $IMAGE "${target_image}:${tag}"
    done

    # Show Images
    podman images

# Image Name
[group('Utility')]
[private]
image_name $target_image=image_name:
    #!/usr/bin/env bash
    set -eoux pipefail

    echo "${image_name}"

# Run shellcheck on all Bash scripts
[group('Lint')]
lint:
    #!/usr/bin/env bash
    set -eoux pipefail
    if ! command -v shellcheck &> /dev/null; then
        echo "shellcheck could not be found. Please install it."
        exit 1
    fi
    find . -iname "*.sh" -type f -exec shellcheck "{}" ';'

# Format all Bash scripts with shfmt
[group('Lint')]
format:
    #!/usr/bin/env bash
    set -eoux pipefail
    if ! command -v shfmt &> /dev/null; then
        echo "shfmt could not be found. Please install it."
        exit 1
    fi
    find . -iname "*.sh" -type f -exec shfmt --write "{}" ';'
