#!/bin/sh
# SPDX-License-Identifier: MIT
# Build egress-manager and luci-app-egress-manager with an official OpenWrt x86/64 SDK.

set -eu

usage() {
    echo "Usage: $0 [--dry-run] {25.12.5|24.10.8}" >&2
    exit 64
}

dry_run=0
if [ "${1:-}" = "--dry-run" ]; then
    dry_run=1
    shift
fi

[ "$#" -eq 1 ] || usage
release="$1"

case "$release" in
    25.12.5)
        extension=apk
        sdk_file='openwrt-sdk-25.12.5-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst'
        sdk_sha256='0c8df0151a1e88feb7c03d694d61f6a18d51872815b7c811d76e2b77504d5e9c'
        ;;
    24.10.8)
        extension=ipk
        sdk_file='openwrt-sdk-24.10.8-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst'
        sdk_sha256='ac4a0405d2eea821b06f93c14ba13ffa90ad0457648903df7dde02570027ab21'
        ;;
    *)
        echo "Unsupported OpenWrt release: $release" >&2
        exit 64
        ;;
esac

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
downloads_url="${OPENWRT_DOWNLOADS_URL:-https://downloads.openwrt.org}"
sdk_url="${downloads_url%/}/releases/$release/targets/x86/64/$sdk_file"
artifact_dir="$project_dir/artifacts/$release"

cat <<EOF
Release: $release
Target: x86/64
Package: egress-manager
Package: luci-app-egress-manager
Artifact extension: $extension
SDK: $sdk_url
Artifacts: $artifact_dir
EOF

[ "$dry_run" -eq 0 ] || exit 0

case "$(uname -s):$(uname -m)" in
    Linux:x86_64) ;;
    *)
        echo "Real SDK builds require a Linux x86_64 environment (current: $(uname -s) $(uname -m))." >&2
        echo "Run this script in a linux/amd64 container with the workspace mounted." >&2
        exit 69
        ;;
esac

for command in curl sha256sum tar make find; do
    command -v "$command" >/dev/null 2>&1 || {
        echo "Missing required command: $command" >&2
        exit 69
    }
done

work_dir=$(mktemp -d)
cache_extract_dir=
cleanup() {
    rm -rf "$work_dir"
    if [ -n "$cache_extract_dir" ]; then
        rm -rf "$cache_extract_dir"
    fi
}
trap cleanup EXIT HUP INT TERM
archive="$work_dir/$sdk_file"
sdk_dir=
sdk_cache_reused=0

mkdir -p "$artifact_dir"
rm -f "$artifact_dir"/*."$extension" "$artifact_dir"/*.log

if [ -n "${OPENWRT_SDK_CACHE_DIR:-}" ]; then
    case "$OPENWRT_SDK_CACHE_DIR" in
        /) echo "OPENWRT_SDK_CACHE_DIR must not be the filesystem root" >&2; exit 64 ;;
        /*) ;;
        *) echo "OPENWRT_SDK_CACHE_DIR must be an absolute path" >&2; exit 64 ;;
    esac

    command -v flock >/dev/null 2>&1 || {
        echo "Missing required command for cached builds: flock" >&2
        exit 69
    }

    cache_release_dir="${OPENWRT_SDK_CACHE_DIR%/}/$release"
    cached_sdk_dir="$cache_release_dir/sdk"
    cached_archive="$cache_release_dir/$sdk_file"
    cache_marker="$cached_sdk_dir/.egress-manager-sdk-sha256"
    mkdir -p "$cache_release_dir"

    exec 9>"$cache_release_dir/.build.lock"
    flock 9

    if [ -f "$cache_marker" ] && \
       [ "$(cat "$cache_marker")" = "$sdk_sha256" ] && \
       [ -x "$cached_sdk_dir/scripts/feeds" ] && \
       [ -f "$cached_sdk_dir/feeds.conf.default" ]; then
        sdk_dir="$cached_sdk_dir"
        sdk_cache_reused=1
        echo "SDK cache: reusing $sdk_dir"
    else
        if [ -f "$cached_archive" ] && \
           printf '%s  %s\n' "$sdk_sha256" "$cached_archive" | sha256sum -c - >/dev/null 2>&1; then
            archive="$cached_archive"
            echo "SDK archive cache: reusing $archive"
        else
            archive="$work_dir/$sdk_file"
            curl -4 -fL --connect-timeout 15 --max-time 1800 --retry 5 --retry-delay 3 \
                "$sdk_url" -o "$archive"
            printf '%s  %s\n' "$sdk_sha256" "$archive" | sha256sum -c -
            mv "$archive" "$cached_archive"
            archive="$cached_archive"
        fi

        cache_extract_dir="$cache_release_dir/.extract.$$"
        rm -rf "$cache_extract_dir"
        mkdir -p "$cache_extract_dir"
        tar -xf "$archive" -C "$cache_extract_dir"

        extracted_sdk_dir=$(find "$cache_extract_dir" -mindepth 1 -maxdepth 1 \
            -type d -name 'openwrt-sdk-*' | head -n 1)
        [ -n "$extracted_sdk_dir" ] || {
            echo "Unable to locate extracted SDK" >&2
            exit 1
        }

        rm -rf "$cached_sdk_dir"
        mv "$extracted_sdk_dir" "$cached_sdk_dir"
        printf '%s\n' "$sdk_sha256" > "$cache_marker"
        sdk_dir="$cached_sdk_dir"
        rm -rf "$cache_extract_dir"
        cache_extract_dir=
        echo "SDK cache: initialized $sdk_dir"
    fi
else
    curl -4 -fL --connect-timeout 15 --max-time 1800 --retry 5 --retry-delay 3 \
        "$sdk_url" -o "$archive"
    printf '%s  %s\n' "$sdk_sha256" "$archive" | sha256sum -c -
    tar -xf "$archive" -C "$work_dir"

    sdk_dir=$(find "$work_dir" -mindepth 1 -maxdepth 1 -type d -name 'openwrt-sdk-*' | head -n 1)
    [ -n "$sdk_dir" ] || {
        echo "Unable to locate extracted SDK" >&2
        exit 1
    }
fi

feed_config="src-link egress_manager_local $project_dir/openwrt-packages"
grep -Fqx "$feed_config" "$sdk_dir/feeds.conf.default" || \
    printf '\n%s\n' "$feed_config" >> "$sdk_dir/feeds.conf.default"

(
    cd "$sdk_dir"
    if [ "$sdk_cache_reused" -eq 1 ]; then
        # The release-pinned base feed is a detached tag checkout. It is
        # immutable and already indexed in the cached SDK; updating it again
        # makes scripts/feeds attempt an invalid git pull from detached HEAD.
        ./scripts/feeds update packages luci egress_manager_local
    else
        ./scripts/feeds update base packages luci egress_manager_local
    fi
    rm -rf feeds/luci/applications/luci-app-egress-manager
    cp -R "$project_dir/openwrt-luci/applications/luci-app-egress-manager" \
        feeds/luci/applications/luci-app-egress-manager
    ./scripts/feeds update luci
    ./scripts/feeds install -f egress-manager luci-app-egress-manager

    minimal_config="$work_dir/openwrt-$release-minimal.config"
    {
        echo 'CONFIG_HAVE_DOT_CONFIG=y'
        echo 'CONFIG_TARGET_x86=y'
        echo 'CONFIG_TARGET_x86_64=y'
        echo 'CONFIG_TARGET_x86_64_DEVICE_generic=y'
        echo '# CONFIG_ALL is not set'
        echo '# CONFIG_ALL_KMODS is not set'
        echo '# CONFIG_ALL_NONSHARED is not set'
        echo '# CONFIG_BUILDBOT is not set'
        echo '# CONFIG_TARGET_MULTI_PROFILE is not set'
        echo '# CONFIG_TARGET_PER_DEVICE_ROOTFS is not set'
        echo 'CONFIG_PACKAGE_egress-manager=m'
        echo 'CONFIG_PACKAGE_luci-app-egress-manager=m'
    } > "$minimal_config"

    # Generate a true miniconfig instead of expanding the SDK's buildbot
    # defaults. KCONFIG_ALLCONFIG preserves only the target and packages above;
    # Kconfig then selects their actual dependencies.
    cp "$minimal_config" .config
    make prepare-tmpinfo scripts/config/conf
    KCONFIG_ALLCONFIG="$minimal_config" ./scripts/config/conf --allnoconfig Config.in

    make -C feeds/egress_manager_local/net/egress-manager TOPDIR="$sdk_dir" clean
    if ! make -C feeds/egress_manager_local/net/egress-manager TOPDIR="$sdk_dir" V=s compile \
        >"$artifact_dir/egress-manager-build.log" 2>&1; then
        tail -n 200 "$artifact_dir/egress-manager-build.log" >&2
        exit 1
    fi
    cat "$artifact_dir/egress-manager-build.log"

    make -C feeds/luci/applications/luci-app-egress-manager TOPDIR="$sdk_dir" clean
    if ! make -C feeds/luci/applications/luci-app-egress-manager TOPDIR="$sdk_dir" V=s compile \
        >"$artifact_dir/luci-app-egress-manager-build.log" 2>&1; then
        tail -n 200 "$artifact_dir/luci-app-egress-manager-build.log" >&2
        exit 1
    fi
    cat "$artifact_dir/luci-app-egress-manager-build.log"
)

backend_artifact=$(find "$sdk_dir/bin" -type f -name "egress-manager*.$extension" ! -name '*-dbg*' | head -n 1)
luci_artifact=$(find "$sdk_dir/bin" -type f -name "luci-app-egress-manager*.$extension" ! -name '*-dbg*' | head -n 1)

if [ -z "$backend_artifact" ] || [ -z "$luci_artifact" ]; then
    echo "Expected package artifacts were not produced" >&2
    exit 1
fi

cp "$backend_artifact" "$luci_artifact" "$artifact_dir/"
(
    cd "$artifact_dir"
    sha256sum ./*."$extension" | sed 's#  \./#  #' | tee SHA256SUMS
)
