#!/bin/bash
# Behavioral tests for transactional legacy-to-v2 UCI migration.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
. "$TEST_LIB"

suite_start "Egress Manager v2 migration"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
MODEL_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/model.sh"
MIGRATE_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/migrate.sh"
MIGRATION_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export UCI_CONFIG_DIR="$MIGRATION_TEST_DIR/config"
export PATH="$PROJECT_DIR/tests/mocks:$PATH"
export EGRESS_MANAGER_CONFIG_NAME="egress-manager"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_MODEL_SH="$MODEL_SH"
mkdir -p "$UCI_CONFIG_DIR" "$MIGRATION_TEST_DIR/lists"

cleanup_migration_test() {
    rm -rf "$MIGRATION_TEST_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
}
trap cleanup_migration_test EXIT

write_legacy_config() {
    cat > "$UCI_CONFIG_DIR/egress-manager" <<UCIEOF
config global 'global'
    option enabled '1'
    option mark '0x1'
    option rt_table '100'
    option mark_rule_priority '10000'
    option reply_rule_priority '10001'
    option nft_table 'inet egress_manager'
    option set_name 'egress_manager_v4'
    list incoming_interface 'br-lan'
    list incoming_interface 'tun-in'
    option auto_update '1'
    option update_hour '4'
    option wan_health_enabled '1'
    option wan_health_interval '45'
    option wan_connect_delay '7'

config wan 'primary'
    option enabled '1'
    option network 'wan'
    option priority '10'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'

config wan 'backup'
    option enabled '1'
    option network 'vpn'
    option priority '20'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'
    option connect_delay '2'

config list 'ru'
    option name 'Russian IPs'
    option type 'local'
    option path '/etc/egress-manager/ru.zone'
    option enabled '1'
    list wan 'wan'

config list 'steam'
    option name 'Steam'
    option type 'inline'
    option enabled '0'
    list wan 'vpn'
UCIEOF
    printf '203.0.113.0/24\n' > "$MIGRATION_TEST_DIR/lists/steam.zone"
}

write_v2_config_with_joined_ingress() {
    cat > "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'
config global 'global'
    option enabled '1'
    option schema_version '2'
    option default_group 'direct'
    option mark_base '0x100'
    option rt_table_base '100'
    option mark_rule_priority_base '10000'
    option health_interval '60'
    option connect_delay '10'
    option wan_reply_zone 'wan'
    option wan_reply_ip '192.0.2.10'
    option wan_reply_table '100'
    option wan_reply_rule_priority '32000'
    list ingress_interface 'WireguardServer br-lan'

config egress 'wan'
    option name 'WAN'
    option enabled '1'
    option network 'wan'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'

config group 'direct'
    option name 'Direct'
    option enabled '1'
    option routing_id '1'

config group_member 'direct_wan'
    option group 'direct'
    option egress 'wan'
    option priority '100'

UCIEOF
}

write_v2_config_with_anonymous_sections() {
    cat > "$UCI_CONFIG_DIR/egress-manager" <<'UCIEOF'
config global 'global'
    option enabled '1'
    option schema_version '2'
    option default_group 'cfg000002'
    option mark_base '0x100'
    option rt_table_base '100'
    option mark_rule_priority_base '10000'
    option health_interval '60'
    option connect_delay '10'
    list ingress_interface 'br-lan'

config egress
    option name 'WAN'
    option enabled '1'
    option network 'wan'
    option check_cmd 'ping -I {device} -c 1 -W 2 8.8.8.8'

config group
    option name 'Direct'
    option enabled '1'
    option routing_id '1'

config group_member 'test'
    option group 'cfg000002'
    option egress 'cfg000001'
    option priority '100'
UCIEOF
}

if [ ! -f "$MIGRATE_SH" ]; then
    fail "migration implementation exists" "file not found: $MIGRATE_SH"
    exit 1
fi

# shellcheck disable=SC1090
. "$COMMON_SH"
# shellcheck disable=SC1090
. "$MODEL_SH"
# shellcheck disable=SC1090
. "$MIGRATE_SH"

write_legacy_config
INLINE_BEFORE=$(cat "$MIGRATION_TEST_DIR/lists/steam.zone")
assert_success "legacy configuration migrates" migrate_config

CONFIG="$UCI_CONFIG_DIR/egress-manager"
assert_file_contains "migration records schema version" "$CONFIG" "option schema_version '2'"
assert_file_contains "migration preserves old mark as base" "$CONFIG" "option mark_base '0x1'"
assert_file_contains "migration sets compatible mark_mask for legacy mark" "$CONFIG" \
    "option mark_mask '0x0000ffff'"
assert_file_contains "migration preserves old table as base" "$CONFIG" "option rt_table_base '100'"
assert_file_contains "migration preserves old priority as base" "$CONFIG" \
    "option mark_rule_priority_base '10000'"
assert_file_contains "migration renames health interval" "$CONFIG" "option health_interval '45'"
assert_file_contains "migration renames connect delay" "$CONFIG" "option connect_delay '7'"
assert_file_contains "migration creates WAN egress" "$CONFIG" "config egress 'egress_wan'"
assert_file_contains "migration creates VPN egress" "$CONFIG" "config egress 'egress_vpn'"
assert_file_contains "migration upgrades the legacy default Check Command" \
    "$CONFIG" "option check_cmd 'ping -I {device} -c 1 -W 2 {gateway}'"
assert_file_contains "migration creates priority group" "$CONFIG" "config group 'migrated_priority'"
assert_file_contains "migration preserves primary priority" "$CONFIG" "option priority '10'"
assert_file_contains "migration preserves backup priority" "$CONFIG" "option priority '20'"
assert_file_contains "migration converts list source type" "$CONFIG" "option source_type 'inline'"
assert_file_contains "migration defaults lists to IP content" "$CONFIG" "option content_type 'ip'"
assert_file_contains "migration enables default fallback" "$CONFIG" "option fallback_default '1'"
assert_file_contains "migration renames first ingress interface" "$CONFIG" \
    "list ingress_interface 'br-lan'"
assert_file_contains "migration renames second ingress interface" "$CONFIG" \
    "list ingress_interface 'tun-in'"
assert_file_not_contains "migration removes legacy health toggle" "$CONFIG" "wan_health_enabled"
assert_file_not_contains "migration removes legacy WAN sections" "$CONFIG" "config wan"
assert_file_not_contains "migration removes legacy List type" "$CONFIG" "option type "
assert_file_not_contains "migration removes legacy List WAN binding" "$CONFIG" "list wan "
assert_str_equals "migration preserves inline file bytes" "$INLINE_BEFORE" \
    "$(cat "$MIGRATION_TEST_DIR/lists/steam.zone")"
MIGRATED_MODEL="$MIGRATION_TEST_DIR/model-with-interface-ownership"
assert_success "migrated Egresses normalize as externally managed" \
    validate_model "$MIGRATED_MODEL"
assert_file_contains "legacy WAN defaults to externally managed ownership" \
    "$MIGRATED_MODEL/egresses" \
    'egress_wan|wan|7|1|1|ping -I {device} -c 1 -W 2 {gateway}'

MIGRATED_CHECKSUM=$(cksum "$CONFIG" | awk '{print $1 ":" $2}')
assert_success "repeated migration succeeds" migrate_config
assert_str_equals "repeated migration is idempotent" "$MIGRATED_CHECKSUM" \
    "$(cksum "$CONFIG" | awk '{print $1 ":" $2}')"

write_legacy_config
uci -q delete egress-manager.global.mark
uci -q delete egress-manager.global.rt_table
uci -q delete egress-manager.global.mark_rule_priority
assert_success "legacy configuration without routing identifiers migrates" migrate_config
assert_file_contains "migration uses the low-collision mark default" "$CONFIG" \
    "option mark_base '0x10000000'"
assert_file_contains "migration uses the low-collision table default" "$CONFIG" \
    "option rt_table_base '40000'"
assert_file_contains "migration uses the low-collision priority default" "$CONFIG" \
    "option mark_rule_priority_base '20000'"

write_v2_config_with_joined_ingress
assert_success "schema v2 joined ingress repair succeeds" migrate_config
assert_file_contains "schema v2 repair sets compatible mark_mask for legacy mark_base" \
    "$CONFIG" "option mark_mask '0x0000ffff'"
assert_file_contains "schema v2 repair restores first ingress item" \
    "$CONFIG" "list ingress_interface 'WireguardServer'"
assert_file_contains "schema v2 repair restores second ingress item" \
    "$CONFIG" "list ingress_interface 'br-lan'"
assert_file_not_contains "schema v2 repair removes joined ingress item" \
    "$CONFIG" "list ingress_interface 'WireguardServer br-lan'"
assert_file_contains "schema v2 repair upgrades the old default Check Command" \
    "$CONFIG" "option check_cmd 'ping -I {device} -c 1 -W 2 {gateway}'"
assert_file_not_contains "schema v2 repair removes automatic WAN reply zone" \
    "$CONFIG" "wan_reply_zone"
assert_file_not_contains "schema v2 repair removes obsolete manual WAN reply source" \
    "$CONFIG" "wan_reply_ip"
assert_file_not_contains "schema v2 repair removes obsolete manual WAN reply priority" \
    "$CONFIG" "wan_reply_rule_priority"
assert_file_not_contains "schema v2 repair disables an incomplete replacement reply route" \
    "$CONFIG" "wan_reply_table"

write_v2_config_with_joined_ingress
uci -q delete egress-manager.global.wan_reply_ip
assert_success "schema v2 repair clears orphaned wan_reply_table paired with wan_reply_zone" migrate_config
assert_file_not_contains "wan_reply_zone is removed without wan_reply_ip" "$CONFIG" "wan_reply_zone"
assert_file_not_contains "orphaned wan_reply_table is removed without wan_reply_ip" "$CONFIG" "wan_reply_table"

write_legacy_config
uci -q set egress-manager.global.wan_reply_zone='wan'
uci -q set egress-manager.global.wan_reply_table='100'
assert_success "legacy migration clears orphaned wan_reply_table paired with wan_reply_zone" migrate_config
assert_file_not_contains "legacy wan_reply_zone is removed" "$CONFIG" "wan_reply_zone"
assert_file_not_contains "legacy orphaned wan_reply_table is removed" "$CONFIG" "wan_reply_table"
write_v2_config_with_anonymous_sections
assert_success "schema v2 anonymous sections repair succeeds" migrate_config
assert_file_contains "anonymous Egress keeps its referenced id" \
    "$CONFIG" "config egress 'cfg000001'"
assert_file_contains "anonymous Group keeps its referenced id" \
    "$CONFIG" "config group 'cfg000002'"
assert_file_contains "anonymous Group reference remains valid" \
    "$CONFIG" "option group 'cfg000002'"
assert_file_contains "anonymous Egress reference remains valid" \
    "$CONFIG" "option egress 'cfg000001'"

write_legacy_config
ROLLBACK_BEFORE=$(cat "$CONFIG")
export EGRESS_MANAGER_MODEL_VALIDATE_CMD="$MIGRATION_TEST_DIR/fail-validation"
cat > "$EGRESS_MANAGER_MODEL_VALIDATE_CMD" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$EGRESS_MANAGER_MODEL_VALIDATE_CMD"
assert_failure "validation failure aborts migration" migrate_config
assert_str_equals "failed migration restores exact legacy config" "$ROLLBACK_BEFORE" "$(cat "$CONFIG")"
unset EGRESS_MANAGER_MODEL_VALIDATE_CMD

cleanup_migration_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
