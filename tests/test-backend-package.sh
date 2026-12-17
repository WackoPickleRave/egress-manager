#!/bin/bash
# Contract for the standalone OpenWrt backend package.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "backend package"

PKG="${EGRESS_MANAGER_BACKEND_PACKAGE_DIR:-openwrt-packages/net/egress-manager}"
assert_file_exists "backend Makefile exists" "$PKG/Makefile"
assert_file_contains "backend package name" "$PKG/Makefile" 'PKG_NAME:=egress-manager'
assert_file_contains "backend is architecture independent" "$PKG/Makefile" 'PKGARCH:=all'
assert_file_contains "backend uses nftables-json" "$PKG/Makefile" '+nftables-json'
assert_file_contains "backend packages nftables FIB kernel module" "$PKG/Makefile" '+kmod-nft-fib'
assert_file_contains "backend packages IPv4 DNS resolver" "$PKG/Makefile" '+resolveip'
assert_file_contains "backend preserves UCI config" "$PKG/Makefile" '/etc/config/egress-manager'
assert_file_exists "backend init script exists" "$PKG/files/etc/init.d/egress-manager"
assert_file_exists "backend engine exists" "$PKG/files/usr/lib/egress-manager/apply.sh"
assert_file_exists "backend model validator exists" "$PKG/files/usr/lib/egress-manager/model.sh"
assert_file_contains "backend installs model validator" "$PKG/Makefile" \
    './files/usr/lib/egress-manager/model.sh $(1)/usr/lib/egress-manager/model.sh'
assert_file_exists "backend schema migration exists" "$PKG/files/usr/lib/egress-manager/migrate.sh"
assert_file_contains "backend installs schema migration" "$PKG/Makefile" \
    './files/usr/lib/egress-manager/migrate.sh $(1)/usr/lib/egress-manager/migrate.sh'
assert_file_exists "backend group health supervisor exists" \
    "$PKG/files/usr/lib/egress-manager/health.sh"
assert_file_contains "backend installs group health supervisor" "$PKG/Makefile" \
    './files/usr/lib/egress-manager/health.sh $(1)/usr/lib/egress-manager/health.sh'
for component in source resolve update; do
    assert_file_exists "backend $component component exists" \
        "$PKG/files/usr/lib/egress-manager/$component.sh"
    assert_file_contains "backend installs $component component" "$PKG/Makefile" \
        "./files/usr/lib/egress-manager/$component.sh \$(1)/usr/lib/egress-manager/$component.sh"
done
for directory in sources downloads materialized domain-cache list-status; do
    assert_file_contains "backend creates persistent $directory directory" "$PKG/Makefile" \
        "\$(1)/etc/egress-manager/$directory"
done
assert_file_contains "backend installs background job runner" "$PKG/Makefile" \
    './files/usr/lib/egress-manager/job.sh $(1)/usr/lib/egress-manager/job.sh'
assert_file_contains "sysupgrade keeps inline List sources" \
    "$PKG/files/lib/upgrade/keep.d/egress-manager" '/etc/egress-manager/sources/'
assert_file_contains "backend installs sysupgrade keep list" "$PKG/Makefile" \
    '$(1)/lib/upgrade/keep.d/egress-manager'
assert_file_contains "package removal drops the cron entry" "$PKG/Makefile" \
    'define Package/egress-manager/prerm'
assert_file_contains "prerm skips stop/disable on package upgrade" "$PKG/Makefile" \
    '[ "$$1" = "upgrade" ] && exit 0'
assert_file_contains "backend description mentions domain Lists" "$PKG/Makefile" 'domain Lists'
assert_file_contains "first-boot setup runs schema migration" \
    "$PKG/files/etc/uci-defaults/50-egress-manager" \
    '/usr/lib/egress-manager/migrate.sh || exit 1'
assert_file_contains "package setup restarts Egress Manager after migration" \
    "$PKG/files/etc/uci-defaults/50-egress-manager" \
    '/etc/init.d/egress-manager restart'

CONFIG="$PKG/files/etc/config/egress-manager"
assert_file_contains "backend v2 config has a default group" "$CONFIG" "option default_group 'default'"
assert_file_not_contains "backend v2 config removes automatic WAN reply zones" "$CONFIG" "wan_reply_zone"
assert_file_contains "backend v2 config has a WAN reply output device" "$CONFIG" "option wan_reply_device ''"
assert_file_contains "backend v2 config has a manual WAN reply table" "$CONFIG" "option wan_reply_table ''"
assert_file_not_contains "backend derives the WAN reply source" "$CONFIG" "wan_reply_ip"
assert_file_not_contains "backend derives the WAN reply priority" "$CONFIG" "wan_reply_rule_priority"
assert_file_contains "backend v2 config has health interval" "$CONFIG" "option health_interval '60'"
assert_file_contains "backend v2 config has connect delay" "$CONFIG" "option connect_delay '10'"
assert_file_contains "backend v2 config has a low-collision mark base" "$CONFIG" \
    "option mark_base '0x10000000'"
assert_file_contains "backend v2 config has a low-collision routing-table base" "$CONFIG" \
    "option rt_table_base '40000'"
assert_file_contains "backend v2 config has a low-collision rule-priority base" "$CONFIG" \
    "option mark_rule_priority_base '20000'"
assert_file_contains "backend v2 config uses ingress interfaces" "$CONFIG" "list ingress_interface 'br-lan'"
assert_file_contains "backend v2 config defines an egress" "$CONFIG" "config egress 'wan'"
assert_file_contains "backend v2 config defines a group" "$CONFIG" "config group 'default'"
assert_file_contains "backend v2 config defines a group member" "$CONFIG" "config group_member 'default_wan'"
assert_file_contains "backend default health check uses the Egress gateway" "$CONFIG" \
    "ping -I {device} -c 1 -W 2 {gateway}"
assert_file_contains "backend WAN is externally managed by default" "$CONFIG" \
    "option externally_managed '1'"
assert_file_not_contains "backend has no WAN reply toggle" "$CONFIG" \
    "wan_reply_routing"
assert_file_not_contains "backend has no WAN reply Egress selector" "$CONFIG" \
    "wan_reply_egress"
assert_file_not_contains "automatic symmetric reply internals are not user configuration" \
    "$CONFIG" "symmetric_reply_"
assert_file_not_contains "backend v2 config removes health toggle" "$CONFIG" "wan_health_enabled"
assert_file_not_contains "backend v2 config removes legacy incoming interface" "$CONFIG" "incoming_interface"
assert_file_not_contains "backend v2 config removes legacy WAN section" "$CONFIG" "config wan"

if [ -e "$PKG/htdocs" ]; then
    fail "backend has no LuCI views" "unexpected htdocs"
else
    pass "backend has no LuCI views"
fi

if [ -e "$PKG/files/usr/share/luci" ]; then
    fail "backend has no LuCI menu" "unexpected LuCI files"
else
    pass "backend has no LuCI menu"
fi

[ "$TESTS_FAILED" -eq 0 ]
