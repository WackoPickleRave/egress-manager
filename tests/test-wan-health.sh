#!/bin/bash
# Upgrade compatibility contract for the former wan-health entry point.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "health compatibility entry point"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
WRAPPER="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/wan-health.sh"
HEALTH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/health.sh"
INIT="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/init.d/egress-manager"

assert_file_exists "legacy wan-health entry point remains available" "$WRAPPER"
assert_file_exists "group health supervisor exists" "$HEALTH"
assert_file_contains "legacy entry point delegates to health supervisor" "$WRAPPER" \
    'exec "$HEALTH_SH" "$@"'
assert_file_not_contains "legacy entry point has no obsolete WAN selection state machine" \
    "$WRAPPER" 'select_egress_once'
assert_file_contains "init starts health supervisor" "$INIT" \
    'procd_set_param command /usr/lib/egress-manager/health.sh daemon'
assert_file_contains "service stop deactivates managed Egresses" "$INIT" \
    '/usr/lib/egress-manager/health.sh deactivate'
assert_file_not_contains "init does not use removed manual health toggle" "$INIT" \
    'wan_health_enabled'

if [ -x "$WRAPPER" ]; then
    HEALTH_COMPAT_DIR=$(mktemp -d)
    trap 'rm -rf "$HEALTH_COMPAT_DIR"' EXIT
    cat > "$HEALTH_COMPAT_DIR/health-stub" <<'EOF'
#!/bin/sh
printf '%s\n' "$*"
exit 23
EOF
    chmod +x "$HEALTH_COMPAT_DIR/health-stub"
    OUTPUT=$(EGRESS_MANAGER_HEALTH_SH="$HEALTH_COMPAT_DIR/health-stub" \
        "$WRAPPER" once extra 2>&1)
    RC=$?
    assert_equals "legacy entry point forwards all arguments" "once extra" "$OUTPUT"
    assert_equals "legacy entry point preserves supervisor exit status" "23" "$RC"
else
    skip "legacy entry point forwarding" "script is not executable in this checkout"
fi

[ "$TESTS_FAILED" -eq 0 ]
