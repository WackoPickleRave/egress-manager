#!/bin/bash
# Runtime-state, List status, and log RPC safety contracts.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "rpcd runtime and logs"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
RPCD="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/root/usr/share/rpcd/ucode/egress-manager.uc"
ACL="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/root/usr/share/rpcd/acl.d/luci-app-egress-manager.json"

assert_file_contains "runtime RPC reads Egress state" "$RPCD" \
    '/var/run/egress-manager/egresses.json'
assert_file_contains "runtime RPC reads Group state" "$RPCD" \
    '/var/run/egress-manager/groups.json'
assert_file_contains "List status RPC reads fixed status directory" "$RPCD" \
    '/etc/egress-manager/list-status'
assert_file_contains "runtime returns structured Egress object" "$RPCD" 'egresses:'
assert_file_contains "runtime returns structured Group object" "$RPCD" 'groups:'
assert_file_contains "runtime returns ownership state object" "$RPCD" 'state:'
assert_file_contains "List status validates every filename id" "$RPCD" 'valid_id(id)'
assert_file_contains "List status reports malformed JSON nonfatally" "$RPCD" 'read_error'
assert_file_contains "update RPC starts the update job" "$RPCD" \
    "start_job([ 'update_list', id ])"
JOB_SH="${EGRESS_MANAGER_JOB_SH:-$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/job.sh}"
assert_file_contains "update job calls final update coordinator" "$JOB_SH" \
    '"$LIB_DIR/update.sh" one "$2"'
assert_file_contains "changed explicit update reapplies routing" "$JOB_SH" \
    '"$LIB_DIR/apply.sh"'
assert_file_contains "routing failure retains source-update result" "$JOB_SH" \
    'source_updated=1'
assert_file_contains "ACL grants job progress read" "$ACL" '"job_status"'

assert_file_contains "logs start logread without a shell" "$RPCD" \
	"popen('logread', 'r')"
assert_file_not_contains "logs do not use a shell pipeline" "$RPCD" \
    'logread 2>/dev/null | grep egress-manager | tail -n 100'
assert_file_contains "logs filter service lines in ucode" "$RPCD" 'egress-manager'
assert_file_contains "logs truncate to last 100 entries" "$RPCD" '-100'

assert_file_contains "ACL grants runtime read" "$ACL" '"runtime"'
assert_file_contains "ACL grants List status read" "$ACL" '"list_status"'
assert_file_contains "ACL grants logs read" "$ACL" '"logs"'
assert_file_contains "ACL grants explicit List update" "$ACL" '"update_list"'
assert_file_contains "ACL grants inline source reads" "$ACL" \
    '"/etc/egress-manager/sources/*"'
assert_file_contains "ACL grants inline source writes" "$ACL" \
    '"/etc/egress-manager/sources/*"'

[ "$TESTS_FAILED" -eq 0 ]
