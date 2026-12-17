#!/bin/bash
# Static cleanup ownership contracts; mutation rollback has a dedicated mock suite.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "exact cleanup contracts"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
CLEANUP="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/cleanup.sh"
[ -f "$CLEANUP" ] || CLEANUP="/usr/lib/egress-manager/cleanup.sh"

assert_file_exists "cleanup engine exists" "$CLEANUP"
assert_file_contains "cleanup reads exact owned rows" "$CLEANUP" 'owned_rows'
assert_file_contains "cleanup reads exact symmetric reply rows" "$CLEANUP" \
    'symmetric_reply_rows'
assert_file_contains "cleanup retains legacy source reply compatibility" "$CLEANUP" \
    'source_reply_rows'
assert_file_contains "cleanup deletes exact priority mark table tuple" "$CLEANUP" \
    'rule del priority "$priority" fwmark "$mark" table "$table"'
assert_file_contains "cleanup flushes only an owned table" "$CLEANUP" \
    'route flush table "$table"'
assert_file_contains "cleanup deletes only the recorded nft table" "$CLEANUP" \
    'delete table "$NFT_FAMILY" "$NFT_TABLE_NAME"'
assert_file_contains "cleanup marks ownership state disabled atomically" "$CLEANUP" \
    '.state-disabled.'
assert_file_not_contains "cleanup never sweeps all policy rules" "$CLEANUP" 'ip rule flush'
assert_file_not_contains "cleanup never flushes the main route table" "$CLEANUP" 'route flush table main'
