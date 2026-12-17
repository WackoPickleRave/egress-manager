#!/bin/bash
TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"
suite_start "LuCI Egresses UI"
PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
UI="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/egresses.js"
MENU="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/root/usr/share/luci/menu.d/luci-app-egress-manager.json"
assert_file_exists "Egresses view exists" "$UI"
if [ -f "$UI" ]; then
    assert_file_contains "Egresses use staged form map" "$UI" "new form.Map('egress-manager'"
    assert_file_contains "Egresses edit named sections" "$UI" "form.GridSection, 'egress'"
    assert_file_contains "Egress additions skip a separate technical name" "$UI" \
        's.anonymous = true;'
    assert_file_not_contains "Egress additions do not request a technical name" "$UI" \
        's.anonymous = false;'
    assert_file_contains "Egress additions allocate a stable named section" "$UI" \
        "allocateSectionId('egress_')"
    assert_file_contains "Egress technical ids avoid every existing section" "$UI" \
        "uci.sections('egress-manager').forEach"
    assert_file_contains "Egress additions pass the generated name to LuCI" "$UI" \
        'inheritedAdd.call(this, ev, generatedSectionId)'
    assert_file_contains "Egress name is the first explicit table column" "$UI" \
        "var name = s.option(form.Value, 'name'"
    assert_file_contains "Egress network is the second explicit table column" "$UI" \
        "var network = s.option(form.ListValue, 'network'"
    assert_file_not_contains "Egress network is visible in the table" "$UI" \
        'network.modalonly = true;'
    assert_file_contains "current Egress network is retained" "$UI" 'uci.get('
    assert_file_contains "Egresses expose Enabled" "$UI" "form.Flag, 'enabled'"
    assert_file_contains "Egresses expose external interface ownership" "$UI" \
        "form.Flag, 'externally_managed'"
    assert_file_contains "external interface ownership defaults to safe mode" "$UI" \
        "o.default = '1'"
    assert_file_contains "external interface ownership explains its behavior" "$UI" \
        'Never bring it up or down.'
    assert_file_not_contains "automatic symmetric replies have no Egress checkbox" "$UI" \
        "'source_reply_routing'"
    assert_file_not_contains "rejected source-address label is removed" "$UI" \
        'Source-Address Reply Routing'
    assert_file_contains "Egresses expose Check Command" "$UI" "'check_cmd'"
    assert_file_contains "Egresses expose Connect Delay" "$UI" "'connect_delay'"
    assert_file_contains "default Check Command uses the Egress gateway" "$UI" \
        'ping -I {device} -c 1 -W 2 {gateway}'
    assert_file_contains "Egresses show runtime status" "$UI" "'status'"
    assert_file_contains "Egresses show last check" "$UI" 'Last Check'
    assert_file_contains "Egresses show runtime errors" "$UI" 'Error'
    assert_file_contains "Egress runtime RPC keeps its full object" "$UI" \
        "expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }"
    assert_file_contains "used Egresses cannot be deleted" "$UI" \
        'Remove this Egress from every Group before deleting it.'
fi
assert_file_contains "Egresses menu route exists" "$MENU" \
    'admin/services/egress-manager/egresses'
[ "$TESTS_FAILED" -eq 0 ]
