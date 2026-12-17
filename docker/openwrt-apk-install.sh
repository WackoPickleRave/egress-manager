#!/bin/ash
# SPDX-License-Identifier: MIT

set -eu

APK_BIN="${APK_BIN:-apk}"
APK_RETRIES="${APK_RETRIES:-5}"
APK_RETRY_DELAY="${APK_RETRY_DELAY:-3}"

retry_apk() {
    local action="$1"
    local attempt=1
    local rc
    shift

    while :; do
        if "$APK_BIN" "$action" "$@"; then
            return 0
        else
            rc=$?
        fi

        if [ "$attempt" -ge "$APK_RETRIES" ]; then
            echo "apk $action failed after $attempt attempts (exit $rc)" >&2
            return "$rc"
        fi

        echo "apk $action failed (exit $rc), retrying ($attempt/$APK_RETRIES)..." >&2
        [ "$APK_RETRY_DELAY" -eq 0 ] || sleep "$APK_RETRY_DELAY"
        attempt=$((attempt + 1))
    done
}

[ "$#" -gt 0 ] || {
    echo "No packages requested" >&2
    exit 64
}

retry_apk update
retry_apk add "$@"
