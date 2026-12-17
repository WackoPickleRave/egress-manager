# syntax=docker/dockerfile:1

FROM --platform=linux/amd64 debian:bookworm

ENV DEBIAN_FRONTEND=noninteractive \
    OPENWRT_CONTAINER_DEPS_READY=1 \
    OPENWRT_SDK_CACHE_DIR=/var/cache/openwrt-sdk

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        file \
        gawk \
        gettext \
        git \
        libncurses-dev \
        python3 \
        python3-distutils \
        rsync \
        tar \
        unzip \
        util-linux \
        wget \
        xz-utils \
        zstd

WORKDIR /workspace

ENTRYPOINT ["bash", "/workspace/docker/openwrt-sdk-build-container.sh"]
