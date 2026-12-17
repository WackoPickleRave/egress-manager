#!/bin/bash
# Retry contract for the OpenWrt APK installer.

set -eu

SCRIPT="${OPENWRT_APK_INSTALL_SCRIPT:-/work/docker/openwrt-apk-install.sh}"

if [ ! -x "$SCRIPT" ]; then
    echo "FAIL: OpenWrt APK installer is missing or not executable: $SCRIPT" >&2
    exit 1
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/state"

cat > "$TMP_DIR/apk" <<'EOF'
#!/bin/sh
set -eu

action="$1"
counter="$TEST_STATE_DIR/$action"
attempt=0
[ ! -f "$counter" ] || attempt=$(cat "$counter")
attempt=$((attempt + 1))
printf '%s\n' "$attempt" > "$counter"

case "$action" in
    update) [ "$attempt" -ge 3 ] ;;
    add) [ "$attempt" -ge 2 ] ;;
    *) exit 64 ;;
esac
EOF
chmod +x "$TMP_DIR/apk"

cat > "$TMP_DIR/downloader" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$TMP_DIR/downloader"
ln -s "$TMP_DIR/downloader" "$TMP_DIR/wget"
ORIGINAL_WGET_TARGET=$(readlink "$TMP_DIR/wget")

TEST_STATE_DIR="$TMP_DIR/state" \
APK_BIN="$TMP_DIR/apk" \
APK_RETRIES=3 \
APK_RETRY_DELAY=0 \
    /bin/sh "$SCRIPT" flock jsonfilter

[ "$(cat "$TMP_DIR/state/update")" = "3" ] || {
    echo "FAIL: apk update was not retried up to success" >&2
    exit 1
}

[ "$(cat "$TMP_DIR/state/add")" = "2" ] || {
    echo "FAIL: apk add was not retried up to success" >&2
    exit 1
}

[ -L "$TMP_DIR/wget" ] && [ "$(readlink "$TMP_DIR/wget")" = "$ORIGINAL_WGET_TARGET" ] || {
    echo "FAIL: APK installer modified a downloader symlink" >&2
    exit 1
}

echo "PASS: transient apk failures are retried without downloader rewrites"
