#!/bin/ash

set -eu

SCRIPT="${OPKG_INSTALL_SCRIPT:-/work/docker/openwrt-opkg-install.sh}"

if [ ! -x "$SCRIPT" ]; then
    echo "FAIL: OpenWrt package installer is missing or not executable: $SCRIPT" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export TEST_STATE_DIR="$TMP_DIR/state"
export TEST_DOWNLOAD_LOG="$TMP_DIR/downloads.log"
export WGET_BIN="$TMP_DIR/wget"
export UCLIENT_FETCH_BIN="$TMP_DIR/uclient-fetch"
mkdir -p "$TEST_STATE_DIR"

cat > "$UCLIENT_FETCH_BIN" <<'EOF'
#!/bin/ash
printf '%s\n' "$*" >> "$TEST_DOWNLOAD_LOG"
EOF
chmod +x "$UCLIENT_FETCH_BIN"
ln -s "$UCLIENT_FETCH_BIN" "$WGET_BIN"

cat > "$TMP_DIR/opkg" <<'EOF'
#!/bin/ash
set -eu

command="$1"
counter="$TEST_STATE_DIR/$command"
attempt=0
[ ! -f "$counter" ] || attempt="$(cat "$counter")"
attempt=$((attempt + 1))
printf '%s\n' "$attempt" > "$counter"

"$WGET_BIN" "https://downloads.openwrt.org/$command"

case "$command" in
    update)
        [ "$attempt" -ge 3 ]
        ;;
    install)
        [ "$attempt" -ge 2 ]
        ;;
    *)
        exit 64
        ;;
esac
EOF
chmod +x "$TMP_DIR/opkg"

OPKG_BIN="$TMP_DIR/opkg" \
OPKG_RETRIES=3 \
OPKG_RETRY_DELAY=0 \
    "$SCRIPT" flock jsonfilter

[ "$(cat "$TEST_STATE_DIR/update")" = "3" ] || {
    echo "FAIL: opkg update was not retried up to success" >&2
    exit 1
}

[ "$(cat "$TEST_STATE_DIR/install")" = "2" ] || {
    echo "FAIL: opkg install was not retried up to success" >&2
    exit 1
}

if grep -Ev '^-4( |$)' "$TEST_DOWNLOAD_LOG" >/dev/null; then
    echo "FAIL: a package download was attempted without forced IPv4" >&2
    exit 1
fi

[ -L "$WGET_BIN" ] && [ "$(readlink "$WGET_BIN")" = "$UCLIENT_FETCH_BIN" ] || {
    echo "FAIL: the original wget symlink was not restored" >&2
    exit 1
}

echo "PASS: transient opkg failures are retried over IPv4"
