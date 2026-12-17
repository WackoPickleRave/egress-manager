#!/bin/sh
# SPDX-License-Identifier: MIT
# Boot an official OpenWrt x86/64 image and smoke-test the built packages.

set -eu

release='25.12.5'
image_file="openwrt-${release}-x86-64-generic-ext4-combined.img.gz"
image_sha256='23e2538e8ab0eb52dfed1c65d608ecdb71ffd432dd54885da138ae67cd9e4461'
downloads_url="${OPENWRT_DOWNLOADS_URL:-https://downloads.openwrt.org}"
image_url="${downloads_url%/}/releases/${release}/targets/x86/64/${image_file}"
project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
artifact_dir="${OPENWRT_ARTIFACT_DIR:-$project_dir/artifacts/$release}"
ssh_port="${OPENWRT_QEMU_SSH_PORT:-22222}"

print_plan() {
    cat <<EOF
OpenWrt $release QEMU smoke plan
Emulator: qemu-system-x86_64
Image: $image_url
Packages: egress-manager and luci-app-egress-manager
Disk safety: temporary image copy plus -snapshot
Runtime assertions:
  /etc/init.d/egress-manager enable
  /etc/init.d/egress-manager restart
  ubus call luci.egress-manager apply
  ubus call luci.egress-manager status
  nft list table inet egress_manager
  ip rule show
  /etc/init.d/egress-manager reload
  reboot and repeat status, nftables, and policy-rule checks
  ubus call luci.egress-manager cleanup
  /etc/init.d/egress-manager stop
  ! nft list table inet egress_manager
EOF
}

if [ "${1:-}" = '--dry-run' ]; then
    [ "$#" -eq 1 ] || { echo "Usage: $0 [--dry-run]" >&2; exit 64; }
    print_plan
    exit 0
fi
[ "$#" -eq 0 ] || { echo "Usage: $0 [--dry-run]" >&2; exit 64; }

case "$ssh_port" in
    ''|*[!0-9]*) echo "OPENWRT_QEMU_SSH_PORT must be numeric" >&2; exit 64 ;;
esac
if [ "$ssh_port" -lt 1024 ] || [ "$ssh_port" -gt 65535 ]; then
    echo "OPENWRT_QEMU_SSH_PORT must be between 1024 and 65535" >&2
    exit 64
fi

for command in qemu-system-x86_64 curl gzip ssh scp find; do
    command -v "$command" >/dev/null 2>&1 || {
        echo "Missing required command: $command" >&2
        exit 69
    }
done

backend_apk=$(find "$artifact_dir" -maxdepth 1 -type f -name 'egress-manager-*.apk' | head -n 1)
luci_apk=$(find "$artifact_dir" -maxdepth 1 -type f -name 'luci-app-egress-manager-*.apk' | head -n 1)
if [ -z "$backend_apk" ] || [ -z "$luci_apk" ]; then
    echo "Missing egress-manager APK artifacts in $artifact_dir" >&2
    exit 66
fi

work_dir=$(mktemp -d)
qemu_pid=''
cleanup() {
    if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
        kill "$qemu_pid" 2>/dev/null || true
        wait "$qemu_pid" 2>/dev/null || true
    fi
    rm -rf "$work_dir"
}
trap cleanup EXIT HUP INT TERM

archive="$work_dir/$image_file"
disk="$work_dir/openwrt-${release}-smoke.img"
qemu_log="$work_dir/qemu.log"

curl -4 -fL --connect-timeout 15 --max-time 600 --retry 5 --retry-delay 3 \
    "$image_url" -o "$archive"
if command -v sha256sum >/dev/null 2>&1; then
    printf '%s  %s\n' "$image_sha256" "$archive" | sha256sum -c -
elif command -v shasum >/dev/null 2>&1; then
    actual_sha256=$(shasum -a 256 "$archive" | awk '{print $1}')
    [ "$actual_sha256" = "$image_sha256" ] || {
        echo "OpenWrt image checksum mismatch" >&2
        exit 1
    }
else
    echo "Missing sha256sum or shasum" >&2
    exit 69
fi
gzip -dc "$archive" > "$disk"

qemu-system-x86_64 \
    -machine accel=tcg \
    -m 512 \
    -smp 2 \
    -snapshot \
    -drive "file=$disk,format=raw,if=virtio" \
    -nic "user,model=virtio-net-pci,net=192.168.1.0/24,hostfwd=tcp:127.0.0.1:${ssh_port}-192.168.1.1:22" \
    -nographic >"$qemu_log" 2>&1 &
qemu_pid=$!

ssh_command() {
    ssh -p "$ssh_port" \
        -o BatchMode=yes \
        -o ConnectTimeout=3 \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        root@127.0.0.1 "$@"
}

wait_for_ssh() {
    attempt=0
    while [ "$attempt" -lt 120 ]; do
        kill -0 "$qemu_pid" 2>/dev/null || {
            echo "QEMU exited before SSH became ready" >&2
            tail -n 100 "$qemu_log" >&2
            exit 1
        }
        ssh_command 'true' >/dev/null 2>&1 && return 0
        attempt=$((attempt + 1))
        sleep 1
    done
    echo "Timed out waiting for OpenWrt SSH on 127.0.0.1:$ssh_port" >&2
    tail -n 100 "$qemu_log" >&2
    exit 1
}

wait_for_ssh

# Give the guest a route through QEMU SLIRP without changing the host network.
ssh_command "uci set network.lan.gateway='192.168.1.2'; uci add_list network.lan.dns='192.168.1.3'; uci commit network; /etc/init.d/network reload"
sleep 3
wait_for_ssh

scp -O -P "$ssh_port" \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    "$backend_apk" "$luci_apk" root@127.0.0.1:/tmp/

backend_name=$(basename "$backend_apk")
luci_name=$(basename "$luci_apk")
ssh_command "apk update && apk add --allow-untrusted /tmp/$backend_name /tmp/$luci_name"

ssh_command "printf '198.51.100.0/24\\n' > /etc/egress-manager/smoke.source; uci -q delete egress-manager.smoke; uci set egress-manager.smoke='list'; uci set egress-manager.smoke.enabled='1'; uci set egress-manager.smoke.name='QEMU smoke'; uci set egress-manager.smoke.source_type='local'; uci set egress-manager.smoke.content_type='ip'; uci set egress-manager.smoke.path='/etc/egress-manager/smoke.source'; uci set egress-manager.smoke.group='default'; uci set egress-manager.smoke.fallback_default='1'; uci set egress-manager.wan.network='lan'; uci -q delete egress-manager.global.ingress_interface; uci add_list egress-manager.global.ingress_interface='lo'; uci commit egress-manager"

run_rpcd_job() {
    ssh_command "ubus call luci.egress-manager $1 | jsonfilter -e '@.rc' | grep -qx '0'"
    job_attempt=0
    while [ "$job_attempt" -lt 60 ]; do
        job_json=$(ssh_command 'ubus call luci.egress-manager job_status')
        if printf '%s\n' "$job_json" | grep -q '"state":[[:space:]]*"done"'; then
            printf '%s\n' "$job_json" | grep -q '"rc":[[:space:]]*0' && return 0
            printf '%s\n' "$job_json" >&2
            return 1
        fi
        job_attempt=$((job_attempt + 1))
        sleep 1
    done
    echo "Timed out waiting for rpcd job: $1" >&2
    return 1
}

ssh_command '/etc/init.d/egress-manager enable; /etc/init.d/egress-manager restart'
run_rpcd_job apply
ssh_command 'ubus call luci.egress-manager status'
ssh_command 'ubus call luci.egress-manager runtime'
ssh_command 'ubus call luci.egress-manager list_status'
ssh_command 'nft list table inet egress_manager'
ssh_command "ip rule show | grep -q '20000:.*fwmark 0x10000000/0x1fff0000.*lookup 40000'"
ssh_command '/etc/init.d/egress-manager reload'
ssh_command 'nft list table inet egress_manager'

ssh_command 'reboot' >/dev/null 2>&1 || true
sleep 3
wait_for_ssh
ssh_command 'ubus call luci.egress-manager status'
ssh_command 'nft list table inet egress_manager'
ssh_command "ip rule show | grep -q '20000:.*fwmark 0x10000000/0x1fff0000.*lookup 40000'"

run_rpcd_job cleanup
if ssh_command 'nft list table inet egress_manager' >/dev/null 2>&1; then
    echo "egress-manager nftables table still exists after service stop" >&2
    exit 1
fi
ssh_command '/etc/init.d/egress-manager stop'

echo "PASS: OpenWrt $release QEMU smoke test completed"
