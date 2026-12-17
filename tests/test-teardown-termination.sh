#!/bin/bash
# Regression test: teardown must not loop on a successful deletion of an absent rule.

TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "test teardown termination"

TEARDOWN_LOG=$(mktemp)
TEARDOWN_DELETE_COUNT=0

ip() {
    echo "$*" >> "$TEARDOWN_LOG"
    case "$*" in
        "rule del"*)
            TEARDOWN_DELETE_COUNT=$((TEARDOWN_DELETE_COUNT + 1))
            [ "$TEARDOWN_DELETE_COUNT" -lt 5 ] && return 0
            return 1
            ;;
        "rule list"*)
            return 0
            ;;
    esac
    return 0
}

teardown_ip_rules

DELETE_CALLS=$(grep -c '^rule del' "$TEARDOWN_LOG" 2>/dev/null || true)
rm -f "$TEARDOWN_LOG"

assert_equals "teardown does not delete absent policy rules" "0" "$DELETE_CALLS"

[ "$TESTS_FAILED" -eq 0 ]
