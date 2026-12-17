#!/bin/bash
# Transactional preflight and rollback tests for Group routing apply.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "Group apply transaction"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
MODEL_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/model.sh"
APPLY_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/apply.sh"
MOCKS_DIR="$PROJECT_DIR/tests/mocks"
TRANSACTION_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export PATH="$TRANSACTION_DIR/bin:$MOCKS_DIR:$PATH"
export UCI_CONFIG_DIR="$TRANSACTION_DIR/config"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_MODEL_SH="$MODEL_SH"
export EGRESS_MANAGER_LISTS_DIR="$TRANSACTION_DIR/lists"
export EGRESS_MANAGER_MATERIALIZED_DIR="$TRANSACTION_DIR/materialized"
export EGRESS_MANAGER_STATE_FILE="$TRANSACTION_DIR/state/state.json"
export EGRESS_MANAGER_GROUP_STATE_FILE="$TRANSACTION_DIR/run/groups.json"
export EGRESS_MANAGER_APPLY_LOCK_FILE="$TRANSACTION_DIR/run/apply.lock"
export EGRESS_MANAGER_NFT_BIN="$TRANSACTION_DIR/bin/nft"
export EGRESS_MANAGER_IP_BIN="$TRANSACTION_DIR/bin/ip"
export EGRESS_MANAGER_TEST_LOG="$TRANSACTION_DIR/actions.log"
mkdir -p "$TRANSACTION_DIR/bin" "$UCI_CONFIG_DIR" "$TRANSACTION_DIR/lists" \
    "$TRANSACTION_DIR/state" "$TRANSACTION_DIR/run" "$TRANSACTION_DIR/source" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR"

cleanup_apply_transaction_test() {
    rm -rf "$TRANSACTION_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
    unset EGRESS_MANAGER_COMMON_SH EGRESS_MANAGER_MODEL_SH \
        EGRESS_MANAGER_LISTS_DIR EGRESS_MANAGER_MATERIALIZED_DIR \
        EGRESS_MANAGER_STATE_FILE EGRESS_MANAGER_GROUP_STATE_FILE \
        EGRESS_MANAGER_APPLY_LOCK_FILE EGRESS_MANAGER_NFT_BIN \
        EGRESS_MANAGER_IP_BIN EGRESS_MANAGER_TEST_LOG
}
trap cleanup_apply_transaction_test EXIT

cat > "$TRANSACTION_DIR/bin/flock" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TRANSACTION_DIR/bin/nft" <<'EOF'
#!/bin/sh
echo "nft $*" >> "$EGRESS_MANAGER_TEST_LOG"
case "$1" in
    list)
        [ "${EGRESS_MANAGER_TEST_OLD_NFT:-0}" = "1" ] || exit 1
        echo 'table inet egress_manager { }'
        ;;
    --check) exit 0 ;;
    -f)
        [ "${EGRESS_MANAGER_TEST_NFT_FAIL:-0}" != "1" ] || exit 1
        exit 0
        ;;
esac
exit 0
EOF
cat > "$TRANSACTION_DIR/bin/ip" <<'EOF'
#!/bin/sh
echo "ip $*" >> "$EGRESS_MANAGER_TEST_LOG"
case "$*" in
    "-4 rule list priority 19999")
        if [ "${EGRESS_MANAGER_TEST_REPLY_PRIORITY_BUSY:-0}" = 1 ]; then
            echo '19999: from all lookup foreign'
        elif [ "${EGRESS_MANAGER_TEST_REPLY_OLD_RULE:-0}" = 1 ]; then
            echo '19999: from 198.18.136.184 lookup 100'
        fi
        exit 0
        ;;
    "-4 route show table main")
        [ "${EGRESS_MANAGER_TEST_CHANGED_MAIN:-0}" != 1 ] || echo '10.77.0.0/16 dev dev_new'
        exit 0
        ;;
    "-4 route show default dev eth0")
        if [ "${EGRESS_MANAGER_TEST_REPLY_ROUTE_MISSING:-0}" != 1 ]; then
            if [ "${EGRESS_MANAGER_TEST_REPLY_AMBIGUOUS:-0}" = 1 ]; then
                echo 'default via 198.18.128.1 dev eth0 proto static metric 100'
            else
                echo 'default via 198.18.128.1 dev eth0 proto static src 198.18.136.185 metric 100'
            fi
        fi
        exit 0
        ;;
    "-4 -o addr show dev eth0 scope global")
        if [ "${EGRESS_MANAGER_TEST_REPLY_ROUTE_MISSING:-0}" != 1 ]; then
            echo '2: eth0 inet 198.18.136.185/20 brd 198.18.143.255 scope global eth0'
            [ "${EGRESS_MANAGER_TEST_REPLY_AMBIGUOUS:-0}" != 1 ] || \
                echo '2: eth0 inet 198.18.136.186/20 brd 198.18.143.255 scope global secondary eth0'
        fi
        exit 0
        ;;
    "-4 route show default dev dev_new")
        echo 'default via 192.0.2.1 dev dev_new'
        exit 0
        ;;
    "-4 route show default") exit 0 ;;
    "-4 -o addr show dev dev_new scope global")
        echo '2: dev_new inet 192.0.2.30/24 brd 192.0.2.255 scope global dev_new'
        exit 0
        ;;
    "-4 addr show "*) exit 0 ;;
    "-4 route replace "*)
        [ "${EGRESS_MANAGER_TEST_ROUTE_FAIL:-0}" != "1" ] || exit 1
        exit 0
        ;;
esac
exit 0
EOF
cat > "$TRANSACTION_DIR/bin/ubus" <<'EOF'
#!/bin/sh
case "$*" in
    '-S call network.interface.wan status')
        printf '%s\n' '{"l3_device":"dev_new"}'
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "$TRANSACTION_DIR/bin/"*

cat > "$TRANSACTION_DIR/source/list.zone" <<'EOF'
203.0.113.0/24
EOF
cp "$TRANSACTION_DIR/source/list.zone" "$EGRESS_MANAGER_MATERIALIZED_DIR/list_one.zone"
cat > "$UCI_CONFIG_DIR/egress-manager" <<UCIEOF
config global 'global'
    option enabled '1'
    option schema_version '2'
    option default_group 'default'
    option wan_reply_device 'eth0'
    option wan_reply_table '100'
    option connect_delay '0'
    option mark_base '0x10000000'
    option rt_table_base '40000'
    option mark_rule_priority_base '20000'
    option nft_table 'inet egress_manager'
    list ingress_interface 'br-lan'
config egress 'wan'
    option enabled '1'
    option network 'wan'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'
config group 'default'
    option enabled '1'
    option routing_id '1'
config group_member 'default_wan'
    option group 'default'
    option egress 'wan'
    option priority '10'
config list 'list_one'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$TRANSACTION_DIR/source/list.zone'
    option group 'default'
    option fallback_default '1'
UCIEOF
cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'EOF'
{"groups":{"default":{"status":"online","egress":"wan","network":"wan","device":"dev_new","routing_id":1,"mark":256,"table":100,"rule_priority":10000,"error":""}}}
EOF
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "baseline Group transaction applies" "$APPLY_SH"
CHECK_LINE=$(grep -n 'nft --check -f' "$EGRESS_MANAGER_TEST_LOG" | head -1 | cut -d: -f1)
ROUTE_LINE=$(grep -n 'ip -4 route replace' "$EGRESS_MANAGER_TEST_LOG" | head -1 | cut -d: -f1)
if [ -n "$CHECK_LINE" ] && [ -n "$ROUTE_LINE" ] && [ "$CHECK_LINE" -lt "$ROUTE_LINE" ]; then
    pass "nft preflight completes before route mutation"
else
    fail "nft preflight completes before route mutation" \
        "check_line=$CHECK_LINE route_line=$ROUTE_LINE"
fi

BASELINE_STATE=$(cat "$EGRESS_MANAGER_STATE_FILE")
export EGRESS_MANAGER_TEST_REPLY_PRIORITY_BUSY=1
: > "$EGRESS_MANAGER_TEST_LOG"
OUTPUT=$(EGRESS_MANAGER_DEBUG=1 "$APPLY_SH" 2>&1)
RC=$?
unset EGRESS_MANAGER_TEST_REPLY_PRIORITY_BUSY
assert_equals "occupied manual WAN reply priority aborts apply" "1" "$RC"
assert_output_contains "occupied manual WAN reply priority is reported" \
    "manual WAN reply rule priority is already in use: 19999" echo "$OUTPUT"
assert_file_not_contains "occupied manual WAN reply priority does not mutate routes" \
    "$EGRESS_MANAGER_TEST_LOG" 'route replace '
assert_str_equals "occupied manual WAN reply priority preserves ownership state" \
    "$BASELINE_STATE" "$(cat "$EGRESS_MANAGER_STATE_FILE")"

export EGRESS_MANAGER_TEST_REPLY_ROUTE_MISSING=1
: > "$EGRESS_MANAGER_TEST_LOG"
OUTPUT=$(EGRESS_MANAGER_DEBUG=1 "$APPLY_SH" 2>&1)
RC=$?
unset EGRESS_MANAGER_TEST_REPLY_ROUTE_MISSING
assert_equals "WAN reply device without routing data degrades non-fatally" "0" "$RC"
assert_output_contains "missing WAN reply device routing data logs a warning" \
    "[warn] cannot discover WAN reply gateway for device: eth0" echo "$OUTPUT"
assert_file_contains "missing WAN reply routing data still applies nftables" \
    "$EGRESS_MANAGER_TEST_LOG" 'nft -f '
assert_file_contains "missing WAN reply routing data retires stale reply rule" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip rule del priority 19999 from 198.18.136.185/32 table 100'
assert_file_contains "missing WAN reply routing data retires stale reply route" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip -4 route del table 100 default via 198.18.128.1 dev eth0 onlink src 198.18.136.185'
assert_file_contains "missing WAN reply routing data clears source_reply_rows" \
    "$EGRESS_MANAGER_STATE_FILE" '"source_reply_rows":[]'
assert_success "baseline manual WAN reply restores cleanly after degradation" "$APPLY_SH"
BASELINE_STATE=$(cat "$EGRESS_MANAGER_STATE_FILE")

export EGRESS_MANAGER_TEST_REPLY_AMBIGUOUS=1
: > "$EGRESS_MANAGER_TEST_LOG"
OUTPUT=$(EGRESS_MANAGER_DEBUG=1 "$APPLY_SH" 2>&1)
RC=$?
unset EGRESS_MANAGER_TEST_REPLY_AMBIGUOUS
assert_equals "ambiguous WAN reply source addresses abort apply" "1" "$RC"
assert_output_contains "ambiguous WAN reply source addresses are reported" \
    "cannot uniquely discover WAN reply source IPv4 for device: eth0" echo "$OUTPUT"
assert_file_not_contains "ambiguous WAN reply source does not mutate routes" \
    "$EGRESS_MANAGER_TEST_LOG" 'route replace '
assert_str_equals "ambiguous WAN reply source preserves ownership state" \
    "$BASELINE_STATE" "$(cat "$EGRESS_MANAGER_STATE_FILE")"

# A DHCP address change may replace the previous app-owned source rule at the
# same derived priority, but a foreign rule at that priority is still rejected.
jq '.source_reply_tables = ["manual|eth0|198.18.128.1|198.18.136.184|100"] |
    .source_reply_rows = ["manual|198.18.136.184/32|100||19999"]' \
    "$EGRESS_MANAGER_STATE_FILE" > "$EGRESS_MANAGER_STATE_FILE.old-address"
mv "$EGRESS_MANAGER_STATE_FILE.old-address" "$EGRESS_MANAGER_STATE_FILE"
export EGRESS_MANAGER_TEST_REPLY_OLD_RULE=1
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "a changed WAN address replaces the previous app-owned source rule" \
    "$APPLY_SH"
unset EGRESS_MANAGER_TEST_REPLY_OLD_RULE
assert_file_contains "address change removes the previous exact source rule" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip rule del priority 19999 from 198.18.136.184/32 table 100'
assert_file_contains "address change publishes the newly discovered source" \
    "$EGRESS_MANAGER_STATE_FILE" 'manual|198.18.136.185/32|100||19999'

# Simulate state written by the older automatic source-address implementation.
# A successful apply must replace it with the configured manual rule.
jq '.source_reply_tables = ["wan|dev_new||102"] |
    .source_reply_rows = ["wan|192.0.2.30/32|102|9998|9999"]' \
    "$EGRESS_MANAGER_STATE_FILE" > "$EGRESS_MANAGER_STATE_FILE.r5"
mv "$EGRESS_MANAGER_STATE_FILE.r5" "$EGRESS_MANAGER_STATE_FILE"
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "legacy WAN reply ownership upgrades to the manual source rule" "$APPLY_SH"
assert_file_contains "legacy upgrade removes the obsolete main-table source rule" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip rule del priority 9998 from 192.0.2.30/32 table main suppress_prefixlength 0'
assert_file_contains "legacy upgrade removes the obsolete WAN source rule" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip rule del priority 9999 from 192.0.2.30/32 table 102'
assert_file_contains "legacy upgrade publishes manual source-rule ownership" \
    "$EGRESS_MANAGER_STATE_FILE" 'manual|198.18.136.185/32|100||19999'
BASELINE_STATE=$(cat "$EGRESS_MANAGER_STATE_FILE")

cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'EOF'
{"groups":{"default":{"status":"offline","egress":"","network":"","device":"","routing_id":1,"mark":256,"table":100,"rule_priority":10000,"error":"no online egress"}}}
EOF
: > "$EGRESS_MANAGER_TEST_LOG"
OUTPUT=$(EGRESS_MANAGER_DEBUG=1 "$APPLY_SH" 2>&1)
RC=$?
assert_equals "offline default Group aborts apply" "1" "$RC"
assert_output_contains "offline default Group reports the blocking reason" \
    "default Group has no online Egress" echo "$OUTPUT"
assert_file_not_contains "offline default Group does not inspect nftables" \
    "$EGRESS_MANAGER_TEST_LOG" 'nft '
assert_file_not_contains "offline default Group does not mutate routes" \
    "$EGRESS_MANAGER_TEST_LOG" 'ip '
assert_str_equals "offline default Group preserves ownership state" "$BASELINE_STATE" \
    "$(cat "$EGRESS_MANAGER_STATE_FILE")"
cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'EOF'
{"groups":{"default":{"status":"degraded","egress":"wan","network":"wan","device":"dev_new","routing_id":1,"mark":256,"table":100,"rule_priority":10000,"error":"no online egress; retaining last Egress wan"}}}
EOF
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "degraded default Group keeps routing through its retained Egress" \
    "$APPLY_SH"
assert_file_not_contains "degraded default Group reuses its existing route" \
    "$EGRESS_MANAGER_TEST_LOG" 'route flush'
cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'EOF'
{"groups":{"default":{"status":"online","egress":"wan","network":"wan","device":"dev_new","routing_id":1,"mark":256,"table":100,"rule_priority":10000,"error":""}}}
EOF
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "online default Group restores the baseline state" "$APPLY_SH"
BASELINE_STATE=$(cat "$EGRESS_MANAGER_STATE_FILE")

: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_OLD_NFT=1
export EGRESS_MANAGER_TEST_NFT_FAIL=1
assert_failure "nft commit failure aborts Group transaction" "$APPLY_SH"
unset EGRESS_MANAGER_TEST_NFT_FAIL
assert_file_not_contains "failed classifier commit never flushes live profiles" "$EGRESS_MANAGER_TEST_LOG" 'route flush'
assert_file_contains "failed classifier commit removes its staged manual source rule" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip rule del priority 19999 from 198.18.136.185/32 table 100'
assert_file_contains "failed classifier commit removes its staged manual default route" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'ip -4 route del table 100 default via 198.18.128.1 dev eth0 onlink src 198.18.136.185'
assert_str_equals "nft failure keeps previous ownership state" "$BASELINE_STATE" \
    "$(cat "$EGRESS_MANAGER_STATE_FILE")"

: > "$EGRESS_MANAGER_TEST_LOG"
# Force a fresh route profile by changing the route snapshot.
export EGRESS_MANAGER_TEST_ROUTE_FAIL=1
export EGRESS_MANAGER_TEST_CHANGED_MAIN=1
assert_failure "route mutation failure aborts Group transaction" "$APPLY_SH"
unset EGRESS_MANAGER_TEST_ROUTE_FAIL EGRESS_MANAGER_TEST_CHANGED_MAIN
assert_file_not_contains "route failure never applies nftables transaction" \
    "$EGRESS_MANAGER_TEST_LOG" 'nft -f '
assert_str_equals "route failure keeps previous ownership state" "$BASELINE_STATE" \
    "$(cat "$EGRESS_MANAGER_STATE_FILE")"

unset EGRESS_MANAGER_TEST_OLD_NFT
cleanup_apply_transaction_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
