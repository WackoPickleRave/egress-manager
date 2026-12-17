#!/bin/bash
# Contract tests for the native rpcd ucode module.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "rpcd ucode module"

RPCD="${EGRESS_MANAGER_RPCD_UCODE:-openwrt-luci/applications/luci-app-egress-manager/root/usr/share/rpcd/ucode/egress-manager.uc}"
assert_file_exists "rpcd ucode module exists" "$RPCD"

for method in status runtime list_status logs get_interfaces get_network_interfaces apply cleanup update_list job_status validate; do
    assert_file_contains "rpcd exposes $method" "$RPCD" "$method:"
done

assert_file_contains "rpcd exports luci.egress-manager" "$RPCD" "'luci.egress-manager'"
assert_file_contains "rpcd validates list ids" "$RPCD" 'function valid_id(value)'
assert_file_contains "rpcd restricts validation paths" "$RPCD" 'function allowed_validate_path(path)'
assert_file_not_contains "rpcd does not import Lua" "$RPCD" "require('lua')"
assert_file_contains "long RPC operations run as background jobs" "$RPCD" \
    "const job_sh = '/usr/lib/egress-manager/job.sh';"
assert_file_contains "manual RPC Apply starts a job" "$RPCD" "return start_job([ 'apply' ]);"
assert_file_contains "job progress is reported by job_status" "$RPCD" 'job_status: {'
assert_file_not_contains "rpcd never runs apply synchronously" "$RPCD" \
    "run_command([ '/usr/lib/egress-manager/apply.sh' ])"

if command -v ucode >/dev/null 2>&1 && [ -f "$RPCD" ]; then
    assert_success "rpcd ucode syntax is valid" ucode -c "$RPCD"
else
    skip "rpcd ucode syntax is valid" "ucode is not installed"
fi

if command -v ubus >/dev/null 2>&1 && ubus list luci.egress-manager >/dev/null 2>&1; then
    OUTPUT=$(ubus -v list luci.egress-manager 2>&1)
    for method in status runtime list_status logs get_interfaces get_network_interfaces apply cleanup update_list validate; do
        assert_output_contains "ubus exposes $method" "$method" echo "$OUTPUT"
    done
else
    skip "live luci.egress-manager ubus contract" "rpcd object is not running"
fi

# Exercise the real rpcd -> apply.sh boundary in the disposable OpenWrt image.
# The service is intentionally not started, so direct Apply must return the
# missing runtime-state error without starting or waiting for health checks.
OPENWRT_LUCI_IMAGE="${EGRESS_MANAGER_OPENWRT_LUCI_IMAGE:-egress-manager-openwrt-luci}"
PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
BACKEND_LIB="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager"
DEFAULT_CONFIG="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/config/egress-manager"

if [ "${EGRESS_MANAGER_RUN_DOCKER_TESTS:-0}" = "1" ] && \
   command -v docker >/dev/null 2>&1 && \
   docker image inspect "$OPENWRT_LUCI_IMAGE" >/dev/null 2>&1; then
    PROJECT_DIR=$(cd "$PROJECT_DIR" && pwd -P)
    RPCD=$(cd "${RPCD%/*}" && pwd -P)/${RPCD##*/}
    BACKEND_LIB="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager"
    DEFAULT_CONFIG="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/etc/config/egress-manager"
    OUTPUT=$(docker run --rm --privileged --entrypoint /bin/ash \
        -v "$RPCD:/usr/share/rpcd/ucode/egress-manager.uc:ro" \
        -v "$BACKEND_LIB:/usr/lib/egress-manager:ro" \
        -v "$DEFAULT_CONFIG:/etc/config/egress-manager:ro" \
        "$OPENWRT_LUCI_IMAGE" -c \
        'mkdir -p /var/run/ubus /var/lock; /sbin/ubusd -s /var/run/ubus/ubus.sock & sleep 1; /sbin/rpcd -s /var/run/ubus/ubus.sock & sleep 1; ubus -s /var/run/ubus/ubus.sock call luci.egress-manager apply; sleep 5; ubus -s /var/run/ubus/ubus.sock call luci.egress-manager job_status' \
        2>&1)
    assert_output_contains "rpcd apply job finishes" '"state": "done"' echo "$OUTPUT"
    assert_output_contains "rpcd job reports the real apply failure" \
        "no online Egress" echo "$OUTPUT"
else
    skip "rpcd apply job reports the real apply failure" \
        "set EGRESS_MANAGER_RUN_DOCKER_TESTS=1 with Docker and $OPENWRT_LUCI_IMAGE available"
fi

[ "$TESTS_FAILED" -eq 0 ]
