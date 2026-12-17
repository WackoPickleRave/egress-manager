#!/bin/bash
# Main test runner for the split egress-manager and luci-app-egress-manager packages.

echo "╔══════════════════════════════════════════════════════════╗"
echo "║       OpenWrt Egress Manager - Test Suite                ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo
echo "Date:       $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo "User:       $(id -un) (uid=$(id -u))"
echo "Kernel:     $(uname -srm)"
echo "Working dir: $(pwd)"
echo

# Do not use set -e: assertion helpers intentionally execute failing commands.
export PATH="/usr/lib/egress-manager/mocks:$PATH"
. /usr/lib/egress-manager/common.sh
. /usr/lib/egress-manager/tests/lib/test-framework.sh

mkdir -p /etc/egress-manager/lists /etc/config /etc/iproute2 /var/log /var/lock

TOTAL_SUITES=42
SUITE_INDEX=0

announce() {
    SUITE_INDEX=$((SUITE_INDEX + 1))
    echo
    echo "$SUITE_INDEX/$TOTAL_SUITES $1"
}

announce "Running backend package contract..."
. /usr/lib/egress-manager/tests/test-backend-package.sh

announce "Running OpenWrt feed CI contract..."
. /usr/lib/egress-manager/tests/test-feed-ci.sh

announce "Running LuCI package contract..."
. /usr/lib/egress-manager/tests/test-luci-package.sh

announce "Running license and i18n contract..."
. /usr/lib/egress-manager/tests/test-i18n.sh

announce "Running LuCI POT generator contract..."
EGRESS_MANAGER_POT_GENERATOR_SCRIPT=/src/scripts/generate-egress-manager-pot.sh \
    EGRESS_MANAGER_PROJECT_DIR=/src \
    . /usr/lib/egress-manager/tests/test-pot-generator.sh

announce "Running static checks..."
. /usr/lib/egress-manager/tests/test-static-checks.sh

announce "Running SDK build script contract..."
if OPENWRT_SDK_BUILD_SCRIPT=/src/scripts/build-openwrt-packages.sh \
    /usr/lib/egress-manager/tests/test-sdk-build-script.sh; then
    pass "SDK build plans cover APK and OPKG releases"
else
    fail "SDK build plans cover APK and OPKG releases"
fi

announce "Running cached Docker SDK build wrapper contract..."
if OPENWRT_DOCKER_BUILD_SCRIPT=/src/scripts/build-openwrt-docker.sh \
    OPENWRT_DOCKER_PROJECT_DIR=/src \
    /usr/lib/egress-manager/tests/test-openwrt-docker-build.sh; then
    pass "Docker SDK wrapper preserves image and per-release build caches"
else
    fail "Docker SDK wrapper preserves image and per-release build caches"
fi

announce "Running QEMU smoke script contract..."
if OPENWRT_QEMU_SMOKE_SCRIPT=/src/scripts/qemu-smoke-openwrt.sh \
    /usr/lib/egress-manager/tests/test-qemu-smoke-script.sh; then
    pass "QEMU smoke plan is pinned and non-destructive"
else
    fail "QEMU smoke plan is pinned and non-destructive"
fi

announce "Running upstream workspace preparation contract..."
EGRESS_MANAGER_UPSTREAM_PREPARE_SCRIPT=/src/scripts/prepare-upstream-submissions.sh \
    EGRESS_MANAGER_PROJECT_DIR=/src \
    . /usr/lib/egress-manager/tests/test-upstream-preparation.sh

announce "Running CIDR validation tests..."
. /usr/lib/egress-manager/tests/test-cidr.sh

announce "Running List source parser tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-sources.sh

announce "Running domain resolver tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-domain-resolve.sh

announce "Running atomic List update tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-update-list.sh

announce "Running List update schedule tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-update-schedule.sh

announce "Running routing helper tests..."
. /usr/lib/egress-manager/tests/test-routing-detect.sh

announce "Running validate.sh tests..."
. /usr/lib/egress-manager/tests/test-validate.sh

announce "Running fetch.sh tests..."
. /usr/lib/egress-manager/tests/test-fetch.sh

announce "Running error handling tests..."
. /usr/lib/egress-manager/tests/test-error-handling.sh

announce "Running Egress group model tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-model.sh

announce "Running schema migration tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-migration.sh

announce "Running state file tests..."
. /usr/lib/egress-manager/tests/test-state.sh

announce "Running apply.sh end-to-end tests..."
. /usr/lib/egress-manager/tests/test-apply.sh

announce "Running apply transaction tests..."
. /usr/lib/egress-manager/tests/test-apply-transaction.sh

announce "Running cleanup.sh end-to-end tests..."
. /usr/lib/egress-manager/tests/test-cleanup.sh

announce "Running cleanup transaction tests..."
. /usr/lib/egress-manager/tests/test-cleanup-transaction.sh

announce "Running cron.sh tests..."
. /usr/lib/egress-manager/tests/test-cron.sh

announce "Running rpcd ucode tests..."
. /usr/lib/egress-manager/tests/test-rpcd.sh

announce "Running rpcd runtime contract tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-rpcd-runtime.sh

announce "Running WAN health tests..."
. /usr/lib/egress-manager/tests/test-wan-health.sh

announce "Running shared Egress Group health tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-group-health.sh

announce "Running multi-Group routing tests..."
EGRESS_MANAGER_PROJECT_DIR=/src \
    TEST_LIB=/usr/lib/egress-manager/tests/lib/test-framework.sh \
    . /usr/lib/egress-manager/tests/test-group-routing.sh

announce "Running immutable routing profile tests..."
if EGRESS_MANAGER_PROJECT_DIR=/src python3 /usr/lib/egress-manager/tests/test-routing-profiles.py; then
    pass "routing profiles preserve routes, marks, connections, and rollback"
else
    fail "routing profiles preserve routes, marks, connections, and rollback"
fi

announce "Running LuCI lists UI tests..."
. /usr/lib/egress-manager/tests/test-luci-lists-ui.sh

announce "Running LuCI List save-flow tests..."
. /usr/lib/egress-manager/tests/test-luci-list-save-flow.sh

announce "Running LuCI Egresses UI tests..."
. /usr/lib/egress-manager/tests/test-luci-egresses-ui.sh

announce "Running LuCI Groups UI tests..."
. /usr/lib/egress-manager/tests/test-luci-groups-ui.sh

announce "Running LuCI settings UI tests..."
. /usr/lib/egress-manager/tests/test-luci-settings-ui.sh

announce "Running LuCI overview UI tests..."
. /usr/lib/egress-manager/tests/test-luci-overview-ui.sh

announce "Running LuCI Logs UI tests..."
. /usr/lib/egress-manager/tests/test-luci-logs-ui.sh

announce "Running OpenWrt opkg installer tests..."
if OPKG_INSTALL_SCRIPT=/usr/local/bin/openwrt-opkg-install.sh \
    /usr/lib/egress-manager/tests/test-openwrt-opkg-install.sh; then
    pass "OpenWrt opkg installer retries over IPv4"
else
    fail "OpenWrt opkg installer retries over IPv4"
fi

announce "Running OpenWrt apk installer tests..."
if OPENWRT_APK_INSTALL_SCRIPT=/usr/local/bin/openwrt-apk-install.sh \
    /usr/lib/egress-manager/tests/test-openwrt-apk-install.sh; then
    pass "OpenWrt apk installer retries without downloader rewrites"
else
    fail "OpenWrt apk installer retries without downloader rewrites"
fi

print_summary
RC=$?

echo
echo "════════════════════════════════════════════════════════════"
if [ "$RC" -eq 0 ]; then
    echo "  ✅ ALL TESTS PASSED"
else
    echo "  ❌ SOME TESTS FAILED"
fi
echo "════════════════════════════════════════════════════════════"

exit "$RC"
