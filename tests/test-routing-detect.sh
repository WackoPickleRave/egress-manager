#!/bin/bash
# test-routing-detect.sh - Tests for routing helper functions

COMMON_LIB="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
[ -f "$COMMON_LIB" ] || COMMON_LIB="openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
. "$COMMON_LIB"
TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] || TEST_LIB="./tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "Routing Detection"

TMP_STUB=$(mktemp -d)
OLD_PATH="$PATH"
OLD_ROUTING_EXIT_TRAP=$(trap -p EXIT || true)

cleanup_routing_suite() {
    trap - EXIT
    PATH="$OLD_PATH"
    rm -rf "$TMP_STUB"
    [ -z "$OLD_ROUTING_EXIT_TRAP" ] || eval "$OLD_ROUTING_EXIT_TRAP"
}

trap cleanup_routing_suite EXIT

cat > "$TMP_STUB/ip" << 'SH'
#!/bin/sh
if [ "$*" = "-4 route show default dev eth0" ]; then
    echo "default via 198.18.128.1 dev eth0 proto static src 198.18.136.185 metric 10"
    exit 0
fi
if [ "$*" = "-4 route show default dev dummy0" ]; then
    echo "default via 192.168.1.1 dev dummy0"
    exit 0
fi
if [ "$*" = "-4 route show default dev no-gw0" ]; then
    echo "default dev no-gw0 proto static scope link metric 20"
    exit 0
fi
if [ "$*" = "-4 route show default" ]; then
    echo "default via 198.18.128.1 dev eth0 proto static src 198.18.136.185 metric 10"
    echo "default via 192.168.1.1 dev dummy0"
    exit 0
fi
exit 0
SH
chmod +x "$TMP_STUB/ip"
PATH="$TMP_STUB:$PATH"

assert_output "detect_wan_gw extracts via gateway from route with src" "198.18.128.1" detect_wan_gw eth0
assert_output "detect_wan_gw extracts via gateway from simple route" "192.168.1.1" detect_wan_gw dummy0
assert_output "detect_wan_gw returns empty when default route has no via" "" detect_wan_gw no-gw0

cleanup_routing_suite
