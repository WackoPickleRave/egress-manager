#!/bin/bash
# Source-refresh scheduler contracts; update behavior has an isolated suite.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "source refresh scheduler contracts"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
CRON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/cron.sh"
DEFAULTS="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/uci-defaults/50-egress-manager"
[ -f "$CRON_SH" ] || CRON_SH="/usr/lib/egress-manager/cron.sh"
[ -f "$DEFAULTS" ] || DEFAULTS="/etc/uci-defaults/50-egress-manager"

assert_file_exists "source scheduler exists" "$CRON_SH"
assert_file_contains "scheduler respects service enablement" "$CRON_SH" \
    'uci_get_global "enabled"'
assert_file_contains "scheduler respects automatic updates" "$CRON_SH" \
    'uci_get_global "auto_update"'
assert_file_contains "scheduler refreshes eligible Lists for the current scope" "$CRON_SH" \
    '"$UPDATE_SH" "$SCOPE"'
assert_file_contains "off-hour runs only re-resolve domain Lists" "$CRON_SH" \
    'SCOPE=domains'
assert_file_contains "scheduler reconciles only changed materialization" "$CRON_SH" \
    '*changed=1*) "$APPLY_SH"'
assert_file_contains "scheduled invocation reads current update hour" "$CRON_SH" \
    'uci_get_global "update_hour"'
assert_file_contains "crontab invokes an hourly schedule check" "$DEFAULTS" \
    '0 * * * * /usr/lib/egress-manager/cron.sh scheduled'
