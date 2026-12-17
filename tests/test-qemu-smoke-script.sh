#!/bin/bash
# Dry-run contract for the OpenWrt 25.12.5 QEMU smoke test.

set -eu

SCRIPT="${OPENWRT_QEMU_SMOKE_SCRIPT:-scripts/qemu-smoke-openwrt.sh}"

[ -x "$SCRIPT" ] || {
    echo "FAIL: QEMU smoke script is missing or not executable: $SCRIPT" >&2
    exit 1
}

OUTPUT=$("$SCRIPT" --dry-run)

for expected in \
    'OpenWrt 25.12.5' \
    'qemu-system-x86_64' \
    'egress-manager' \
    'luci-app-egress-manager' \
    'ubus call luci.egress-manager apply' \
    'ubus call luci.egress-manager cleanup' \
    'ubus call luci.egress-manager status' \
    'nft list table inet egress_manager' \
    'ip rule show' \
    '/etc/init.d/egress-manager enable' \
    '/etc/init.d/egress-manager reload' \
    '/etc/init.d/egress-manager stop'
do
    printf '%s\n' "$OUTPUT" | grep -F "$expected" >/dev/null || {
        echo "FAIL: dry run does not mention: $expected" >&2
        exit 1
    }
done

grep -F '23e2538e8ab0eb52dfed1c65d608ecdb71ffd432dd54885da138ae67cd9e4461' "$SCRIPT" >/dev/null || {
    echo "FAIL: official OpenWrt image checksum is not pinned" >&2
    exit 1
}

grep -F -- '-snapshot' "$SCRIPT" >/dev/null || {
    echo "FAIL: QEMU does not protect its temporary disk with snapshot mode" >&2
    exit 1
}

grep -F 'scp -O -P "$ssh_port"' "$SCRIPT" >/dev/null || {
    echo "FAIL: QEMU package upload does not use Dropbear-compatible legacy SCP" >&2
    exit 1
}

grep -F "uci set egress-manager.wan.network='lan'" "$SCRIPT" >/dev/null && \
grep -F "uci set egress-manager.smoke.group='default'" "$SCRIPT" >/dev/null && \
grep -F "uci add_list egress-manager.global.ingress_interface='lo'" "$SCRIPT" >/dev/null || {
    echo "FAIL: QEMU smoke does not use persistent built-in interfaces" >&2
    exit 1
}

if grep -F 'ip link add' "$SCRIPT" >/dev/null; then
    echo "FAIL: QEMU smoke requires an optional dummy kernel module" >&2
    exit 1
fi

echo "PASS: QEMU smoke plan is pinned and non-destructive"
