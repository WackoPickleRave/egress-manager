#!/bin/sh
# SPDX-License-Identifier: MIT
# job.sh - Run one long LuCI operation in the background so rpcd never blocks.

JOB_DIR="${EGRESS_MANAGER_JOB_DIR:-/var/run/egress-manager/job}"
LIB_DIR="${EGRESS_MANAGER_LIB_DIR:-/usr/lib/egress-manager}"
INIT_SCRIPT="${EGRESS_MANAGER_INIT_SCRIPT:-/etc/init.d/egress-manager}"
FORCED_DIR="${EGRESS_MANAGER_FORCED_DIR:-/var/run/egress-manager/forced}"

job_run() {
    local result

    case "$1" in
        apply)
            # Start the service when it was stopped from LuCI, then refresh
            # health and apply with current state.
            "$INIT_SCRIPT" start >/dev/null 2>&1 || true
            "$LIB_DIR/health.sh" apply
            ;;
        stop)
            "$INIT_SCRIPT" stop
            ;;
        force)
            # Runtime pin: health.sh prefers this Egress while it is online.
            # An empty Egress releases the pin and restores priority order.
            if [ -z "${3:-}" ]; then
                rm -f "$FORCED_DIR/$2"
            else
                mkdir -p "$FORCED_DIR" && printf '%s\n' "$3" > "$FORCED_DIR/$2" || return 1
            fi
            "$LIB_DIR/health.sh" apply
            ;;
        update_list)
            result=$("$LIB_DIR/update.sh" one "$2" 2>&1) || {
                printf '%s\n' "$result"
                return 1
            }
            printf '%s\n' "$result"
            case "$result" in
                *changed=1*)
                    "$LIB_DIR/apply.sh" || {
                        printf 'source_updated=1\n'
                        return 1
                    }
                    printf 'applied=1\n'
                    ;;
            esac
            ;;
        *)
            printf 'unknown operation: %s\n' "$1"
            return 2
            ;;
    esac
}

case "${1:-}" in
    start)
        shift
        mkdir -p "$JOB_DIR" || exit 1
        exec 7>"$JOB_DIR/lock"
        flock -n 7 || {
            printf 'another Egress Manager operation is running\n'
            exit 1
        }
        id="$(date +%s)-$$"
        rm -f "$JOB_DIR/rc"
        : > "$JOB_DIR/output"
        printf '%s\n' "$id" > "$JOB_DIR/id"
        # The child inherits fd 7 and keeps the lock until the job finishes.
        (
            export EGRESS_MANAGER_DEBUG=1
            job_run "$@" > "$JOB_DIR/output" 2>&1
            printf '%s\n' "$?" > "$JOB_DIR/rc.tmp"
            mv -f "$JOB_DIR/rc.tmp" "$JOB_DIR/rc"
        ) </dev/null >/dev/null 2>&1 &
        printf '%s\n' "$id"
        ;;
    running)
        [ -f "$JOB_DIR/lock" ] || exit 1
        exec 7>"$JOB_DIR/lock"
        ! flock -n 7
        ;;
    *)
        printf 'Usage: %s start apply|stop|update_list ID|force GROUP EGRESS | running\n' "$0" >&2
        exit 2
        ;;
esac
