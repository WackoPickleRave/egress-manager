#!/bin/bash
# Behavioral contract for the LuCI POT generator wrapper.

set -u

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "LuCI POT generator"

SOURCE_SCRIPT="${EGRESS_MANAGER_POT_GENERATOR_SCRIPT:-scripts/generate-egress-manager-pot.sh}"
PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
TEMP_DIR=$(mktemp -d)
TEMP_PROJECT="$TEMP_DIR/project"
FAKE_LUCI="$TEMP_DIR/luci"
TEMP_PACKAGE="$TEMP_PROJECT/openwrt-luci/applications/luci-app-egress-manager"
EXPECTED='msgid "official scanner output"'

cleanup_pot_generator_test() {
    rm -rf "$TEMP_DIR"
}
trap cleanup_pot_generator_test EXIT HUP INT TERM

mkdir -p "$TEMP_PROJECT/scripts" "$TEMP_PROJECT/openwrt-luci/applications" "$FAKE_LUCI/build"
cp "$SOURCE_SCRIPT" "$TEMP_PROJECT/scripts/generate-egress-manager-pot.sh"
cp -R "$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager" \
    "$TEMP_PROJECT/openwrt-luci/applications/"

printf '%s\n' \
    '#!/bin/sh' \
    '[ "$1" = "applications/luci-app-egress-manager" ] || exit 1' \
    'printf '\''msgid "official scanner output"\\n'\''' \
    > "$FAKE_LUCI/build/i18n-scan.pl"
chmod +x "$FAKE_LUCI/build/i18n-scan.pl" "$TEMP_PROJECT/scripts/generate-egress-manager-pot.sh"

assert_success "POT generator accepts an upstream LuCI checkout" \
    "$TEMP_PROJECT/scripts/generate-egress-manager-pot.sh" "$FAKE_LUCI"
assert_file_contains "POT generator uses the official LuCI scanner" \
    "$TEMP_PACKAGE/po/templates/egress-manager.pot" "$EXPECTED"

[ "$TESTS_FAILED" -eq 0 ]
