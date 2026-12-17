#!/bin/bash
# Runtime ownership-state schema and common helper contracts.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "Runtime state contracts"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
PACKAGED_STATE_FILE="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/egress-manager/state.json"
[ -f "$COMMON_SH" ] || COMMON_SH="/usr/lib/egress-manager/common.sh"
. "$COMMON_SH"

assert_str_equals "json_escape plain text" "hello" "$(json_escape hello)"
assert_str_equals "json_escape quotes" 'say \"hi\"' "$(json_escape 'say "hi"')"
assert_str_equals "json_escape backslash" 'path\\to' "$(json_escape 'path\to')"
assert_success "safe name accepts a logical interface" validate_safe_name "br-lan"
assert_failure "safe name rejects whitespace" validate_safe_name "bad name"
assert_failure "safe name rejects empty input" validate_safe_name ""

UCI_LIST_TEST_DIR=$(mktemp -d)
UCI_LIST_OLD_PATH="$PATH"
cat > "$UCI_LIST_TEST_DIR/uci" <<'EOF'
#!/bin/sh
if [ "$1" = "-q" ] && [ "$2" = "get" ] && \
   [ "$3" = "egress-manager.global.ingress_interface" ]; then
    printf '%s\n' 'WireguardServer br-lan'
    exit 0
fi
if [ "$1" = "-q" ] && [ "$2" = "export" ] && [ "$3" = "egress-manager" ]; then
    cat <<'UCIEOF'
package 'egress-manager'
config global 'global'
    list ingress_interface 'WireguardServer'
    list ingress_interface 'br-lan'
UCIEOF
    exit 0
fi
exit 1
EOF
chmod +x "$UCI_LIST_TEST_DIR/uci"
PATH="$UCI_LIST_TEST_DIR:$PATH"
assert_output "UCI list values are emitted one per line" \
    "WireguardServer
br-lan" uci_get_list "global" "ingress_interface"
PATH="$UCI_LIST_OLD_PATH"
rm -rf "$UCI_LIST_TEST_DIR"

assert_file_not_exists "ownership state is not shipped as a package file" "$PACKAGED_STATE_FILE"
assert_str_equals "ownership state defaults to tmpfs" "/var/run/egress-manager/state.json" \
    "$(EGRESS_MANAGER_STATE_FILE='' sh -c '. "$1"; printf %s "$STATE_FILE"' _ "$COMMON_SH")"

TIMESTAMP=$(utc_now)
case "$TIMESTAMP" in
    *T*Z) pass "utc_now uses UTC ISO-8601 form" ;;
    *) fail "utc_now uses UTC ISO-8601 form" "got: $TIMESTAMP" ;;
esac
