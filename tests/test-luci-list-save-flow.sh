#!/bin/bash
# test-luci-list-save-flow.sh - No manual commit/apply or forced reload in Lists

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "LuCI List save flow"

UI_FILE="${EGRESS_MANAGER_LUCI_LISTS_JS:-openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/lists.js}"
[ -f "$UI_FILE" ] || UI_FILE="/www/luci-static/resources/view/egress-manager/lists.js"

assert_file_contains "List additions use GridSection staging" "$UI_FILE" "form.GridSection, 'list'"
assert_file_contains "List additions use generated section ids" "$UI_FILE" \
    's.anonymous = true;'
assert_file_contains "Lists inherit standard map rendering" "$UI_FILE" "return map.render().then"
assert_file_contains "List RPC keeps the complete structured response" "$UI_FILE" \
    "expect: { '': { rc: 1, output: '', error: '' } }"
assert_file_contains "List update RPC sends the List id" "$UI_FILE" "params: [ 'id' ]"
assert_file_contains "JSON path uses a single jsonfilter expression field" "$UI_FILE" \
    "form.Value, 'json_path', _('JSON Path')"
assert_file_contains "JSON path migrates legacy json_key on edit" "$UI_FILE" \
    "uci.unset('egress-manager', sectionId, 'json_key');"
assert_file_not_contains "Save and Apply leaves reconciliation to the service reload" "$UI_FILE" \
    "document.addEventListener('uci-applied'"
assert_file_contains "inline edits stage a revision so reload re-materializes them" "$UI_FILE" \
    "uci.set('egress-manager', sectionId, 'source_revision'"
assert_file_contains "List updates poll the background job" "$UI_FILE" 'return waitForJob(started.job);'
assert_file_contains "Last Update refreshes in the live page" "$UI_FILE" \
    'lastUpdate.textContent = statusFor(statuses, sectionId).last_success'
assert_file_contains "List errors refresh in the live page" "$UI_FILE" \
    'errors.textContent = formatErrors(statuses, sectionId);'
assert_file_not_contains "List status refresh does not rerender the form" "$UI_FILE" \
    'return replaceMap(view, m);'
assert_file_not_contains "Lists do not commit UCI inside a modal" "$UI_FILE" "uci.save("
assert_file_not_contains "Lists do not apply UCI inside a modal" "$UI_FILE" "uci.apply("
assert_file_not_contains "Lists do not suppress Save and Apply" "$UI_FILE" "handleSaveApply: null"
assert_file_not_contains "Lists do not suppress Save" "$UI_FILE" "handleSave: null"
assert_file_not_contains "Lists do not suppress Reset" "$UI_FILE" "handleReset: null"
assert_file_not_contains "Lists do not force a page reload after save" "$UI_FILE" "window.location.reload("
assert_file_not_contains "Lists do not use a separate edit modal" "$UI_FILE" "ui.showModal(_('Edit List')"
