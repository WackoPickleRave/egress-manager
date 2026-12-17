#!/bin/bash
# Behavioral contract for globally shared Egress health and Group selection.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "shared Egress group health"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
HEALTH_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/health.sh"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
MODEL_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/model.sh"
INIT_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/init.d/egress-manager"
WAN_HEALTH_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/wan-health.sh"

assert_file_exists "group health implementation exists" "$HEALTH_SH"
if [ ! -f "$HEALTH_SH" ]; then
    [ "$TESTS_FAILED" -eq 0 ]
    exit $?
fi

assert_file_contains "legacy health command delegates to group health" "$WAN_HEALTH_SH" \
    'EGRESS_MANAGER_HEALTH_SH'
assert_file_contains "init always starts group health daemon" "$INIT_SH" \
    'procd_set_param command /usr/lib/egress-manager/health.sh daemon'
assert_file_not_contains "init no longer reads removed health toggle" "$INIT_SH" \
    'wan_health_enabled'
assert_file_contains "health default check targets the Egress gateway" \
    "$HEALTH_SH" '{gateway}'
assert_file_contains "connect delay is only considered for an inactive network" \
    "$HEALTH_SH" 'if [ -z "$device" ]; then'

HEALTH_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export PATH="$HEALTH_TEST_DIR/bin:$PROJECT_DIR/tests/mocks:$PATH"
export UCI_CONFIG_DIR="$HEALTH_TEST_DIR/config"
export EGRESS_MANAGER_CONFIG_NAME="egress-manager"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_MODEL_SH="$MODEL_SH"
export EGRESS_MANAGER_HEALTH_LOCK_FILE="$HEALTH_TEST_DIR/run/health.lock"
export EGRESS_MANAGER_STATE_FILE="$HEALTH_TEST_DIR/run/state.json"
export EGRESS_MANAGER_EGRESS_STATE_FILE="$HEALTH_TEST_DIR/run/egresses.json"
export EGRESS_MANAGER_GROUP_STATE_FILE="$HEALTH_TEST_DIR/run/groups.json"
export EGRESS_MANAGER_PROBE_LOCK_PREFIX="$HEALTH_TEST_DIR/run/probe"
export EGRESS_MANAGER_APPLY_SH="$HEALTH_TEST_DIR/bin/apply.sh"
export EGRESS_MANAGER_NFT_BIN="$HEALTH_TEST_DIR/bin/nft"
export EGRESS_MANAGER_IP_BIN="$HEALTH_TEST_DIR/bin/ip"
export EGRESS_MANAGER_TEST_LOG="$HEALTH_TEST_DIR/actions.log"
mkdir -p "$HEALTH_TEST_DIR/bin" "$UCI_CONFIG_DIR" "$HEALTH_TEST_DIR/run"

cleanup_group_health_test() {
    rm -rf "$HEALTH_TEST_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
    unset EGRESS_MANAGER_STATE_FILE EGRESS_MANAGER_PROBE_LOCK_PREFIX \
        EGRESS_MANAGER_NFT_BIN EGRESS_MANAGER_IP_BIN \
        EGRESS_MANAGER_TEST_KERNEL_INTACT EGRESS_MANAGER_TEST_FAIL_PRIMARY \
        EGRESS_MANAGER_TEST_MISSING_PRIMARY
}
trap cleanup_group_health_test EXIT

cat > "$HEALTH_TEST_DIR/bin/flock" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$HEALTH_TEST_DIR/bin/sleep" <<'EOF'
#!/bin/sh
echo "sleep $*" >> "$EGRESS_MANAGER_TEST_LOG"
EOF
cat > "$HEALTH_TEST_DIR/bin/logger" <<'EOF'
#!/bin/sh
printf 'logger %s\n' "$*" >> "$EGRESS_MANAGER_TEST_LOG"
EOF
cat > "$HEALTH_TEST_DIR/bin/ifup" <<'EOF'
#!/bin/sh
echo "ifup $*" >> "$EGRESS_MANAGER_TEST_LOG"
exit 0
EOF
cat > "$HEALTH_TEST_DIR/bin/ifdown" <<'EOF'
#!/bin/sh
echo "ifdown $*" >> "$EGRESS_MANAGER_TEST_LOG"
exit 0
EOF
cat > "$HEALTH_TEST_DIR/bin/nft" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$HEALTH_TEST_DIR/bin/ip" <<'EOF'
#!/bin/sh
case "$*" in
    "-4 rule list priority 10000")
        [ "${EGRESS_MANAGER_TEST_KERNEL_INTACT:-0}" = "1" ] && \
            echo '10000: from all fwmark 0x100/0xffff lookup 100'
        exit 0
        ;;
    "-4 route show table 100")
        [ "${EGRESS_MANAGER_TEST_KERNEL_INTACT:-0}" = "1" ] && \
            echo 'default via 192.0.2.2 dev dev_primary'
        exit 0
        ;;
    "-o link show dev dev_p2p")
        echo '10: dev_p2p: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1420 state UNKNOWN'
        exit 0
        ;;
    "link show dev dev_primary")
        [ "${EGRESS_MANAGER_TEST_MISSING_PRIMARY:-0}" = "1" ] && exit 1
        exit 0
        ;;
    "-4 -o addr show dev dev_primary scope global")
        printf '2: dev_primary inet %s/24 brd 192.0.2.255 scope global dev_primary\n' \
            "${EGRESS_MANAGER_TEST_WAN_ADDRESS:-192.0.2.20}"
        exit 0
        ;;
    "-4 route show default dev dev_shared") gateway=192.0.2.1; device=dev_shared ;;
    "-4 route show default dev dev_primary")
        gateway="${EGRESS_MANAGER_TEST_WAN_GATEWAY:-192.0.2.2}"
        device=dev_primary
        ;;
    "-4 route show default dev dev_secondary") gateway=192.0.2.3; device=dev_secondary ;;
    "-4 route show default dev dev_standby") gateway=192.0.2.4; device=dev_standby ;;
    "-4 route show default dev dev_solo") gateway=192.0.2.5; device=dev_solo ;;
    "-4 route show default dev dev_unassigned") gateway=192.0.2.6; device=dev_unassigned ;;
    *) exit 0 ;;
esac
printf 'default via %s dev %s\n' "$gateway" "$device"
EOF
cat > "$HEALTH_TEST_DIR/bin/ubus" <<'EOF'
#!/bin/sh
network=${3#network.interface.}
case "$network" in
    net_shared) device=dev_shared ;;
    net_primary)
        [ "${EGRESS_MANAGER_TEST_MISSING_PRIMARY:-0}" = "1" ] && exit 1
        device=dev_primary
        ;;
    net_secondary) device=dev_secondary ;;
    net_standby) device=dev_standby ;;
    net_solo) device=dev_solo ;;
    net_unassigned) device=dev_unassigned ;;
    net_disabled) device=dev_disabled ;;
    net_p2p) device=dev_p2p ;;
    *) exit 1 ;;
esac
printf '{"l3_device":"%s"}\n' "$device"
EOF
cat > "$HEALTH_TEST_DIR/bin/check-egress" <<'EOF'
#!/bin/sh
echo "check $*" >> "$EGRESS_MANAGER_TEST_LOG"
[ "$1" = "primary" ] && [ "${EGRESS_MANAGER_TEST_FAIL_PRIMARY:-0}" = "1" ] && exit 1
[ "${EGRESS_MANAGER_TEST_ALL_OFFLINE:-0}" != "1" ] && [ "$4" = "ok" ]
EOF
cat > "$EGRESS_MANAGER_APPLY_SH" <<'EOF'
#!/bin/sh
echo "apply" >> "$EGRESS_MANAGER_TEST_LOG"
exit 0
EOF
chmod +x "$HEALTH_TEST_DIR/bin/"*

cat > "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'
config global 'global'
    option enabled '1'
    option schema_version '2'
    option default_group 'group_one'
    option wan_reply_device 'dev_primary'
    option wan_reply_table '100'
    option health_interval '60'
    option connect_delay '0'
    option mark_base '0x100'
    option mark_mask '0x0000ffff'
    option rt_table_base '100'
    option mark_rule_priority_base '10000'
    list ingress_interface 'br-lan'

config egress 'shared'
    option enabled '1'
    option network 'net_shared'
    option check_cmd 'check-egress shared {device} {gateway} fail'
config egress 'primary'
    option enabled '1'
    option network 'net_primary'
    option check_cmd 'check-egress primary {device} {gateway} ok'
config egress 'secondary'
    option enabled '1'
    option network 'net_secondary'
    option check_cmd 'check-egress secondary {device} {gateway} ok'
config egress 'standby'
    option enabled '1'
    option network 'net_standby'
    option check_cmd 'check-egress standby {device} {gateway} ok'
config egress 'solo'
    option enabled '1'
    option network 'net_solo'
    option check_cmd 'check-egress solo {device} {gateway} fail'
config egress 'unassigned'
    option enabled '1'
    option network 'net_unassigned'
    option check_cmd 'check-egress unassigned {device} {gateway} ok'
config egress 'external_missing'
    option enabled '1'
    option network 'net_external_missing'
    option externally_managed '1'
    option check_cmd 'check-egress external_missing {device} {gateway} ok'
config egress 'managed_missing'
    option enabled '1'
    option network 'net_managed_missing'
    option externally_managed '0'
    option check_cmd 'check-egress managed_missing {device} {gateway} ok'
config egress 'unassigned_managed'
    option enabled '1'
    option network 'net_unassigned_managed'
    option externally_managed '0'
    option check_cmd 'check-egress unassigned_managed {device} {gateway} ok'
config egress 'disabled'
    option enabled '0'
    option network 'net_disabled'
    option check_cmd 'check-egress disabled {device} {gateway} ok'

config group 'group_one'
    option enabled '1'
    option routing_id '1'
config group 'group_two'
    option enabled '1'
    option routing_id '2'
config group 'group_solo'
    option enabled '1'
    option routing_id '3'
config group 'group_shared_only'
    option enabled '1'
    option routing_id '4'
config group 'group_disabled_only'
    option enabled '1'
    option routing_id '5'

config group_member 'one_shared'
    option group 'group_one'
    option egress 'shared'
    option priority '10'
config group_member 'one_primary'
    option group 'group_one'
    option egress 'primary'
    option priority '20'
config group_member 'one_standby'
    option group 'group_one'
    option egress 'standby'
    option priority '30'
config group_member 'one_managed'
    option group 'group_one'
    option egress 'managed_missing'
    option priority '40'
config group_member 'two_secondary'
    option group 'group_two'
    option egress 'secondary'
    option priority '10'
config group_member 'two_shared'
    option group 'group_two'
    option egress 'shared'
    option priority '20'
config group_member 'solo_only'
    option group 'group_solo'
    option egress 'solo'
    option priority '10'
config group_member 'shared_only'
    option group 'group_shared_only'
    option egress 'shared'
    option priority '10'
config group_member 'disabled_only'
    option group 'group_disabled_only'
    option egress 'disabled'
    option priority '10'
UCIEOF

: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "one health cycle succeeds with unavailable non-default group" "$HEALTH_SH" once
assert_file_exists "health writes global Egress state" "$EGRESS_MANAGER_EGRESS_STATE_FILE"
assert_file_contains "Egress runtime records its last check" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"last_check"'
assert_file_not_contains "Egress runtime has no reply-routing signature" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"routing_signature"'
assert_file_exists "health writes Group selection state" "$EGRESS_MANAGER_GROUP_STATE_FILE"
assert_equals "shared Egress is checked once globally" "1" \
    "$(grep -c '^check shared ' "$EGRESS_MANAGER_TEST_LOG")"
assert_file_contains "health command receives the interface gateway" \
    "$EGRESS_MANAGER_TEST_LOG" 'check primary dev_primary 192.0.2.2 ok'
assert_equals "single-member Egress is checked" "1" \
    "$(grep -c '^check solo ' "$EGRESS_MANAGER_TEST_LOG")"
assert_equals "enabled unassigned Egress is checked" "1" \
    "$(grep -c '^check unassigned ' "$EGRESS_MANAGER_TEST_LOG")"
assert_file_contains "Egress runtime records its gateway" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"gateway":"192.0.2.2"'
assert_file_contains "externally managed unavailable Egress reports ownership constraint" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" \
    '"external_missing":{"status":"offline","network":"net_external_missing","device":"","gateway":"","last_check"'
assert_file_contains "externally managed unavailable Egress explains why it was not activated" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" \
    '"error":"device unavailable; interface is externally managed"'
assert_file_not_contains "externally managed unavailable Egress is never brought up" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifup net_external_missing'
assert_file_contains "manager-controlled assigned unavailable Egress may be brought up" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifup net_managed_missing'
assert_file_not_contains "unassigned manager-controlled Egress is never brought up" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifup net_unassigned_managed'
assert_file_contains "unassigned manager-controlled Egress explains why it was not activated" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"error":"device unavailable; egress is unassigned"'
assert_file_contains "shared Egress records global offline status" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"shared":{"status":"offline"'
assert_file_contains "first Group selects its lower available membership priority" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_one":{"status":"online","egress":"primary"'
assert_file_contains "second Group evaluates its own membership priority" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_two":{"status":"online","egress":"secondary"'
assert_file_contains "failed single-member Group is offline" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_solo":{"status":"offline","egress":""'
assert_file_contains "shared offline Egress is unavailable in every Group" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_shared_only":{"status":"offline","egress":""'
assert_file_not_contains "disabled Egress is omitted from runtime checks" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"disabled":'
assert_file_contains "Group with only disabled Egresses is represented offline" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_disabled_only":{"status":"offline","egress":""'
assert_file_not_contains "selected network union keeps primary active" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown net_primary'
assert_file_not_contains "selected network union keeps secondary active" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown net_secondary'
assert_file_not_contains "health cycles keep failed and standby Egress networks up" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown '
assert_equals "all Group selections reconcile through one apply" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"

assert_success "unchanged Group selection completes" "$HEALTH_SH" once
assert_equals "unchanged Group selection does not reapply" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"
assert_equals "failed Egress is checked again on the next cycle" "2" \
    "$(grep -c '^check shared ' "$EGRESS_MANAGER_TEST_LOG")"
assert_file_not_contains "a failed check never deactivates its network" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown '

export EGRESS_MANAGER_TEST_WAN_ADDRESS=192.0.2.21
assert_success "WAN reply address changes trigger routing reconciliation" "$HEALTH_SH" once
assert_equals "WAN reply address change reapplies routing once" "2" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"

: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_ALL_OFFLINE=1
assert_success "all-offline cycle retains the previous default Egress" \
    "$HEALTH_SH" once
assert_file_contains "retained default Egress is marked degraded" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_one":{"status":"degraded","egress":"primary"'
assert_file_contains "degraded default explains why it was retained" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" 'retaining last Egress primary'
assert_file_not_contains "all-offline failover does not deactivate a network" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown '

rm -f "$EGRESS_MANAGER_EGRESS_STATE_FILE" "$EGRESS_MANAGER_GROUP_STATE_FILE"
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "first all-offline cycle chooses the highest-priority default Egress" \
    "$HEALTH_SH" refresh
assert_file_contains "first-boot degraded default keeps the first configured member" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" \
    '"group_one":{"status":"degraded","egress":"shared"'
unset EGRESS_MANAGER_TEST_ALL_OFFLINE

: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "manual refresh evaluates health without applying rules" \
    "$HEALTH_SH" refresh
assert_equals "manual refresh checks shared Egress once" "1" \
    "$(grep -c '^check shared ' "$EGRESS_MANAGER_TEST_LOG")"
assert_equals "manual refresh leaves routing reconciliation to its caller" "0" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG" || true)"

: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "manual Apply refreshes health and then applies rules" \
    "$HEALTH_SH" apply
assert_equals "manual Apply checks shared Egress once" "1" \
    "$(grep -c '^check shared ' "$EGRESS_MANAGER_TEST_LOG")"
assert_equals "manual Apply reconciles routing once" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"

: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_HEALTH_FAIL_WRITE=1
assert_failure "manual Apply stops when health refresh cannot publish state" \
    "$HEALTH_SH" apply
unset EGRESS_MANAGER_HEALTH_FAIL_WRITE
assert_equals "failed manual refresh does not apply stale routing state" "0" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG" || true)"

EGRESS_BEFORE=$(cat "$EGRESS_MANAGER_EGRESS_STATE_FILE")
GROUP_BEFORE=$(cat "$EGRESS_MANAGER_GROUP_STATE_FILE")
export EGRESS_MANAGER_HEALTH_FAIL_WRITE=1
assert_failure "injected state write failure aborts cycle" "$HEALTH_SH" once
unset EGRESS_MANAGER_HEALTH_FAIL_WRITE
assert_str_equals "failed write preserves previous Egress state" "$EGRESS_BEFORE" \
    "$(cat "$EGRESS_MANAGER_EGRESS_STATE_FILE")"
assert_str_equals "failed write preserves previous Group state" "$GROUP_BEFORE" \
    "$(cat "$EGRESS_MANAGER_GROUP_STATE_FILE")"

export EGRESS_MANAGER_HEALTH_FAIL_GROUP_WRITE=1
assert_failure "second state rename failure aborts cycle" "$HEALTH_SH" once
unset EGRESS_MANAGER_HEALTH_FAIL_GROUP_WRITE
assert_str_equals "second rename failure rolls back Egress state" "$EGRESS_BEFORE" \
    "$(cat "$EGRESS_MANAGER_EGRESS_STATE_FILE")"
assert_str_equals "second rename failure preserves Group state" "$GROUP_BEFORE" \
    "$(cat "$EGRESS_MANAGER_GROUP_STATE_FILE")"

assert_file_contains "Group state tracks the selected reply device routing signature" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"wan_reply_signature":"'

# CRIT-05: wiped kernel routing state triggers reapply even when Group selections are unchanged.
cat > "$EGRESS_MANAGER_STATE_FILE" <<'EOF'
{"enabled":true,"nft_family":"inet","nft_table":"egress_manager","mark_mask":65535,"owned_rows":["__profile_test|256/65535|100|10000"],"source_reply_rows":[],"source_reply_tables":[]}
EOF
: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_KERNEL_INTACT=1
assert_success "intact kernel state does not trigger reapply" "$HEALTH_SH" once
assert_equals "intact kernel state skips apply" "0" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG" || true)"
: > "$EGRESS_MANAGER_TEST_LOG"
export EGRESS_MANAGER_TEST_KERNEL_INTACT=0
assert_success "missing kernel route triggers reapply" "$HEALTH_SH" once
assert_equals "missing kernel route reapplies once" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG" || true)"
unset EGRESS_MANAGER_TEST_KERNEL_INTACT
rm -f "$EGRESS_MANAGER_STATE_FILE"

# CRIT-07: P2P egress probes configured probe_target and expands {target}.
uci -q set egress-manager.global.probe_target='1.1.1.1'
uci -q set egress-manager.p2p_tun='egress'
uci -q set egress-manager.p2p_tun.enabled='1'
uci -q set egress-manager.p2p_tun.network='net_p2p'
uci -q set egress-manager.p2p_tun.check_cmd='check-egress p2p {device} {gateway} ok {target}'
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "P2P egress health cycle completes with probe_target" "$HEALTH_SH" refresh
assert_file_contains "P2P egress substitutes probe_target for {gateway} and {target}" \
    "$EGRESS_MANAGER_TEST_LOG" 'check p2p dev_p2p 1.1.1.1 ok 1.1.1.1'
assert_file_contains "P2P egress reaches online status" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"p2p_tun":{"status":"online"'
uci -q set egress-manager.p2p_tun.probe_target='9.9.9.9'
: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "P2P egress health cycle honors per-egress probe_target" "$HEALTH_SH" refresh
assert_file_contains "per-egress probe_target overrides global probe_target" \
    "$EGRESS_MANAGER_TEST_LOG" 'check p2p dev_p2p 9.9.9.9 ok 9.9.9.9'
uci -q delete egress-manager.p2p_tun
uci -q delete egress-manager.global.probe_target

# CRIT-02: fail_threshold and recover_threshold hysteresis prevent single-cycle flapping.
assert_success "baseline state resets before hysteresis check" "$HEALTH_SH" refresh
export EGRESS_MANAGER_TEST_FAIL_PRIMARY=1
assert_success "first failure below fail_threshold stays online" \
    env EGRESS_MANAGER_FAIL_THRESHOLD=2 "$HEALTH_SH" refresh
assert_file_contains "first failure keeps primary online with threshold counter" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"error":"check command failed (1/2)"'
assert_file_contains "first failure keeps group_one on primary" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"primary"'
assert_success "second consecutive failure crosses fail_threshold" \
    env EGRESS_MANAGER_FAIL_THRESHOLD=2 "$HEALTH_SH" refresh
assert_file_contains "second failure marks primary offline" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"primary":{"status":"offline"'
assert_file_contains "second failure fails group_one over to standby" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"standby"'
unset EGRESS_MANAGER_TEST_FAIL_PRIMARY
assert_success "first recovery pass below recover_threshold keeps standby" \
    env EGRESS_MANAGER_RECOVER_THRESHOLD=2 "$HEALTH_SH" refresh
assert_file_contains "first recovery pass records ok_count 1" \
    "$EGRESS_MANAGER_EGRESS_STATE_FILE" '"primary":{"status":"online"'
assert_file_contains "first recovery pass keeps group_one on standby" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"standby"'
assert_success "second consecutive recovery pass triggers failback" \
    env EGRESS_MANAGER_RECOVER_THRESHOLD=2 "$HEALTH_SH" refresh
assert_file_contains "second recovery pass fails group_one back to primary" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"primary"'

# Interactive refresh defaults recover_threshold to 1 for immediate manual recovery.
export EGRESS_MANAGER_TEST_FAIL_PRIMARY=1
assert_success "interactive failure moves group_one to standby" "$HEALTH_SH" refresh
assert_file_contains "interactive failure selects standby" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"standby"'
unset EGRESS_MANAGER_TEST_FAIL_PRIMARY
assert_success "interactive refresh recovers immediately on first pass" "$HEALTH_SH" refresh
assert_file_contains "interactive recovery fails group_one back to primary immediately" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"online","egress":"primary"'

# HIGH-07: missing previous default device falls through instead of retaining a vanished link.
export EGRESS_MANAGER_TEST_ALL_OFFLINE=1
export EGRESS_MANAGER_TEST_MISSING_PRIMARY=1
assert_success "degraded default falls through when previous device disappears" \
    "$HEALTH_SH" refresh
assert_file_contains "vanished previous default device selects next member with a device" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" '"group_one":{"status":"degraded","egress":"shared"'
assert_file_contains "vanished previous default reports highest-priority fallback" \
    "$EGRESS_MANAGER_GROUP_STATE_FILE" 'using highest-priority Egress shared'
unset EGRESS_MANAGER_TEST_MISSING_PRIMARY EGRESS_MANAGER_TEST_ALL_OFFLINE

: > "$EGRESS_MANAGER_TEST_LOG"
assert_success "deactivation respects per-Egress interface ownership" \
    "$HEALTH_SH" deactivate
assert_file_not_contains "deactivation leaves externally managed WAN-like networks up" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown net_primary'
assert_file_not_contains "deactivation leaves unavailable externally managed networks alone" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown net_external_missing'
assert_file_contains "deactivation may stop manager-controlled networks" \
    "$EGRESS_MANAGER_TEST_LOG" 'ifdown net_managed_missing'

sed '/list ingress_interface/d' "$UCI_CONFIG_DIR/egress-manager" \
    > "$UCI_CONFIG_DIR/egress-manager.invalid"
mv "$UCI_CONFIG_DIR/egress-manager.invalid" "$UCI_CONFIG_DIR/egress-manager"
: > "$EGRESS_MANAGER_TEST_LOG"
assert_failure "invalid model aborts the health cycle" "$HEALTH_SH" once
assert_file_contains "failed health cycle is recorded in the system log" \
    "$EGRESS_MANAGER_TEST_LOG" 'health.sh: health cycle failed'

cleanup_group_health_test
unset EGRESS_MANAGER_TEST_WAN_ADDRESS
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
