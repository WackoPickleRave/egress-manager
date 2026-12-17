#!/bin/bash
# test-luci-overview-ui.sh - Static contract tests for the LuCI overview view

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "LuCI overview UI"

UI_FILE="${EGRESS_MANAGER_LUCI_OVERVIEW_JS:-openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/overview.js}"
[ -f "$UI_FILE" ] || UI_FILE="/www/luci-static/resources/view/egress-manager/overview.js"

assert_file_contains "overview UI reads v2 runtime" "$UI_FILE" "method: 'runtime'"
assert_file_contains "overview runtime RPC keeps its full object" "$UI_FILE" \
    "expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }"
assert_file_contains "overview UI reads List status" "$UI_FILE" "method: 'list_status'"
assert_file_contains "overview UI identifies configured default Group" "$UI_FILE" "'default_group'"
assert_file_contains "overview UI shows the default Group human-readable name" "$UI_FILE" \
    "configLabel('group', defaultGroupId)"
assert_file_contains "overview UI shows active and total Groups" "$UI_FILE" "Active / Total Groups"
assert_file_contains "overview UI shows online and total Egresses" "$UI_FILE" "Online / Total Egresses"
assert_file_contains "overview UI shows active Lists" "$UI_FILE" "Active Lists"
assert_file_contains "overview UI shows materialized addresses" "$UI_FILE" "Materialized Addresses"
assert_file_contains "overview UI shows default Group status" "$UI_FILE" "Default Group Status"
assert_file_contains "overview UI shows default Group active Egress" "$UI_FILE" "Default Group Active Egress"
assert_file_contains "overview UI shows the default Group active Egress human-readable name" "$UI_FILE" \
    "configLabel('egress', defaultState.egress)"
assert_file_contains "overview UI shows default Group device" "$UI_FILE" "Default Group Device"
assert_file_contains "overview UI shows runtime errors" "$UI_FILE" "Current Errors"
assert_file_contains "overview UI shows last apply" "$UI_FILE" "Last Apply"
assert_file_contains "overview UI checks apply return code" "$UI_FILE" "result.rc !== 0"
assert_file_not_contains "overview UI removes legacy egress health object" "$UI_FILE" "egress_health"
assert_file_not_contains "overview UI removes legacy WAN state" "$UI_FILE" "state.wan"
assert_file_not_contains "overview UI does not mention WireGuard" "$UI_FILE" "WireGuard"
assert_file_not_contains "overview UI does not use tunnel-specific terminology" "$UI_FILE" "V""PN"
