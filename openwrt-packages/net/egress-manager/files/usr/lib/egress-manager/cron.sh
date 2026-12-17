#!/bin/sh
# SPDX-License-Identifier: MIT
# cron.sh - Scheduled source refresh and one routing reconciliation.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
# shellcheck disable=SC1090
. "$COMMON_SH"

UPDATE_SH="${EGRESS_MANAGER_UPDATE_SH:-/usr/lib/egress-manager/update.sh}"
APPLY_SH="${EGRESS_MANAGER_APPLY_SH:-/usr/lib/egress-manager/apply.sh}"
CRON_LOCK_FILE="${EGRESS_MANAGER_CRON_LOCK_FILE:-/var/lock/egress-manager.cron}"

# A slow run (many domains, DNS down) can outlast the hour; skip instead of piling up.
mkdir -p "${CRON_LOCK_FILE%/*}" || exit 1
exec 9>"$CRON_LOCK_FILE"
if ! flock -n 9; then
    log_msg warn "cron.sh: previous update still running; skipping this run"
    exit 0
fi

if [ "$(uci_get_global "enabled" "1")" != "1" ] || \
   [ "$(uci_get_global "auto_update" "1")" != "1" ]; then
    exit 0
fi

# Remote sources refresh once a day at update_hour. Domain A records rotate
# much faster (CDNs), so domain Lists re-resolve on every hourly run.
SCOPE=scheduled
if [ "${1:-}" = "scheduled" ]; then
    UPDATE_HOUR=$(parse_uint "$(uci_get_global "update_hour" "4")") || exit 0
    [ "$UPDATE_HOUR" -le 23 ] || exit 0
    CURRENT_HOUR=$(date '+%H')
    CURRENT_HOUR=$(parse_uint "$CURRENT_HOUR") || exit 0
    [ "$CURRENT_HOUR" -eq "$UPDATE_HOUR" ] || SCOPE=domains
fi

RESULT=$("$UPDATE_SH" "$SCOPE" 2>&1)
RC=$?
[ "$RC" -eq 0 ] || log_msg warn "cron.sh: update cycle returned $RC"
case "$RESULT" in
    *changed=1*) "$APPLY_SH" ;;
esac
exit 0
