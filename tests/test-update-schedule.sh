#!/bin/bash
# Common schedule for every remote List and every domain List.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "List update schedule"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
LIB_DIR="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager"
UPDATE_SH="$LIB_DIR/update.sh"
CRON_SH="$LIB_DIR/cron.sh"
SCHEDULE_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export PATH="$SCHEDULE_DIR/bin:$PROJECT_DIR/tests/mocks:$PATH"
export UCI_CONFIG_DIR="$SCHEDULE_DIR/config"
export EGRESS_MANAGER_COMMON_SH="$LIB_DIR/common.sh"
export EGRESS_MANAGER_SOURCE_SH="$LIB_DIR/source.sh"
export EGRESS_MANAGER_RESOLVE_SH="$LIB_DIR/resolve.sh"
export EGRESS_MANAGER_SOURCES_DIR="$SCHEDULE_DIR/sources"
export EGRESS_MANAGER_DOWNLOADS_DIR="$SCHEDULE_DIR/downloads"
export EGRESS_MANAGER_MATERIALIZED_DIR="$SCHEDULE_DIR/materialized"
export EGRESS_MANAGER_DOMAIN_CACHE_DIR="$SCHEDULE_DIR/cache"
export EGRESS_MANAGER_LIST_STATUS_DIR="$SCHEDULE_DIR/status"
export EGRESS_MANAGER_LISTS_DIR="$SCHEDULE_DIR/legacy"
export EGRESS_MANAGER_CRON_LOCK_FILE="$SCHEDULE_DIR/cron.lock"
export EGRESS_MANAGER_UPDATE_LOCK_FILE="$SCHEDULE_DIR/update.lock"
mkdir -p "$SCHEDULE_DIR/bin" "$UCI_CONFIG_DIR" "$SCHEDULE_DIR/external" \
    "$EGRESS_MANAGER_SOURCES_DIR" "$EGRESS_MANAGER_DOWNLOADS_DIR" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR" "$EGRESS_MANAGER_DOMAIN_CACHE_DIR" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR" "$EGRESS_MANAGER_LISTS_DIR"

cleanup_schedule_test() {
    rm -rf "$SCHEDULE_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
    unset EGRESS_MANAGER_UPDATE_SH EGRESS_MANAGER_APPLY_SH EGRESS_MANAGER_TEST_LOG \
        EGRESS_MANAGER_UPDATE_LOCK_FILE
}
trap cleanup_schedule_test EXIT

cat > "$SCHEDULE_DIR/bin/curl" <<'EOF'
#!/bin/sh
output=""
while [ "$#" -gt 0 ]; do
    case "$1" in --output|-o) output="$2"; shift 2 ;; *) shift ;; esac
done
printf '%s\n' multi.example > "$output"
EOF
chmod +x "$SCHEDULE_DIR/bin/curl"
printf '192.0.2.1\n' > "$EGRESS_MANAGER_SOURCES_DIR/inline_ip.source"
printf 'multi.example\n' > "$EGRESS_MANAGER_SOURCES_DIR/inline_domain.source"
printf '192.0.2.2\n' > "$SCHEDULE_DIR/external/local-ip.source"
printf 'multi.example\n' > "$SCHEDULE_DIR/external/local-domain.source"

cat > "$UCI_CONFIG_DIR/egress-manager" <<UCIEOF
config global 'global'
    option enabled '1'
    option auto_update '1'
config list 'remote_ip'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/remote'
config list 'remote_domain'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/remote'
config list 'inline_domain'
    option enabled '1'
    option source_type 'inline'
    option content_type 'domain'
config list 'local_domain'
    option enabled '1'
    option source_type 'local'
    option content_type 'domain'
    option path '$SCHEDULE_DIR/external/local-domain.source'
config list 'inline_ip'
    option enabled '1'
    option source_type 'inline'
    option content_type 'ip'
config list 'local_ip'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$SCHEDULE_DIR/external/local-ip.source'
config list 'disabled_remote'
    option enabled '0'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/remote'
config list 'disabled_domain'
    option enabled '0'
    option source_type 'inline'
    option content_type 'domain'
UCIEOF

OUTPUT=$("$UPDATE_SH" scheduled 2>&1)
RC=$?
assert_equals "scheduled update cycle continues and exits successfully" "0" "$RC"
assert_output_contains "scheduled cycle reports materialized changes" "changed=1" echo "$OUTPUT"
for id in remote_ip remote_domain inline_domain local_domain; do
    assert_file_exists "schedule updates eligible List $id" \
        "$EGRESS_MANAGER_LIST_STATUS_DIR/$id.json"
done
for id in inline_ip local_ip disabled_remote disabled_domain; do
    assert_file_not_exists "schedule skips ineligible List $id" \
        "$EGRESS_MANAGER_LIST_STATUS_DIR/$id.json"
done

OUTPUT=$("$UPDATE_SH" all 2>&1)
RC=$?
assert_equals "full configuration reconciliation exits successfully" "0" "$RC"
assert_file_exists "full reconciliation updates inline IP Lists" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/inline_ip.json"
assert_file_exists "full reconciliation updates local IP Lists" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/local_ip.json"
assert_file_not_exists "full reconciliation still skips disabled Lists" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/disabled_remote.json"

rm -f "$EGRESS_MANAGER_LIST_STATUS_DIR"/*.json
"$UPDATE_SH" domains >/dev/null 2>&1
for id in remote_domain inline_domain local_domain; do
    assert_file_exists "hourly domain refresh updates domain List $id" \
        "$EGRESS_MANAGER_LIST_STATUS_DIR/$id.json"
done
for id in remote_ip inline_ip local_ip; do
    assert_file_not_exists "hourly domain refresh skips IP List $id" \
        "$EGRESS_MANAGER_LIST_STATUS_DIR/$id.json"
done

cat > "$SCHEDULE_DIR/bin/update-stub" <<'EOF'
#!/bin/sh
printf '%s\n' "changed=${EGRESS_MANAGER_TEST_CHANGED:-0} failures=1"
exit 0
EOF
cat > "$SCHEDULE_DIR/bin/apply-stub" <<'EOF'
#!/bin/sh
echo apply >> "$EGRESS_MANAGER_TEST_LOG"
EOF
chmod +x "$SCHEDULE_DIR/bin/update-stub" "$SCHEDULE_DIR/bin/apply-stub"
export EGRESS_MANAGER_UPDATE_SH="$SCHEDULE_DIR/bin/update-stub"
export EGRESS_MANAGER_APPLY_SH="$SCHEDULE_DIR/bin/apply-stub"
export EGRESS_MANAGER_TEST_LOG="$SCHEDULE_DIR/actions.log"
: > "$EGRESS_MANAGER_TEST_LOG"
EGRESS_MANAGER_TEST_CHANGED=1 "$CRON_SH" >/dev/null 2>&1
assert_equals "cron reapplies once when any materialization changed" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"
EGRESS_MANAGER_TEST_CHANGED=0 "$CRON_SH" >/dev/null 2>&1
assert_equals "cron does not reapply when materializations are unchanged" "1" \
    "$(grep -c '^apply$' "$EGRESS_MANAGER_TEST_LOG")"

assert_file_contains "installed cron reads the current UCI schedule hourly" \
    "$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/uci-defaults/50-egress-manager" \
    '/usr/lib/egress-manager/cron.sh scheduled'
assert_file_contains "scheduled refresh checks the configured update hour" \
    "$CRON_SH" 'uci_get_global "update_hour"'
assert_file_contains "configuration reload reconciles changed List sources" \
    "$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/init.d/egress-manager" \
    '/usr/lib/egress-manager/update.sh changed'

cleanup_schedule_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
