#!/bin/bash
# Contract for the standalone LuCI package.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "LuCI package"

LUCI="${EGRESS_MANAGER_LUCI_PACKAGE_DIR:-openwrt-luci/applications/luci-app-egress-manager}"
MENU="$LUCI/root/usr/share/luci/menu.d/luci-app-egress-manager.json"
ACL="$LUCI/root/usr/share/rpcd/acl.d/luci-app-egress-manager.json"

assert_file_exists "LuCI Makefile exists" "$LUCI/Makefile"
assert_file_contains "LuCI uses luci.mk" "$LUCI/Makefile" 'include ../../luci.mk'
assert_file_contains "LuCI depends on backend" "$LUCI/Makefile" 'LUCI_DEPENDS:=+luci-base +egress-manager'
assert_file_contains "LuCI metadata uses MIT license" "$LUCI/Makefile" 'PKG_LICENSE:=MIT'
assert_file_not_contains "LuCI has no manual install recipe" "$LUCI/Makefile" 'define Package/luci-app-egress-manager/install'
assert_file_exists "menu JSON exists" "$MENU"
assert_file_contains "overview route exists" "$MENU" 'admin/services/egress-manager/overview'
assert_file_contains "lists route exists" "$MENU" 'admin/services/egress-manager/lists'
assert_file_contains "egresses route exists" "$MENU" 'admin/services/egress-manager/egresses'
assert_file_contains "groups route exists" "$MENU" 'admin/services/egress-manager/groups'
assert_file_contains "settings route exists" "$MENU" 'admin/services/egress-manager/settings'
assert_file_contains "logs route exists" "$MENU" 'admin/services/egress-manager/logs'
assert_file_contains "config file dependency exists" "$MENU" '/etc/config/egress-manager'
assert_file_exists "LuCI ACL exists" "$ACL"
assert_file_contains "LuCI reads only Egress Manager configuration" "$ACL" '"uci": [ "egress-manager" ]'

for view in overview lists egresses groups settings logs; do
    assert_file_exists "$view view exists" "$LUCI/htdocs/luci-static/resources/view/egress-manager/$view.js"
done

if [ -d "$LUCI/luasrc" ]; then
    fail "LuCI has no Lua controller" "unexpected luasrc"
else
    pass "LuCI has no Lua controller"
fi

if command -v jq >/dev/null 2>&1 && [ -f "$MENU" ]; then
    assert_success "menu JSON parses" jq -e . "$MENU"
fi

[ "$TESTS_FAILED" -eq 0 ]
