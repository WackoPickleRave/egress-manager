#!/bin/ash

set -eu

ROOT_PASSWORD="${OPENWRT_ROOT_PASSWORD:-root}"

mkdir -p \
    /etc/egress-manager/lists \
    /etc/egress-manager/sources \
    /etc/egress-manager/downloads \
    /etc/egress-manager/materialized \
    /etc/egress-manager/domain-cache \
    /etc/egress-manager/list-status \
    /var/lock \
    /var/log \
    /var/run/ubus \
    /tmp/run

ensure_network_config() {
    [ -f /etc/config/network ] && return 0

    # Do not define eth0 here: Docker already configures it for published ports.
    cat > /etc/config/network <<'EOF'
config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config globals 'globals'
	option ula_prefix 'fd00:147::/48'
EOF
}

if [ -n "$ROOT_PASSWORD" ] && command -v chpasswd >/dev/null 2>&1; then
    printf 'root:%s\n' "$ROOT_PASSWORD" | chpasswd
fi

/sbin/ubusd -s /var/run/ubus/ubus.sock &
sleep 1

/sbin/procd -s /var/run/ubus/ubus.sock &
sleep 1

ensure_network_config
/etc/init.d/network start || true
sleep 1

if [ -x /etc/uci-defaults/50-egress-manager ]; then
    /etc/uci-defaults/50-egress-manager || true
fi

/sbin/rpcd -s /var/run/ubus/ubus.sock &
sleep 1

/usr/sbin/uhttpd \
    -f \
    -h /www \
    -r OpenWrt \
    -x /cgi-bin \
    -u /ubus \
    -U /var/run/ubus/ubus.sock \
    -p 0.0.0.0:80 \
    -p '[::]:80' &

cat <<EOF
OpenWrt LuCI is running.
URL:      http://localhost:${OPENWRT_LUCI_PORT:-8081}
Login:    root
Password: ${ROOT_PASSWORD}
App:      Services -> Egress Manager
EOF

tail -f /dev/null
