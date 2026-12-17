#!/bin/sh
# SPDX-License-Identifier: MIT
# Compatibility wrapper: source acquisition now belongs to update.sh.

UPDATE_SH="${EGRESS_MANAGER_UPDATE_SH:-/usr/lib/egress-manager/update.sh}"
[ "$#" -eq 1 ] || {
    printf 'Usage: %s LIST_ID\n' "$0" >&2
    exit 2
}
exec "$UPDATE_SH" one "$1"
