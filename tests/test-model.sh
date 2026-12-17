#!/bin/bash
# Behavioral tests for the Egress/Group configuration model.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
. "$TEST_LIB"

suite_start "Egress group model"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
MODEL_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/model.sh"
MODEL_TEST_DIR=$(mktemp -d)
export UCI_CONFIG_DIR="$MODEL_TEST_DIR/config"
export PATH="$PROJECT_DIR/tests/mocks:$PATH"
export EGRESS_MANAGER_CONFIG_NAME="egress-manager"
mkdir -p "$UCI_CONFIG_DIR"

cleanup_model_test() {
    rm -rf "$MODEL_TEST_DIR"
}
trap cleanup_model_test EXIT

write_valid_model() {
    cat > "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'
config global 'global'
    option enabled '1'
    option default_group 'direct'
    option wan_reply_device 'eth0'
    option wan_reply_table 'wan_direct'
    option mark_base '0x100'
    option mark_mask '0x0000ffff'
    option rt_table_base '100'
    option mark_rule_priority_base '10000'
    option health_interval '60'
    list ingress_interface 'br-lan'

config egress 'wan'
    option enabled '1'
    option network 'wan'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'

config egress 'vpn'
    option enabled '1'
    option network 'vpn'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'
    option connect_delay '3'
    option externally_managed '0'

config group 'direct'
    option enabled '1'
    option routing_id '1'

config group 'mixed'
    option enabled '1'
    option routing_id '2'

config group_member 'direct_wan'
    option group 'direct'
    option egress 'wan'
    option priority '10'

config group_member 'mixed_vpn'
    option group 'mixed'
    option egress 'vpn'
    option priority '10'

config group_member 'mixed_wan'
    option group 'mixed'
    option egress 'wan'
    option priority '20'

config list 'ru'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option group 'direct'
    option fallback_default '1'
    option path '/etc/egress-manager/ru.zone'

UCIEOF

}

replace_config_line() {
    local old_line="$1"
    local new_line="$2"
    awk -v old="$old_line" -v new="$new_line" '
        !done && $0 == old { print new; done=1; next }
        { print }
    ' "$UCI_CONFIG_DIR/egress-manager" > "$UCI_CONFIG_DIR/egress-manager.tmp" &&
        mv "$UCI_CONFIG_DIR/egress-manager.tmp" "$UCI_CONFIG_DIR/egress-manager"
}

replace_section_line() {
    local section_type="$1"
    local section_id="$2"
    local old_line="$3"
    local new_line="$4"
    awk -v header="config $section_type '$section_id'" -v old="$old_line" -v new="$new_line" '
        /^config / { in_target=($0 == header) }
        in_target && !done && $0 == old { print new; done=1; next }
        { print }
    ' "$UCI_CONFIG_DIR/egress-manager" > "$UCI_CONFIG_DIR/egress-manager.tmp" &&
        mv "$UCI_CONFIG_DIR/egress-manager.tmp" "$UCI_CONFIG_DIR/egress-manager"
}

if [ ! -f "$MODEL_SH" ]; then
    fail "model implementation exists" "file not found: $MODEL_SH"
    exit 1
fi

# shellcheck disable=SC1090
. "$COMMON_SH"
# shellcheck disable=SC1090
. "$MODEL_SH"

assert_output "hexadecimal mark base parses to decimal" "256" parse_uint "0x100"
assert_output "decimal integer remains decimal" "10000" parse_uint "10000"
assert_failure "negative integer is rejected" parse_uint "-1"
assert_failure "malformed hexadecimal integer is rejected" parse_uint "0xgg"
assert_failure "partially malformed hexadecimal integer is rejected safely" parse_uint "0x1g"

write_valid_model
VALID_OUT="$MODEL_TEST_DIR/valid"
assert_success "valid shared-egress model passes" validate_model "$VALID_OUT"
assert_file_contains "service reload preflights the complete model" \
    "$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/init.d/egress-manager" \
    '/usr/lib/egress-manager/model.sh'
assert_file_contains "first group derives stable identifiers" "$VALID_OUT/groups" \
    "direct|1|256|100|10000|1"
assert_file_contains "second group derives stable identifiers" "$VALID_OUT/groups" \
    "mixed|2|257|101|10001|1"
assert_file_contains "shared egress appears in direct group" "$VALID_OUT/members" \
    "direct|wan|10"
assert_file_contains "shared egress appears in mixed group" "$VALID_OUT/members" \
    "mixed|wan|20"
assert_file_contains "list relationship is normalized" "$VALID_OUT/lists" \
    "ru|direct|1|local|ip|1"
assert_file_contains "missing interface ownership defaults to externally managed" \
    "$VALID_OUT/egresses" \
    'wan|wan|10|1|1|ping -I {device} -c 1 -W 2 8.8.8.8'
assert_file_contains "manager-controlled interface ownership is normalized" \
    "$VALID_OUT/egresses" \
    'vpn|vpn|3|1|0|ping -I {device} -c 1 -W 2 8.8.8.8'
assert_file_contains "manual WAN reply routing is normalized" \
    "$VALID_OUT/wan_reply" 'eth0|wan_direct'

write_valid_model
uci -q delete egress-manager.global.wan_reply_device
uci -q delete egress-manager.global.wan_reply_table
DISABLED_REPLY_OUT="$MODEL_TEST_DIR/disabled-wan-reply"
assert_success "omitting both manual WAN reply values disables the rule" \
    validate_model "$DISABLED_REPLY_OUT"
assert_failure "disabled manual WAN reply output is empty" test -s "$DISABLED_REPLY_OUT/wan_reply"

write_valid_model
uci -q delete egress-manager.global.mark_base
uci -q delete egress-manager.global.mark_mask
uci -q delete egress-manager.global.rt_table_base
uci -q delete egress-manager.global.mark_rule_priority_base
DEFAULTS_OUT="$MODEL_TEST_DIR/defaults"
assert_success "missing routing identifiers use low-collision defaults" \
    validate_model "$DEFAULTS_OUT"
assert_file_contains "default Group uses low-collision routing identifiers" \
    "$DEFAULTS_OUT/groups" "direct|1|268435456|40000|20000|1"

assert_model_failure() {
    local name="$1"
    local expected="$2"
    local output_dir="$MODEL_TEST_DIR/invalid"
    local output
    rm -rf "$output_dir"
    output=$(validate_model "$output_dir" 2>&1)
    local rc=$?
    if [ "$rc" -ne 0 ] && printf '%s\n' "$output" | grep -qF "$expected"; then
        pass "$name"
    else
        fail "$name" "rc=$rc output=$output"
    fi
}

write_valid_model
replace_config_line "    option default_group 'direct'" "    option default_group 'missing'"
assert_model_failure "missing default group is rejected" "default group"

write_valid_model
replace_section_line group direct "    option enabled '1'" "    option enabled '0'"
assert_model_failure "disabled default group is rejected" "default group"

write_valid_model
cat >> "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'

config group 'empty'
    option enabled '1'
    option routing_id '3'
UCIEOF
EMPTY_OUT="$MODEL_TEST_DIR/empty"
assert_success "enabled non-default Group may have no enabled members" \
    validate_model "$EMPTY_OUT"
assert_file_contains "empty Group remains in the normalized routing model" \
    "$EMPTY_OUT/groups" "empty|3|258|102|10002|1"
assert_file_not_contains "empty Group has no normalized memberships" \
    "$EMPTY_OUT/members" "empty|"

write_valid_model
replace_section_line egress wan "    option enabled '1'" "    option enabled '0'"
DEFAULT_EMPTY_OUT="$MODEL_TEST_DIR/default-empty"
assert_success "default Group availability is decided by runtime health" \
    validate_model "$DEFAULT_EMPTY_OUT"
assert_file_not_contains "disabled default Egress is not an enabled membership" \
    "$DEFAULT_EMPTY_OUT/members" "direct|wan|"

write_valid_model
uci -q delete egress-manager.wan.check_cmd
DEFAULT_CHECK_OUT="$MODEL_TEST_DIR/default-check"
assert_success "missing Check Command uses the Egress gateway default" \
    validate_model "$DEFAULT_CHECK_OUT"
assert_file_contains "normalized default Check Command targets the gateway" \
    "$DEFAULT_CHECK_OUT/egresses" \
    'wan|wan|10|1|1|ping -I {device} -c 1 -W 2 {gateway}'

PIPE_CHECK='ping -I {device} -c 1 {gateway} | grep -q ttl || exit 1'
uci -q set egress-manager.wan.check_cmd="$PIPE_CHECK"
PIPE_CHECK_OUT="$MODEL_TEST_DIR/pipe-check"
assert_success "Check Command containing pipes validates" validate_model "$PIPE_CHECK_OUT"
IFS='|' read -r _id _network _delay PIPE_ENABLED _managed PIPE_READ \
    < <(grep '^wan|' "$PIPE_CHECK_OUT/egresses")
assert_str_equals "piped Check Command is read back intact" "$PIPE_CHECK" "$PIPE_READ"
assert_str_equals "piped Check Command does not shift the enabled field" "1" "$PIPE_ENABLED"

write_valid_model
uci -q set egress-manager.wan.externally_managed=invalid
assert_model_failure "invalid external interface ownership is rejected" \
    "invalid externally_managed value"

write_valid_model
replace_section_line group_member mixed_vpn "    option egress 'vpn'" "    option egress 'unknown'"
assert_model_failure "unknown egress reference is rejected" "unknown egress"

write_valid_model
cat >> "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'

config group_member 'mixed_wan_duplicate'
    option group 'mixed'
    option egress 'wan'
    option priority '30'
UCIEOF
assert_model_failure "duplicate egress in one group is rejected" "duplicate egress"

write_valid_model
replace_section_line group mixed "    option routing_id '2'" "    option routing_id '1'"
assert_model_failure "duplicate routing id is rejected" "duplicate routing_id"

write_valid_model
replace_section_line egress wan \
    "    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'" \
    "    option check_cmd 'ping -c 1 -W 2 8.8.8.8'"
assert_model_failure "check command without device token is rejected" "{device}"

write_valid_model
replace_config_line "    option mark_base '0x100'" "    option mark_base '0'"
assert_model_failure "zero derived mark is rejected" "mark"

write_valid_model
replace_config_line "    option mark_base '0x100'" "    option mark_base '0xffff'"
assert_model_failure "mark overflow within mark_mask is rejected" "overflow"

write_valid_model
replace_config_line "    option mark_base '0x100'" "    option mark_base '0x10000'"
assert_model_failure "mark base outside mark_mask is rejected" "mark base must fit inside mark_mask"

write_valid_model
uci -q set egress-manager.global.mark_mask='0xffffffff'
uci -q set egress-manager.global.mark_base='0x80000000'
HIGH_MARK_OUT="$MODEL_TEST_DIR/high-mark"
assert_success "full 32-bit unsigned mark_mask and high mark_base validate" \
    validate_model "$HIGH_MARK_OUT"

write_valid_model
uci -q set egress-manager.vpn.probe_target='9.9.9.9'
PROBE_TARGET_OUT="$MODEL_TEST_DIR/probe-target"
assert_success "valid per-egress probe_target passes validation" \
    validate_model "$PROBE_TARGET_OUT"

write_valid_model
uci -q set egress-manager.vpn.probe_target='9.9.9.0/24'
assert_model_failure "CIDR per-egress probe_target is rejected" "invalid probe_target"

write_valid_model
replace_config_line "    option mark_mask '0x0000ffff'" "    option mark_mask '0x10100000'"
assert_model_failure "non-contiguous mark_mask is rejected" "contiguous bitmask"

write_valid_model
replace_config_line "    option rt_table_base '100'" "    option rt_table_base '254'"
assert_model_failure "reserved routing table base is rejected" "must not be 0, 253, 254, 255"

write_valid_model
uci -q set egress-manager.global.block_ingress_ipv6='1'
uci -q set egress-manager.global.nft_table='ip egress_manager'
assert_model_failure "block_ingress_ipv6 requires inet nft_table family" \
    "block_ingress_ipv6 requires an inet nft_table family"

write_valid_model
replace_config_line "    option health_interval '60'" "    option health_interval '0'"
assert_model_failure "zero health interval is rejected" "health interval must be positive"

write_valid_model
uci -q delete egress-manager.global.wan_reply_table
assert_model_failure "manual WAN reply values must be configured together" "WAN reply device and table must be configured together"

write_valid_model
uci -q set egress-manager.global.wan_reply_device='bad device'
assert_model_failure "unsafe WAN reply device is rejected" "invalid WAN reply device"

write_valid_model
uci -q set egress-manager.global.wan_reply_table='bad table'
assert_model_failure "unsafe manual WAN reply table is rejected" "invalid WAN reply table"

write_valid_model
uci -q set egress-manager.global.wan_reply_table='main'
assert_model_failure "main table cannot be used for manual WAN replies" "reserved WAN reply table"

write_valid_model
uci -q set egress-manager.global.mark_rule_priority_base='1'
assert_model_failure "WAN reply priority requires room before Group rules" "rule priority base must be greater than one"

write_valid_model
uci -q set egress-manager.global.mark_rule_priority_base='40000'
assert_model_failure "WAN reply priority must precede the main table" "rule priority base must not exceed 32765"

write_valid_model
uci -q set egress-manager.global.wan_reply_routing=invalid
uci -q set egress-manager.global.wan_reply_egress=missing
LEGACY_REPLY_OUT="$MODEL_TEST_DIR/legacy-wan-reply"
assert_success "removed WAN reply settings no longer affect the model" \
    validate_model "$LEGACY_REPLY_OUT"
assert_file_contains "legacy settings do not replace the manual reply rule" \
    "$LEGACY_REPLY_OUT/wan_reply" 'eth0|wan_direct'

[ "$TESTS_FAILED" -eq 0 ]
