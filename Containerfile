# Build inputs are resolved and pinned by build_files/resolve-open-iov-build.sh.
# The same base digest is used for the module build and the final image.
ARG BASE_IMAGE
ARG AKMODS_IMAGE
ARG KERNEL_RELEASE
ARG OPEN_IOV_VERSION=1.0.13
ARG OPEN_IOV_SRPM_URL
ARG OPEN_IOV_SRPM_SHA256
ARG OPEN_IOV_SIGNED=false

# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /
COPY system_files /system_files
COPY certs /certs
COPY docs /docs

# Matching kernel headers from the Universal Blue akmods cache.
FROM ${AKMODS_IMAGE} AS kernel-rpms

# Trusted headers and build tools shared by the build and signing stages.
FROM ${BASE_IMAGE} AS open-iov-toolchain
ARG KERNEL_RELEASE

# Bazzite normally ships the matching kernel-devel package. Fall back to the
# pinned akmods cache if a future base does not.
RUN --mount=type=bind,from=kernel-rpms,source=/kernel-rpms,target=/tmp/kernel-rpms \
    set -eu; \
    dnf5 install -y --setopt=install_weak_deps=False \
        gcc make perl elfutils-libelf-devel openssl curl bsdtar kmod; \
    headers="/usr/src/kernels/${KERNEL_RELEASE}"; \
    if [ ! -f "${headers}/Makefile" ] || [ ! -f "${headers}/Module.symvers" ]; then \
        test -s "/tmp/kernel-rpms/kernel-devel-${KERNEL_RELEASE}.rpm"; \
        test -s "/tmp/kernel-rpms/kernel-devel-matched-${KERNEL_RELEASE}.rpm"; \
        dnf5 install -y --setopt=install_weak_deps=False \
            "/tmp/kernel-rpms/kernel-devel-${KERNEL_RELEASE}.rpm" \
            "/tmp/kernel-rpms/kernel-devel-matched-${KERNEL_RELEASE}.rpm"; \
    fi

# Build vgsp.ko against the exact kernel. This stage must not receive the
# module-signing key: it executes the upstream build.
FROM open-iov-toolchain AS open-iov-builder
ARG KERNEL_RELEASE
ARG OPEN_IOV_VERSION
ARG OPEN_IOV_SRPM_URL
ARG OPEN_IOV_SRPM_SHA256

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    KERNEL_RELEASE="${KERNEL_RELEASE}" \
    OPEN_IOV_VERSION="${OPEN_IOV_VERSION}" \
    OPEN_IOV_SRPM_URL="${OPEN_IOV_SRPM_URL}" \
    OPEN_IOV_SRPM_SHA256="${OPEN_IOV_SRPM_SHA256}" \
    /ctx/open-iov-build.sh

# Sign only the finished module from a clean copy of the trusted toolchain.
FROM open-iov-toolchain AS open-iov-signer
ARG KERNEL_RELEASE
ARG OPEN_IOV_VERSION
ARG OPEN_IOV_SIGNED

COPY --from=open-iov-builder /out /out

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=secret,id=open_iov_signing_key,required=false \
    SIGNING_REQUESTED="${OPEN_IOV_SIGNED}" \
    KERNEL_RELEASE="${KERNEL_RELEASE}" \
    OPEN_IOV_VERSION="${OPEN_IOV_VERSION}" \
    /ctx/open-iov-sign.sh

# Final image
FROM ${BASE_IMAGE}
ARG BASE_IMAGE
ARG KERNEL_RELEASE
ARG OPEN_IOV_VERSION
ARG OPEN_IOV_SRPM_URL
ARG OPEN_IOV_SRPM_SHA256
ARG OPEN_IOV_SIGNED

# Apply repository-provided system files and build-time customizations.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    /ctx/build.sh

### Open-IOV
## Install the kernel module built for this exact kernel. It is deliberately
## inactive until explicitly loaded; see /usr/share/doc/open-iov/README.md.
RUN --mount=type=bind,from=open-iov-signer,source=/out,target=/out \
    --mount=type=bind,from=ctx,source=/,target=/ctx \
    KERNEL_RELEASE="${KERNEL_RELEASE}" \
    OPEN_IOV_VERSION="${OPEN_IOV_VERSION}" \
    OPEN_IOV_SRPM_URL="${OPEN_IOV_SRPM_URL}" \
    OPEN_IOV_SRPM_SHA256="${OPEN_IOV_SRPM_SHA256}" \
    OPEN_IOV_SIGNED="${OPEN_IOV_SIGNED}" \
    BASE_IMAGE="${BASE_IMAGE}" \
    /ctx/open-iov-install.sh

### LINTING
## Verify final image and contents are correct.
RUN bootc container lint

LABEL io.github.qwqtoday.open-iov.version="${OPEN_IOV_VERSION}" \
      io.github.qwqtoday.open-iov.kernel="${KERNEL_RELEASE}" \
      io.github.qwqtoday.open-iov.source-sha256="${OPEN_IOV_SRPM_SHA256}" \
      io.github.qwqtoday.open-iov.signed="${OPEN_IOV_SIGNED}"
