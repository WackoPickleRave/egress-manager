#!/bin/bash
# Error-path contracts that do not mutate live routing.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "Error handling contracts"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
LIB_DIR="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager"
[ -f "$LIB_DIR/validate.sh" ] || LIB_DIR="/usr/lib/egress-manager"

OUTPUT=$("$LIB_DIR/validate.sh" 2>&1)
RC=$?
assert_equals "validate without arguments exits 2" "2" "$RC"
assert_output_contains "validate without arguments prints usage" "Usage" echo "$OUTPUT"

OUTPUT=$("$LIB_DIR/validate.sh" /nonexistent/source ip 2>&1)
RC=$?
assert_equals "validate rejects a missing source" "1" "$RC"
assert_output_contains "missing validation source reports zero entries" "0" echo "$OUTPUT"

OUTPUT=$("$LIB_DIR/update.sh" invalid 2>&1)
RC=$?
assert_equals "update rejects an unknown operation" "2" "$RC"
assert_output_contains "update rejects an unknown operation with usage" "Usage" echo "$OUTPUT"

assert_file_contains "remote acquisition uses curl fail semantics" "$LIB_DIR/update.sh" \
    'curl --fail --location --silent --show-error'
assert_file_contains "remote source failure is recorded" "$LIB_DIR/update.sh" \
    'remote download failed'
assert_file_contains "DNS exhaustion is recorded" "$LIB_DIR/update.sh" \
    'no usable IPv4 addresses'
assert_file_contains "apply requires an online default Group" "$LIB_DIR/apply.sh" \
    'default Group has no online Egress'
