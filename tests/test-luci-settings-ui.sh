#!/bin/bash
# test-luci-settings-ui.sh - Static contract tests for the LuCI settings view

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "LuCI settings UI"

UI_FILE="${EGRESS_MANAGER_LUCI_SETTINGS_JS:-openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/settings.js}"
[ -f "$UI_FILE" ] || UI_FILE="/www/luci-static/resources/view/egress-manager/settings.js"

assert_file_contains "settings UI uses MultiValue for ingress interfaces" "$UI_FILE" "s.option(form.MultiValue, 'ingress_interface'"
assert_file_contains "settings UI fetches interface choices via rpc" "$UI_FILE" "method: 'get_interfaces'"
assert_file_contains "settings UI accepts direct RPC interface arrays" "$UI_FILE" "normalizeRpcList(data && data[0])"
assert_file_contains "settings UI retains configured ingress interfaces" "$UI_FILE" \
    "uci.get('egress-manager', 'global', 'ingress_interface')"
assert_file_contains "settings UI retains the configured WAN reply device" "$UI_FILE" \
    "uci.get('egress-manager', 'global', 'wan_reply_device')"
assert_file_contains "settings UI disables custom interface entry" "$UI_FILE" "o.create = false;"
assert_file_contains "settings UI labels ingress interfaces" "$UI_FILE" "Ingress Interfaces"
assert_file_contains "settings UI selects the default Group" "$UI_FILE" "form.ListValue, 'default_group'"
assert_file_contains "settings UI uses staged Group choices" "$UI_FILE" "stagedChoices('group')"
assert_file_not_contains "settings UI does not load firewall zones" "$UI_FILE" "uci.load('firewall')"
assert_file_not_contains "settings UI removes automatic WAN reply zones" "$UI_FILE" "wan_reply_zone"
assert_file_contains "settings UI selects a WAN reply output device" "$UI_FILE" "form.ListValue, 'wan_reply_device'"
assert_file_contains "settings UI accepts a manual WAN reply table" "$UI_FILE" "form.Value, 'wan_reply_table'"
assert_file_not_contains "settings UI derives the WAN reply source" "$UI_FILE" "form.Value, 'wan_reply_ip'"
assert_file_not_contains "settings UI derives the WAN reply priority" "$UI_FILE" "form.Value, 'wan_reply_rule_priority'"
assert_file_contains "settings UI exposes automatic List updates" "$UI_FILE" "form.Flag, 'auto_update'"
assert_file_contains "settings UI exposes update schedule" "$UI_FILE" "form.Value, 'update_hour'"
assert_file_contains "settings UI exposes health interval" "$UI_FILE" "form.Value, 'health_interval'"
assert_file_contains "settings UI exposes default connect delay" "$UI_FILE" "form.Value, 'connect_delay'"
assert_file_contains "settings UI exposes mark base" "$UI_FILE" "form.Value, 'mark_base'"
assert_file_contains "settings UI defaults to the low-collision mark range" "$UI_FILE" \
    "o.default = '0x10000000'"
assert_file_contains "settings UI exposes routing table base" "$UI_FILE" "form.Value, 'rt_table_base'"
assert_file_contains "settings UI defaults to the low-collision routing-table range" "$UI_FILE" \
    "o.default = '40000'"
assert_file_contains "settings UI exposes rule priority base" "$UI_FILE" "form.Value, 'mark_rule_priority_base'"
assert_file_contains "settings UI defaults to the low-collision rule-priority range" "$UI_FILE" \
    "o.default = '20000'"
assert_file_contains "settings UI exposes nftables table" "$UI_FILE" "form.Value, 'nft_table'"
assert_file_not_contains "settings UI drops the unused log level" "$UI_FILE" "'log_level'"
assert_file_not_contains "settings UI has no WAN reply toggle" "$UI_FILE" \
    "'wan_reply_routing'"
assert_file_not_contains "settings UI has no WAN reply Egress selector" "$UI_FILE" \
    "'wan_reply_egress'"
assert_file_not_contains "settings UI removes the health enable checkbox" "$UI_FILE" "wan_health_enabled"
assert_file_not_contains "settings UI removes the old WAN grid" "$UI_FILE" "form.GridSection, 'wan'"
assert_file_not_contains "settings UI removes old incoming interface option" "$UI_FILE" "'incoming_interface'"
assert_file_not_contains "settings UI does not mention Client Interfaces" "$UI_FILE" "Client Interfaces"
assert_file_not_contains "settings UI does not mention WireGuard" "$UI_FILE" "WireGuard"
assert_file_not_contains "settings UI does not mention VPN" "$UI_FILE" "V""PN"
