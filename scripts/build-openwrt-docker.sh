#!/bin/bash
# SPDX-License-Identifier: MIT
# Build OpenWrt packages in a cached linux/amd64 Docker SDK environment.

set -euo pipefail

usage() {
    cat >&2 <<EOF
Usage: $0 RELEASE...

Examples:
  $0 24.10.8
  $0 25.12.5 24.10.8
EOF
    exit 64
}

[ "$#" -gt 0 ] || usage

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
docker_bin="${OPENWRT_DOCKER_BIN:-docker}"
image="${OPENWRT_SDK_IMAGE:-egress-manager-openwrt-sdk:bookworm}"
cache_volume="${OPENWRT_SDK_CACHE_VOLUME:-egress-manager-openwrt-sdk-cache}"

"$docker_bin" build \
    --platform linux/amd64 \
    --file "$project_dir/docker/openwrt-sdk.Dockerfile" \
    --tag "$image" \
    "$project_dir/docker"

run_arguments=(
    --rm
    --platform linux/amd64
    --env "HOST_UID=$(id -u)"
    --env "HOST_GID=$(id -g)"
    --env OPENWRT_SDK_CACHE_DIR=/var/cache/openwrt-sdk
    --volume "$project_dir:/workspace"
    --volume "$cache_volume:/var/cache/openwrt-sdk"
    --workdir /workspace
)

if [ -n "${OPENWRT_DOWNLOADS_URL:-}" ]; then
    run_arguments+=(--env "OPENWRT_DOWNLOADS_URL=$OPENWRT_DOWNLOADS_URL")
fi

"$docker_bin" run "${run_arguments[@]}" "$image" "$@"
