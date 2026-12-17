#!/bin/bash
# Regression test: routing helper suite must restore shell state when sourced.

set -u

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ROUTING_SUITE="$PROJECT_DIR/tests/test-routing-detect.sh"
ORIGINAL_PATH=$PATH
ORIGINAL_EXIT_TRAP=$(trap -p EXIT || true)

cd "$PROJECT_DIR"
. "$ROUTING_SUITE" >/tmp/egress-manager-routing-suite-isolation.out

FAILED=0
if [ "$PATH" != "$ORIGINAL_PATH" ]; then
    echo "routing suite leaked PATH" >&2
    FAILED=1
fi
if [ "$(trap -p EXIT || true)" != "$ORIGINAL_EXIT_TRAP" ]; then
    echo "routing suite leaked EXIT trap" >&2
    FAILED=1
fi

exit "$FAILED"
