#!/bin/bash
# SPDX-License-Identifier: MIT
# Prepare a linux/amd64 SDK host when needed and run requested package builds.

set -euo pipefail

[ "$#" -gt 0 ] || {
    echo "Usage: $0 RELEASE..." >&2
    exit 64
}

export DEBIAN_FRONTEND=noninteractive
if [ "${OPENWRT_CONTAINER_DEPS_READY:-0}" != 1 ]; then
    if [ -n "${DEBIAN_MIRROR:-}" ]; then
        for sources_file in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources; do
            [ -f "$sources_file" ] || continue
            sed -i \
                -e "s|http://deb.debian.org/debian-security|${DEBIAN_SECURITY_MIRROR:-$DEBIAN_MIRROR-security}|g" \
                -e "s|http://deb.debian.org/debian|$DEBIAN_MIRROR|g" \
                "$sources_file"
        done
    fi

    apt_options=(
        -o Acquire::ForceIPv4=true
        -o Acquire::Retries=3
        -o Acquire::http::Timeout=30
        -o Acquire::https::Timeout=30
    )
    apt-get "${apt_options[@]}" update
    apt-get "${apt_options[@]}" install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        file \
        gawk \
        git \
        gettext \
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
    rm -rf /var/lib/apt/lists/*
fi

for release in "$@"; do
    /workspace/scripts/build-openwrt-packages.sh "$release"
    if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then
        chown -R "$HOST_UID:$HOST_GID" "/workspace/artifacts/$release"
    fi
done
