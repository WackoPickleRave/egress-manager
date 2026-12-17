#!/bin/bash
# License, documentation, SPDX, and translation template contracts.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "license and i18n"

BACKEND="${EGRESS_MANAGER_BACKEND_PACKAGE_DIR:-openwrt-packages/net/egress-manager}"
LUCI="${EGRESS_MANAGER_LUCI_PACKAGE_DIR:-openwrt-luci/applications/luci-app-egress-manager}"
POT="$LUCI/po/templates/egress-manager.pot"

for license in LICENSE "$BACKEND/LICENSE" "$LUCI/LICENSE"; do
    assert_file_exists "$license exists" "$license"
    assert_file_contains "$license has copyright" "$license" 'Copyright (c) 2026 Egress Manager contributors'
    assert_file_contains "$license has MIT grant" "$license" 'Permission is hereby granted'
done

for readme in README.md "$BACKEND/README.md" "$LUCI/README.md"; do
    assert_file_exists "$readme exists" "$readme"
done

assert_file_exists "POT template exists" "$POT"
assert_file_contains "POT is UTF-8" "$POT" 'Content-Type: text/plain; charset=UTF-8'
for msgid in 'Egress Manager' Overview Lists Egresses Groups Settings Logs \
    'IPv4 / CIDR' Domains 'Ingress Interfaces' 'WAN Reply Output Device' \
    'WAN Reply Routing Table' 'Last Update'; do
    assert_file_contains "POT contains $msgid" "$POT" "msgid \"$msgid\""
done

for msgid in \
    'Failed to apply rules: %s' \
    'Failed to remove rules: %s' \
    'List update failed: %s' \
    'The List was updated, but routing apply failed: %s' \
    'Unable to read logs: %s' \
    'Error: %s'
do
    assert_file_contains "POT preserves dynamic message: $msgid" "$POT" "msgid \"$msgid\""
done

assert_file_not_contains "POT removes WireGuard wording" "$POT" 'WireGuard'
assert_file_not_contains "POT removes Client Interfaces wording" "$POT" 'Client Interfaces'
assert_file_not_contains "POT removes combined Enabled/Updated status" "$POT" 'Enabled / Updated'

for view in "$LUCI"/htdocs/luci-static/resources/view/egress-manager/*.js; do
    assert_file_contains "$(basename "$view") has SPDX" "$view" 'SPDX-License-Identifier: MIT'
done

[ "$TESTS_FAILED" -eq 0 ]
