#!/bin/bash
# Behavioral contract for preparing upstream package workspaces.

set -u

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "upstream workspace preparation"

SCRIPT="${EGRESS_MANAGER_UPSTREAM_PREPARE_SCRIPT:-scripts/prepare-upstream-submissions.sh}"
PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
BACKEND_SOURCE="$PROJECT_DIR/openwrt-packages/net/egress-manager"
LUCI_SOURCE="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager"
TEMP_DIR=$(mktemp -d)
PACKAGES_REPO="$TEMP_DIR/packages"
LUCI_REPO="$TEMP_DIR/luci"

cleanup_upstream_preparation_test() {
    rm -rf "$TEMP_DIR"
}
trap cleanup_upstream_preparation_test EXIT HUP INT TERM

mkdir -p "$PACKAGES_REPO/net" "$LUCI_REPO/applications"
printf '# packages fixture\n' > "$PACKAGES_REPO/CONTRIBUTING.md"
printf '# luci fixture\n' > "$LUCI_REPO/luci.mk"

assert_file_exists "upstream preparation script exists" "$SCRIPT"

if [ -x "$SCRIPT" ]; then
    assert_success "upstream preparation copies both packages" \
        "$SCRIPT" "$PACKAGES_REPO" "$LUCI_REPO"
    assert_success "prepared backend matches canonical source" \
        diff -r "$BACKEND_SOURCE" "$PACKAGES_REPO/net/egress-manager"
    assert_success "prepared LuCI app matches canonical source" \
        diff -r "$LUCI_SOURCE" "$LUCI_REPO/applications/luci-app-egress-manager"
    assert_failure "upstream preparation refuses to overwrite prepared trees" \
        "$SCRIPT" "$PACKAGES_REPO" "$LUCI_REPO"
else
    fail "upstream preparation script is executable" "missing executable: $SCRIPT"
fi

[ "$TESTS_FAILED" -eq 0 ]
