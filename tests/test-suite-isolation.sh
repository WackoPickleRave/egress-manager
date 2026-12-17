#!/bin/bash
# Regression: sourced suites must not leak their fixture environment.

set -u

PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
TRANSACTION_SUITE="$PROJECT_DIR/tests/test-apply-transaction.sh"
ORIGINAL_PATH=$PATH
ORIGINAL_EXIT_TRAP=$(trap -p EXIT || true)

TRACKED_VARS="
UCI_CONFIG_DIR
EGRESS_MANAGER_COMMON_SH
EGRESS_MANAGER_LISTS_DIR
EGRESS_MANAGER_STATE_FILE
EGRESS_MANAGER_WAN_STATE_FILE
EGRESS_MANAGER_APPLY_LOCK_FILE
EGRESS_MANAGER_TEST_LOG
EGRESS_MANAGER_NFT_BIN
EGRESS_MANAGER_IP_BIN
"

cd "$PROJECT_DIR"
. "$TRANSACTION_SUITE" >/tmp/egress-manager-suite-isolation.out

FAILED=0
for name in $TRACKED_VARS; do
    if [ "${!name+x}" = "x" ]; then
        printf 'FAIL: transaction suite leaked %s=%s\n' "$name" "${!name}" >&2
        FAILED=1
    fi
done

if [ "$PATH" != "$ORIGINAL_PATH" ]; then
    printf 'FAIL: transaction suite changed PATH\n' >&2
    FAILED=1
fi

CURRENT_EXIT_TRAP=$(trap -p EXIT || true)
if [ "$CURRENT_EXIT_TRAP" != "$ORIGINAL_EXIT_TRAP" ]; then
    printf 'FAIL: transaction suite changed the EXIT trap\n' >&2
    FAILED=1
fi

exit "$FAILED"
