#!/bin/ash

set -eu

OPKG_BIN="${OPKG_BIN:-opkg}"
OPKG_RETRIES="${OPKG_RETRIES:-5}"
OPKG_RETRY_DELAY="${OPKG_RETRY_DELAY:-3}"
WGET_BIN="${WGET_BIN:-/usr/bin/wget}"
UCLIENT_FETCH_BIN="${UCLIENT_FETCH_BIN:-/bin/uclient-fetch}"
WGET_BACKUP="${WGET_BIN}.egress-manager-original"
WGET_WRAPPED=0

restore_wget() {
    [ "$WGET_WRAPPED" -eq 1 ] || return 0

    rm -f "$WGET_BIN"
    mv "$WGET_BACKUP" "$WGET_BIN"
    WGET_WRAPPED=0
}

force_ipv4_wget() {
    [ -x "$UCLIENT_FETCH_BIN" ] || {
        echo "IPv4 downloader is not executable: $UCLIENT_FETCH_BIN" >&2
        return 1
    }
    [ -e "$WGET_BIN" ] || [ -L "$WGET_BIN" ] || {
        echo "wget is missing: $WGET_BIN" >&2
        return 1
    }
    [ ! -e "$WGET_BACKUP" ] && [ ! -L "$WGET_BACKUP" ] || {
        echo "Temporary wget backup already exists: $WGET_BACKUP" >&2
        return 1
    }

    mv "$WGET_BIN" "$WGET_BACKUP"
    printf '%s\n' \
        '#!/bin/ash' \
        "exec \"$UCLIENT_FETCH_BIN\" -4 \"\$@\"" > "$WGET_BIN"
    chmod +x "$WGET_BIN"
    WGET_WRAPPED=1
}

retry_opkg() {
    local action="$1"
    local attempt=1
    local rc
    shift

    while :; do
        if "$OPKG_BIN" "$action" "$@"; then
            return 0
        else
            rc=$?
        fi

        if [ "$attempt" -ge "$OPKG_RETRIES" ]; then
            echo "opkg $action failed after $attempt attempts (exit $rc)" >&2
            return "$rc"
        fi

        echo "opkg $action failed (exit $rc), retrying ($attempt/$OPKG_RETRIES)..." >&2
        [ "$OPKG_RETRY_DELAY" -eq 0 ] || sleep "$OPKG_RETRY_DELAY"
        attempt=$((attempt + 1))
    done
}

[ "$#" -gt 0 ] || {
    echo "No packages requested" >&2
    exit 64
}

trap restore_wget EXIT
trap 'exit 130' HUP INT TERM

force_ipv4_wget
retry_opkg update
retry_opkg install "$@"
