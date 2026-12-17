#!/bin/bash
# test-luci-lists-ui.sh - Static contracts for the LuCI Lists view

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "LuCI Lists UI"

UI_FILE="${EGRESS_MANAGER_LUCI_LISTS_JS:-openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/lists.js}"
[ -f "$UI_FILE" ] || UI_FILE="/www/luci-static/resources/view/egress-manager/lists.js"

assert_file_contains "Lists use the staged LuCI form model" "$UI_FILE" "new form.Map('egress-manager'"
assert_file_contains "Lists edit named sections" "$UI_FILE" "form.GridSection, 'list'"
assert_file_contains "List additions skip a separate technical name" "$UI_FILE" \
    's.anonymous = true;'
assert_file_not_contains "List additions do not request a technical name" "$UI_FILE" \
    's.anonymous = false;'
assert_file_contains "List additions allocate a stable named section" "$UI_FILE" \
    "allocateSectionId('list_')"
assert_file_contains "List technical ids avoid every existing section" "$UI_FILE" \
    "uci.sections('egress-manager').forEach"
assert_file_contains "List additions pass the generated name to LuCI" "$UI_FILE" \
    'inheritedAdd.call(this, ev, generatedSectionId)'
assert_file_contains "List source type is explicit" "$UI_FILE" "form.ListValue, 'source_type'"
assert_file_contains "Lists support inline sources" "$UI_FILE" "o.value('inline'"
assert_file_contains "Lists support local sources" "$UI_FILE" "o.value('local'"
assert_file_contains "Lists support remote sources" "$UI_FILE" "o.value('remote'"
assert_file_contains "List content type is selectable" "$UI_FILE" "form.ListValue, 'content_type'"
assert_file_contains "Lists support IP and CIDR content" "$UI_FILE" "o.value('ip'"
assert_file_contains "Lists support domain content" "$UI_FILE" "o.value('domain'"
assert_file_contains "Lists reference Groups" "$UI_FILE" "form.ListValue, 'group'"
assert_file_contains "Lists keep the current staged Group choice" "$UI_FILE" "stagedChoices('group')"
assert_file_contains "Lists expose failover to the default Group" "$UI_FILE" "form.Flag, 'fallback_default'"
assert_file_contains "default Group fallback is enabled by default" "$UI_FILE" "o.default = '1';"
assert_file_contains "Lists expose Enabled independently" "$UI_FILE" "form.Flag, 'enabled'"
assert_file_contains "Lists show Last Update" "$UI_FILE" "_('Last Update')"
assert_file_contains "Lists show per-domain errors" "$UI_FILE" "domain_errors"
assert_file_contains "failed updates still refresh exact runtime errors" "$UI_FILE" \
    'refreshRuntimeStatus(view, statuses, sectionId)'
assert_file_contains "inline content is stored in the source directory" "$UI_FILE" "/etc/egress-manager/sources/"
assert_file_contains "inline content uses a form write hook" "$UI_FILE" "return fs.write(sourcePath(sectionId), value);"
assert_file_contains "Lists can be refreshed explicitly" "$UI_FILE" "method: 'update_list'"
assert_file_contains "List status is loaded through RPC" "$UI_FILE" "method: 'list_status'"
assert_file_not_contains "Lists do not use the removed WAN binding" "$UI_FILE" "'wan'"
assert_file_not_contains "Lists do not label a Group as Egress Network" "$UI_FILE" "Egress Network"
assert_file_not_contains "Lists do not combine Enabled and update state" "$UI_FILE" "Enabled / Updated"
assert_file_not_contains "Lists do not show the obsolete Updated status" "$UI_FILE" "_('Updated')"
