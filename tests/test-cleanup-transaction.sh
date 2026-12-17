#!/bin/bash
# Cleanup must perform one bounded deletion for every state-owned tuple.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "Group cleanup transaction"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
CLEANUP_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/cleanup.sh"
MOCKS_DIR="$PROJECT_DIR/tests/mocks"
CLEANUP_DIR=$(mktemp -d)
mkdir -p "$CLEANUP_DIR/bin" "$CLEANUP_DIR/config" "$CLEANUP_DIR/state"
trap 'rm -rf "$CLEANUP_DIR"' EXIT

cat > "$CLEANUP_DIR/config/egress-manager" <<'EOF'
config global 'global'
    option nft_table 'inet egress_manager'
EOF
cat > "$CLEANUP_DIR/state/state.json" <<'EOF'
{"enabled":true,"nft_family":"inet","nft_table":"egress_manager","owned_rows":["one|256|40000|20000","two|257|40001|20001","__block|258|40002|20002"],"symmetric_reply_rows":["wan|eth0|192.0.2.1|2147549184|4294901760|21000|21000|21001"],"source_reply_tables":["legacy|old0|192.0.2.9|22000","manual|eth0|198.18.128.1|198.18.136.185|100"],"source_reply_rows":["legacy|198.51.100.20/32|22000|22000|22001","manual|198.18.136.185/32|100||19999"]}
EOF
cat > "$CLEANUP_DIR/state/state.json.pending" <<'EOF'
{"enabled":true,"owned_rows":[],"source_reply_tables":["manual|eth1|198.51.100.1|198.51.100.20|101"],"source_reply_rows":["manual|198.51.100.20/32|101||19998"]}
EOF
cat > "$CLEANUP_DIR/bin/nft" <<'EOF'
#!/bin/sh
echo "nft $*" >> "$EGRESS_MANAGER_TEST_LOG"
exit 0
EOF
cat > "$CLEANUP_DIR/bin/ip" <<'EOF'
#!/bin/sh
echo "ip $*" >> "$EGRESS_MANAGER_TEST_LOG"
exit 0
EOF
cat > "$CLEANUP_DIR/bin/flock" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$CLEANUP_DIR/bin/"*
: > "$CLEANUP_DIR/actions.log"

UCI_CONFIG_DIR="$CLEANUP_DIR/config" \
EGRESS_MANAGER_COMMON_SH="$COMMON_SH" \
EGRESS_MANAGER_STATE_FILE="$CLEANUP_DIR/state/state.json" \
EGRESS_MANAGER_NFT_BIN="$CLEANUP_DIR/bin/nft" \
EGRESS_MANAGER_IP_BIN="$CLEANUP_DIR/bin/ip" \
EGRESS_MANAGER_APPLY_LOCK_FILE="$CLEANUP_DIR/apply.lock" \
EGRESS_MANAGER_TEST_LOG="$CLEANUP_DIR/actions.log" \
PATH="$CLEANUP_DIR/bin:$MOCKS_DIR:$PATH" \
    "$CLEANUP_SH" >/dev/null 2>&1
RC=$?
assert_equals "cleanup of state-owned Group tuples succeeds" "0" "$RC"
assert_equals "cleanup issues bounded deletions for Group, symmetric, legacy, and manual rules" "9" \
    "$(grep -c '^ip rule del ' "$CLEANUP_DIR/actions.log")"
assert_equals "cleanup flushes each Group, symmetric, and legacy reply table" "5" \
    "$(grep -c '^ip route flush table ' "$CLEANUP_DIR/actions.log")"
assert_file_contains "cleanup preserves specific routes in main by deleting only its exact rule" \
    "$CLEANUP_DIR/actions.log" \
    'ip rule del priority 21000 fwmark 2147549184/4294901760 table main suppress_prefixlength 0'
assert_file_contains "cleanup removes legacy source-address rules during upgrade" \
    "$CLEANUP_DIR/actions.log" \
    'ip rule del priority 22000 from 198.51.100.20/32 table main suppress_prefixlength 0'
assert_file_contains "cleanup removes the exact manual source-address rule" \
    "$CLEANUP_DIR/actions.log" \
    'ip rule del priority 19999 from 198.18.136.185/32 table 100'
assert_file_contains "cleanup removes an interrupted staged source-address rule" \
    "$CLEANUP_DIR/actions.log" \
    'ip rule del priority 19998 from 198.51.100.20/32 table 101'
assert_file_contains "cleanup removes the exact managed WAN reply route" \
    "$CLEANUP_DIR/actions.log" \
    'ip -4 route del table 100 default via 198.18.128.1 dev eth0 onlink src 198.18.136.185'
assert_file_contains "cleanup removes an interrupted staged WAN reply route" \
    "$CLEANUP_DIR/actions.log" \
    'ip -4 route del table 101 default via 198.51.100.1 dev eth1 onlink src 198.51.100.20'
assert_file_not_contains "cleanup does not flush the managed WAN reply table" \
    "$CLEANUP_DIR/actions.log" 'ip route flush table 100'
assert_file_not_contains "cleanup does not flush the interrupted WAN reply table" \
    "$CLEANUP_DIR/actions.log" 'ip route flush table 101'
assert_file_not_contains "cleanup never broad-deletes all fwmark rules" \
    "$CLEANUP_DIR/actions.log" 'ip rule del fwmark'
assert_file_contains "cleanup disables ownership state" "$CLEANUP_DIR/state/state.json" \
    '"enabled":false'

[ "$TESTS_FAILED" -eq 0 ]
