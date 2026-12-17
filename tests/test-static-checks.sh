#!/bin/bash
# Static checks for the split OpenWrt packages.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "static checks"

BACKEND="${EGRESS_MANAGER_BACKEND_PACKAGE_DIR:-openwrt-packages/net/egress-manager}"
LUCI="${EGRESS_MANAGER_LUCI_PACKAGE_DIR:-openwrt-luci/applications/luci-app-egress-manager}"
RPCD="$LUCI/root/usr/share/rpcd/ucode/egress-manager.uc"
PROJECT_SCRIPTS="${EGRESS_MANAGER_PROJECT_SCRIPTS_DIR:-scripts}"

if command -v shellcheck >/dev/null 2>&1; then
    SHELL_FILES=$(find "$BACKEND/files" -type f \( -name '*.sh' -o -path '*/init.d/*' -o -path '*/uci-defaults/*' -o -path '*/hotplug.d/*' \) -print)
    SHELL_FILES="$SHELL_FILES $BACKEND/test.sh"
    # OpenWrt uses BusyBox ash, whose supported `local` extension is SC3043 in POSIX mode.
    # shellcheck disable=SC2086
    assert_success "backend shell scripts pass ShellCheck" shellcheck -s sh -e SC3043 $SHELL_FILES
    assert_success "project shell scripts pass ShellCheck" shellcheck \
        "$PROJECT_SCRIPTS/build-openwrt-packages.sh" \
        "$PROJECT_SCRIPTS/generate-egress-manager-pot.sh" \
        "$PROJECT_SCRIPTS/prepare-upstream-submissions.sh" \
        "$PROJECT_SCRIPTS/qemu-smoke-openwrt.sh"
else
    skip "backend shell scripts pass ShellCheck" "shellcheck is not installed"
fi

if command -v jq >/dev/null 2>&1; then
    assert_success "LuCI menu JSON parses" jq -e . "$LUCI/root/usr/share/luci/menu.d/luci-app-egress-manager.json"
    assert_success "LuCI ACL JSON parses" jq -e . "$LUCI/root/usr/share/rpcd/acl.d/luci-app-egress-manager.json"
else
    skip "LuCI JSON parses" "jq is not installed"
fi

if command -v ucode >/dev/null 2>&1; then
    assert_success "rpcd ucode syntax passes" ucode -c "$RPCD"
else
    skip "rpcd ucode syntax passes" "ucode is not installed"
fi

if grep -R -n -E '(sort[[:space:]]+-[a-zA-Z]*[tko]|\bsort\b[^|;&]*[[:space:]]-o[[:space:]]|\bcksum\b)' \
    "$BACKEND/files" >/dev/null 2>&1; then
    fail "backend scripts avoid non-BusyBox sort/cksum flags" "incompatible BusyBox flag found"
else
    pass "backend scripts avoid non-BusyBox sort/cksum flags"
fi

if grep -R -n -E '\bflock[[:space:]]+-w\b' "$BACKEND/files" 2>/dev/null | \
    grep -v 'common\.sh:' >/dev/null 2>&1; then
    fail "backend scripts use egm_flock_wait instead of raw flock -w" "raw flock -w found"
else
    pass "backend scripts use egm_flock_wait instead of raw flock -w"
fi

if grep -R -n -E 'luci-lua-runtime|/usr/lib/lua/luci/controller' \
    "$BACKEND/Makefile" "$BACKEND/files" "$LUCI/Makefile" "$LUCI/root" "$LUCI/htdocs" \
    >/dev/null 2>&1; then
    fail "split packages have no Lua runtime references" "legacy Lua reference found"
else
    pass "split packages have no Lua runtime references"
fi

MISSING_NEWLINE=''
while IFS= read -r file; do
    [ -s "$file" ] || continue
    if [ "$(tail -c 1 "$file" | wc -l | tr -d ' ')" -ne 1 ]; then
        MISSING_NEWLINE="${MISSING_NEWLINE}${MISSING_NEWLINE:+, }$file"
    fi
done <<EOF
$(find "$BACKEND" "$LUCI" -type f -print)
EOF

if [ -n "$MISSING_NEWLINE" ]; then
    fail "package files end with a newline" "$MISSING_NEWLINE"
else
    pass "package files end with a newline"
fi

[ "$TESTS_FAILED" -eq 0 ]
