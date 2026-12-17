#!/bin/bash
# Contract for multi-Group nftables and policy-routing compilation.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "multi-Group routing"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
MODEL_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/model.sh"
APPLY_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/apply.sh"
CLEANUP_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/cleanup.sh"

ROUTING_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
ORIGINAL_EGRESS_MANAGER_NFT_BIN_SET="${EGRESS_MANAGER_NFT_BIN+x}"
ORIGINAL_EGRESS_MANAGER_NFT_BIN="${EGRESS_MANAGER_NFT_BIN:-}"
ORIGINAL_EGRESS_MANAGER_IP_BIN_SET="${EGRESS_MANAGER_IP_BIN+x}"
ORIGINAL_EGRESS_MANAGER_IP_BIN="${EGRESS_MANAGER_IP_BIN:-}"
export PATH="$ROUTING_TEST_DIR/bin:$PROJECT_DIR/tests/mocks:$PATH"
export UCI_CONFIG_DIR="$ROUTING_TEST_DIR/config"
export EGRESS_MANAGER_CONFIG_NAME="egress-manager"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_MODEL_SH="$MODEL_SH"
export EGRESS_MANAGER_LISTS_DIR="$ROUTING_TEST_DIR/lists"
export EGRESS_MANAGER_MATERIALIZED_DIR="$ROUTING_TEST_DIR/materialized"
export EGRESS_MANAGER_STATE_FILE="$ROUTING_TEST_DIR/state/state.json"
export EGRESS_MANAGER_GROUP_STATE_FILE="$ROUTING_TEST_DIR/run/groups.json"
export EGRESS_MANAGER_APPLY_LOCK_FILE="$ROUTING_TEST_DIR/run/apply.lock"
export EGRESS_MANAGER_NFT_BIN="$ROUTING_TEST_DIR/bin/nft"
export EGRESS_MANAGER_IP_BIN="$ROUTING_TEST_DIR/bin/ip"
export EGRESS_MANAGER_TEST_LOG="$ROUTING_TEST_DIR/actions.log"
export EGRESS_MANAGER_TEST_NFT_BATCH="$ROUTING_TEST_DIR/nft.batch"
mkdir -p "$ROUTING_TEST_DIR/bin" "$UCI_CONFIG_DIR" "$ROUTING_TEST_DIR/lists" \
    "$ROUTING_TEST_DIR/state" "$ROUTING_TEST_DIR/run" "$ROUTING_TEST_DIR/sources" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR"

cleanup_group_routing_test() {
    rm -rf "$ROUTING_TEST_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
    if [ "$ORIGINAL_EGRESS_MANAGER_NFT_BIN_SET" = x ]; then
        EGRESS_MANAGER_NFT_BIN="$ORIGINAL_EGRESS_MANAGER_NFT_BIN"
        export EGRESS_MANAGER_NFT_BIN
    else
        unset EGRESS_MANAGER_NFT_BIN
    fi
    if [ "$ORIGINAL_EGRESS_MANAGER_IP_BIN_SET" = x ]; then
        EGRESS_MANAGER_IP_BIN="$ORIGINAL_EGRESS_MANAGER_IP_BIN"
        export EGRESS_MANAGER_IP_BIN
    else
        unset EGRESS_MANAGER_IP_BIN
    fi
}
trap cleanup_group_routing_test EXIT

cat > "$ROUTING_TEST_DIR/bin/flock" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$ROUTING_TEST_DIR/bin/nft" <<'EOF'
#!/bin/sh
echo "nft $*" >> "$EGRESS_MANAGER_TEST_LOG"
case "$1" in
    list)
        [ "${EGRESS_MANAGER_TEST_NFT_PRESENT:-0}" = "1" ]
        ;;
    --check)
        cp "$3" "$EGRESS_MANAGER_TEST_NFT_BATCH"
        ;;
    -f)
        cp "$2" "$EGRESS_MANAGER_TEST_NFT_BATCH"
        ;;
esac
exit 0
EOF
cat > "$ROUTING_TEST_DIR/bin/ip" <<'EOF'
#!/bin/sh
echo "ip $*" >> "$EGRESS_MANAGER_TEST_LOG"
case "$*" in
    "-4 rule list priority 19999")
        [ "${EGRESS_MANAGER_TEST_REPLY_RULE_PRESENT:-0}" != 1 ] || \
            echo '19999: from 198.18.136.185 lookup 100'
        exit 0
        ;;
    "rule list priority 10000")
        [ "${EGRESS_MANAGER_TEST_RULES_PRESENT:-0}" = "1" ] && \
            echo "10000: from all fwmark 256 table 100"
        exit 0
        ;;
    "rule list priority 10001")
        [ "${EGRESS_MANAGER_TEST_RULES_PRESENT:-0}" = "1" ] && \
            echo "10001: from all fwmark 257 table 101"
        exit 0
        ;;
    "rule list priority 10002")
        [ "${EGRESS_MANAGER_TEST_RULES_PRESENT:-0}" = "1" ] && \
            echo "10002: from all fwmark 258 table 102"
        exit 0
        ;;
    "rule list priority "*) exit 0 ;;
    "-4 route show default dev eth0")
        echo 'default via 198.18.128.1 dev eth0 proto static src 198.18.136.185 metric 100'
        exit 0
        ;;
    "-4 -o addr show dev eth0 scope global")
        echo '2: eth0 inet 198.18.136.185/20 brd 198.18.143.255 scope global eth0'
        exit 0
        ;;
    "-4 route show table "*) exit 0 ;;
    "-4 route show default dev dev_wan")
        echo 'default via 192.0.2.1 dev dev_wan'
        exit 0
        ;;
    "-4 route show default dev "*) exit 0 ;;
    "-4 route show default") exit 0 ;;
    "-4 -o addr show dev dev_wan scope global")
        echo '2: dev_wan inet 192.0.2.10/24 brd 192.0.2.255 scope global dev_wan'
        echo '2: dev_wan inet 192.0.2.11/24 brd 192.0.2.255 scope global secondary dev_wan'
        exit 0
        ;;
    "-4 addr show "*) exit 0 ;;
esac
exit 0
EOF
cat > "$ROUTING_TEST_DIR/bin/ubus" <<'EOF'
#!/bin/sh
case "$*" in
    '-S call network.interface.wan status'|'-S call network.interface.wan_alias status')
        printf '%s\n' '{"l3_device":"dev_wan"}'
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "$ROUTING_TEST_DIR/bin/"*

cat > "$ROUTING_TEST_DIR/sources/default.zone" <<'EOF'
198.51.100.0/24
EOF
cat > "$ROUTING_TEST_DIR/sources/special-fallback.zone" <<'EOF'
198.51.100.0/24
203.0.113.10
EOF
cat > "$ROUTING_TEST_DIR/sources/special-block.zone" <<'EOF'
203.0.113.10
192.0.2.0/24
EOF
cp "$ROUTING_TEST_DIR/sources/default.zone" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/default_list.zone"
cp "$ROUTING_TEST_DIR/sources/special-fallback.zone" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/special_fallback.zone"
cp "$ROUTING_TEST_DIR/sources/special-block.zone" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/special_block.zone"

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
    list ingress_interface 'client0'
    list ingress_interface 'dev_wan'

config egress 'wan'
    option enabled '1'
    option network 'wan'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'
config egress 'secondary'
    option enabled '0'
    option network 'secondary'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'

config group 'default'
    option enabled '1'
    option routing_id '1'
config group 'special'
    option enabled '1'
    option routing_id '2'
config group_member 'default_wan'
    option group 'default'
    option egress 'wan'
    option priority '10'
config group_member 'special_secondary'
    option group 'special'
    option egress 'secondary'
    option priority '10'

config list 'default_list'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$ROUTING_TEST_DIR/sources/default.zone'
    option group 'default'
    option fallback_default '1'
config list 'special_fallback'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$ROUTING_TEST_DIR/sources/special-fallback.zone'
    option group 'special'
    option fallback_default '1'
config list 'special_block'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$ROUTING_TEST_DIR/sources/special-block.zone'
    option group 'special'
    option fallback_default '0'
UCIEOF

cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'JSONEOF'
{"groups":{"default":{"status":"online","egress":"wan","network":"wan","device":"dev_wan","routing_id":1,"mark":256,"table":100,"rule_priority":10000,"error":""},"special":{"status":"offline","egress":"","network":"","device":"","routing_id":2,"mark":257,"table":101,"rule_priority":10001,"error":"no online egress"}}}
JSONEOF
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "multi-Group apply succeeds" "$APPLY_SH"
DEFAULT_MARK=$(jq -r '.groups[] | select(.id=="default") | .mark' "$EGRESS_MANAGER_STATE_FILE")
BLOCK_MARK=$(jq -r '.block.mark' "$EGRESS_MANAGER_STATE_FILE")
MASK=$(jq -r '.mark_mask' "$EGRESS_MANAGER_STATE_FILE")
KEEP=$((4294967295 ^ MASK))
assert_file_contains "policy rules use an explicit mask" "$EGRESS_MANAGER_TEST_LOG" "fwmark $DEFAULT_MARK/$MASK"
assert_file_contains "WAN route uses an explicit gateway" "$EGRESS_MANAGER_TEST_LOG" 'route replace default via 192.0.2.1 dev dev_wan'
assert_file_contains "manual WAN replies use the configured source rule" "$EGRESS_MANAGER_TEST_LOG" \
    'rule add priority 19999 from 198.18.136.185/32 table 100'
assert_file_contains "manual WAN replies create the selected table default route" \
    "$EGRESS_MANAGER_TEST_LOG" \
    'route replace table 100 default via 198.18.128.1 dev eth0 onlink src 198.18.136.185'
assert_file_contains "manual WAN reply ownership is recorded" "$EGRESS_MANAGER_STATE_FILE" \
    'manual|198.18.136.185/32|100||19999'
assert_file_contains "manual WAN reply route ownership is recorded" "$EGRESS_MANAGER_STATE_FILE" \
    'manual|eth0|198.18.128.1|198.18.136.185|100'
assert_file_not_contains "automatic WAN ingress capture is removed" "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    'wan_prerouting'
assert_file_not_contains "automatic WAN output marking is removed" "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    'mangle_output'
assert_file_not_contains "automatic WAN route profiles are removed" "$EGRESS_MANAGER_STATE_FILE" \
    'wan|'
assert_file_contains "client connections restore their route" "$EGRESS_MANAGER_TEST_NFT_BATCH" "ct direction original ct mark & $MASK vmap { "
assert_file_contains "restored profile keeps foreign mark bits" "$EGRESS_MANAGER_TEST_NFT_BATCH" "meta mark set (meta mark & $KEEP) | $DEFAULT_MARK"
assert_file_contains "router-local traffic returns before classification" "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    'egm_classify fib daddr type local return'
assert_file_contains "mangle_forward clamps TCP SYN MSS for policy-marked flows" "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    "mangle_forward meta nfproto ipv4 tcp flags syn / syn,rst ct mark & $MASK != 0 tcp option maxseg size set rt mtu"
assert_file_contains "Lists targeting one Group merge into its interval sets" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" '203.0.113.10/32'
assert_file_contains "unavailable fallback List uses default Group mark" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    "ip daddr @egm_g2_f meta mark set (meta mark & $KEEP) | $DEFAULT_MARK"
assert_file_contains "unavailable fail-closed List uses blocking mark" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    "ip daddr @egm_g2_b meta mark set (meta mark & $KEEP) | $BLOCK_MARK"
assert_file_contains "unmatched ingress traffic uses default Group" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    "egm_classify meta mark set (meta mark & $KEEP) | $DEFAULT_MARK ct mark set"
assert_file_contains "every configured ingress interface is classified" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    "iifname vmap { \"br-lan\" : jump egm_classify, \"client0\" : jump egm_classify, \"dev_wan\" : jump egm_classify }"
DEFAULT_RULE_LINE=$(grep -n 'ip daddr @egm_g1_f' "$EGRESS_MANAGER_TEST_NFT_BATCH" | head -1 | cut -d: -f1)
SPECIAL_RULE_LINE=$(grep -n 'ip daddr @egm_g2_' "$EGRESS_MANAGER_TEST_NFT_BATCH" | head -1 | cut -d: -f1)
assert_true "lower routing_id wins overlap across Groups" \
    "$([ "$DEFAULT_RULE_LINE" -lt "$SPECIAL_RULE_LINE" ] && echo 1 || echo 0)"
BLOCK_RULE_LINE=$(grep -n 'ip daddr @egm_g2_b' "$EGRESS_MANAGER_TEST_NFT_BATCH" | head -1 | cut -d: -f1)
FALLBACK_RULE_LINE=$(grep -n 'ip daddr @egm_g2_f' "$EGRESS_MANAGER_TEST_NFT_BATCH" | head -1 | cut -d: -f1)
assert_true "fail-closed set wins overlap within one Group" \
    "$([ "$BLOCK_RULE_LINE" -lt "$FALLBACK_RULE_LINE" ] && echo 1 || echo 0)"
assert_success "ownership state is valid JSON" jq -e . "$EGRESS_MANAGER_STATE_FILE"
BASELINE_PROFILES=$(jq -c '.routing_profiles' "$EGRESS_MANAGER_STATE_FILE")
: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_REPLY_RULE_PRESENT=1
assert_success "unchanged routing can be reapplied" "$APPLY_SH"
unset EGRESS_MANAGER_TEST_REPLY_RULE_PRESENT
assert_str_equals "unchanged apply reuses profiles" "$BASELINE_PROFILES" "$(jq -c '.routing_profiles' "$EGRESS_MANAGER_STATE_FILE")"
assert_file_not_contains "unchanged apply recognizes the existing manual source rule" \
    "$EGRESS_MANAGER_TEST_LOG" 'rule add priority 19999'
assert_file_not_contains "unchanged apply never flushes a live table" "$EGRESS_MANAGER_TEST_LOG" 'route flush'
assert_file_not_contains "unchanged apply never flushes the manual reply table" \
    "$EGRESS_MANAGER_TEST_LOG" 'route flush table 100'
uci -q set egress-manager.special.enabled=0
uci -q set egress-manager.special_fallback.enabled=0
uci -q set egress-manager.special_block.enabled=0
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "removed Group keeps old connection profiles" "$APPLY_SH"
assert_str_equals "old profiles remain until cleanup" "$BASELINE_PROFILES" "$(jq -c '.routing_profiles' "$EGRESS_MANAGER_STATE_FILE")"
uci -q set egress-manager.global.block_ingress_ipv6=1
: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_REPLY_RULE_PRESENT=1
assert_success "block_ingress_ipv6 applies cleanly on inet table" "$APPLY_SH"
unset EGRESS_MANAGER_TEST_REPLY_RULE_PRESENT
assert_file_contains "block_ingress_ipv6 rejects global IPv6 from ingress interfaces" \
    "$EGRESS_MANAGER_TEST_NFT_BATCH" \
    'mangle_forward iifname { "br-lan", "client0", "dev_wan" } meta nfproto ipv6 ip6 daddr 2000::/3 reject with icmpx type no-route'
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "cleanup removes profiles" "$CLEANUP_SH"
assert_file_contains "cleanup removes masked rules" "$EGRESS_MANAGER_TEST_LOG" "fwmark $DEFAULT_MARK/$MASK"
assert_file_contains "cleanup marks state disabled" "$EGRESS_MANAGER_STATE_FILE" '"enabled":false'
cleanup_group_routing_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
