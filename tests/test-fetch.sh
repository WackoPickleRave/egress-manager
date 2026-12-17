#!/bin/bash
# fetch.sh is retained as a compatibility entry point for update.sh.

TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="./tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "fetch compatibility entry point"

FETCH_SH="${EGRESS_MANAGER_FETCH_SH:-/usr/lib/egress-manager/fetch.sh}"
[ -f "$FETCH_SH" ] || FETCH_SH="./openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/fetch.sh"

assert_file_exists "fetch compatibility wrapper exists" "$FETCH_SH"
assert_file_contains "fetch delegates to update coordinator" "$FETCH_SH" 'exec "$UPDATE_SH" one "$1"'

OUTPUT=$("$FETCH_SH" 2>&1)
RC=$?
assert_equals "fetch without a List id exits 2" "2" "$RC"
assert_output_contains "fetch without a List id prints usage" "Usage:" echo "$OUTPUT"

FETCH_TEST_DIR=$(mktemp -d)
UPDATE_STUB="$FETCH_TEST_DIR/update-stub"
ARGS_FILE="$FETCH_TEST_DIR/args"
ORIGINAL_UPDATE_SH="${EGRESS_MANAGER_UPDATE_SH:-}"

cat > "$UPDATE_STUB" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" > "$EGRESS_MANAGER_FETCH_ARGS_FILE"
printf 'count=7 changed=1\n'
exit "${EGRESS_MANAGER_FETCH_STUB_RC:-0}"
EOF
chmod +x "$UPDATE_STUB"

export EGRESS_MANAGER_FETCH_ARGS_FILE="$ARGS_FILE"
OUTPUT=$(EGRESS_MANAGER_UPDATE_SH="$UPDATE_STUB" "$FETCH_SH" sample_list 2>&1)
RC=$?
assert_equals "fetch preserves update success status" "0" "$RC"
assert_output_contains "fetch preserves update output" "count=7 changed=1" echo "$OUTPUT"
assert_output "fetch requests one exact List" "one sample_list" cat "$ARGS_FILE"

EGRESS_MANAGER_FETCH_STUB_RC=9 \
    EGRESS_MANAGER_UPDATE_SH="$UPDATE_STUB" "$FETCH_SH" failed_list >/dev/null 2>&1
RC=$?
assert_equals "fetch preserves update failure status" "9" "$RC"

rm -rf "$FETCH_TEST_DIR"
unset EGRESS_MANAGER_FETCH_ARGS_FILE
if [ -n "$ORIGINAL_UPDATE_SH" ]; then
    export EGRESS_MANAGER_UPDATE_SH="$ORIGINAL_UPDATE_SH"
else
    unset EGRESS_MANAGER_UPDATE_SH
fi

