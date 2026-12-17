#!/bin/bash
# test-luci-logs-ui.sh - Logs page rendering and in-place refresh contracts

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "LuCI Logs UI"

UI_FILE="${EGRESS_MANAGER_LUCI_LOGS_JS:-openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/logs.js}"
[ -f "$UI_FILE" ] || UI_FILE="/www/luci-static/resources/view/egress-manager/logs.js"

assert_file_contains "Logs use the RPC endpoint" "$UI_FILE" "method: 'logs'"
assert_file_contains "Logs RPC keeps its full object" "$UI_FILE" \
    "expect: { '': { logs: '', error: '' } }"
assert_file_contains "empty Logs have an explicit message" "$UI_FILE" "No Egress Manager log entries found"
assert_file_contains "Logs display RPC failures" "$UI_FILE" "data.error"
assert_file_contains "Logs notify on RPC failures" "$UI_FILE" "Unable to read logs: %s"
assert_file_contains "Logs retain the textarea node" "$UI_FILE" "this.logNode = E('textarea'"
assert_file_contains "Refresh updates textarea value in place" "$UI_FILE" "self.logNode.value = formatLogData(data);"
assert_file_not_contains "Logs refresh does not construct an unused view" "$UI_FILE" "return self.render(data);"
assert_file_not_contains "Logs do not mention WireGuard" "$UI_FILE" "WireGuard"
assert_file_not_contains "Logs do not mention VPN" "$UI_FILE" "V""PN"
