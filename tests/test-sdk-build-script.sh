#!/bin/bash
# Dry-run contract for reproducible OpenWrt SDK builds.

set -eu

SCRIPT="${OPENWRT_SDK_BUILD_SCRIPT:-scripts/build-openwrt-packages.sh}"

[ -x "$SCRIPT" ] || {
    echo "FAIL: SDK build script is missing or not executable: $SCRIPT" >&2
    exit 1
}

for release in 25.12.5 24.10.8; do
    OUTPUT=$("$SCRIPT" --dry-run "$release")
    printf '%s\n' "$OUTPUT" | grep -q "Release: $release"
    printf '%s\n' "$OUTPUT" | grep -q 'Target: x86/64'
    printf '%s\n' "$OUTPUT" | grep -q 'Package: egress-manager'
    printf '%s\n' "$OUTPUT" | grep -q 'Package: luci-app-egress-manager'

    case "$release" in
        25.12.5) printf '%s\n' "$OUTPUT" | grep -q 'Artifact extension: apk' ;;
        24.10.8) printf '%s\n' "$OUTPUT" | grep -q 'Artifact extension: ipk' ;;
    esac
done

if grep -E 'make package/.*/compile.*\|[[:space:]]*tee' "$SCRIPT" >/dev/null; then
    echo "FAIL: SDK build failures can be hidden by a tee pipeline" >&2
    exit 1
fi

if grep -F './scripts/feeds update -a' "$SCRIPT" >/dev/null; then
    echo "FAIL: SDK build updates unrelated feeds" >&2
    exit 1
fi

LINK_LINE=$(grep -n 'feeds/luci/applications/luci-app-egress-manager' "$SCRIPT" | head -n 1 | cut -d: -f1)
REINDEX_LINE=$(grep -n './scripts/feeds update luci' "$SCRIPT" | tail -n 1 | cut -d: -f1)
[ -n "$LINK_LINE" ] && [ -n "$REINDEX_LINE" ] && [ "$REINDEX_LINE" -gt "$LINK_LINE" ] || {
    echo "FAIL: local LuCI package is not indexed after it is linked" >&2
    exit 1
}

grep -F "# CONFIG_ALL is not set" "$SCRIPT" >/dev/null && \
grep -F "# CONFIG_ALL_KMODS is not set" "$SCRIPT" >/dev/null && \
grep -F "# CONFIG_ALL_NONSHARED is not set" "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK default build-all flags are not disabled" >&2
    exit 1
}

grep -F "# CONFIG_BUILDBOT is not set" "$SCRIPT" >/dev/null && \
grep -F "# CONFIG_TARGET_MULTI_PROFILE is not set" "$SCRIPT" >/dev/null && \
grep -F "# CONFIG_TARGET_PER_DEVICE_ROOTFS is not set" "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK buildbot and multi-profile defaults are not disabled" >&2
    exit 1
}

[ "$(grep -c -- '--allnoconfig Config.in' "$SCRIPT")" -eq 1 ] || {
    echo "FAIL: SDK config should be generated once with Kconfig allnoconfig" >&2
    exit 1
}

grep -F 'KCONFIG_ALLCONFIG="$minimal_config" ./scripts/config/conf --allnoconfig Config.in' "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK miniconfig is not passed through KCONFIG_ALLCONFIG" >&2
    exit 1
}

SEED_LINE=$(grep -n 'cp "$minimal_config" .config' "$SCRIPT" | cut -d: -f1)
PREP_LINE=$(grep -n 'make prepare-tmpinfo scripts/config/conf' "$SCRIPT" | cut -d: -f1)
ALLNO_LINE=$(grep -n 'KCONFIG_ALLCONFIG="$minimal_config" ./scripts/config/conf --allnoconfig Config.in' "$SCRIPT" | cut -d: -f1)
[ -n "$SEED_LINE" ] && [ -n "$ALLNO_LINE" ] && [ "$SEED_LINE" -lt "$ALLNO_LINE" ] || {
    echo "FAIL: OpenWrt top-level config is not seeded before allnoconfig" >&2
    exit 1
}
[ -n "$PREP_LINE" ] && [ "$PREP_LINE" -lt "$ALLNO_LINE" ] || {
    echo "FAIL: OpenWrt metadata and Kconfig tool are not prepared before allnoconfig" >&2
    exit 1
}

if grep -F 'make defconfig' "$SCRIPT" >/dev/null; then
    echo "FAIL: SDK script must not expand package defaults with defconfig" >&2
    exit 1
fi

grep -F 'CONFIG_TARGET_x86=y' "$SCRIPT" >/dev/null && \
grep -F 'CONFIG_TARGET_x86_64=y' "$SCRIPT" >/dev/null && \
grep -F 'CONFIG_TARGET_x86_64_DEVICE_generic=y' "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK miniconfig does not pin the x86/64 generic target" >&2
    exit 1
}

grep -F 'CONFIG_HAVE_DOT_CONFIG=y' "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK miniconfig is missing the OpenWrt non-interactive marker" >&2
    exit 1
}

grep -F 'make -C feeds/egress_manager_local/net/egress-manager TOPDIR="$sdk_dir" V=s compile' "$SCRIPT" >/dev/null && \
grep -F 'make -C feeds/luci/applications/luci-app-egress-manager TOPDIR="$sdk_dir" V=s compile' "$SCRIPT" >/dev/null || {
    echo "FAIL: file-only packages are not built through their direct OpenWrt package targets" >&2
    exit 1
}

if grep -F 'make package/egress-manager/compile' "$SCRIPT" >/dev/null || \
   grep -F 'make package/luci-app-egress-manager/compile' "$SCRIPT" >/dev/null; then
    echo "FAIL: SDK build traverses the full preselected package dependency graph" >&2
    exit 1
fi

grep -F 'CONFIG_PACKAGE_egress-manager=m' "$SCRIPT" >/dev/null && \
grep -F 'CONFIG_PACKAGE_luci-app-egress-manager=m' "$SCRIPT" >/dev/null || {
    echo "FAIL: minimal SDK config does not explicitly select both packages" >&2
    exit 1
}

if grep -F 'ln -s "$project_dir/openwrt-luci' "$SCRIPT" >/dev/null; then
    echo "FAIL: symlinked LuCI package resolves ../../luci.mk outside the feed" >&2
    exit 1
fi

grep -F 'cd "$artifact_dir"' "$SCRIPT" >/dev/null && \
grep -F 'sha256sum ./*."$extension"' "$SCRIPT" >/dev/null && \
grep -F "sed 's#  \\./#  #' | tee SHA256SUMS" "$SCRIPT" >/dev/null || {
    echo "FAIL: SDK checksums are not generated with portable artifact basenames" >&2
    exit 1
}

set +e
"$SCRIPT" --dry-run 23.05.0 >/dev/null 2>&1
RC=$?
set -e
[ "$RC" -eq 64 ] || {
    echo "FAIL: unsupported release returned $RC instead of 64" >&2
    exit 1
}

echo "PASS: SDK build plans cover APK and OPKG releases"
