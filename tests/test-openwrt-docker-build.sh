#!/bin/bash
# Contract for the cached Docker SDK build wrapper.

set -eu

SCRIPT="${OPENWRT_DOCKER_BUILD_SCRIPT:-scripts/build-openwrt-docker.sh}"
PROJECT_DIR="${OPENWRT_DOCKER_PROJECT_DIR:-$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT HUP INT TERM

DOCKER_LOG="$TEST_DIR/docker.log"
FAKE_DOCKER="$TEST_DIR/docker"

cat > "$FAKE_DOCKER" <<'EOF'
#!/bin/sh
{
    printf '%s' "$1"
    shift
    for argument in "$@"; do
        printf '\t%s' "$argument"
    done
    printf '\n'
} >> "$DOCKER_LOG"
EOF
chmod +x "$FAKE_DOCKER"

DOCKER_LOG="$DOCKER_LOG" \
OPENWRT_DOCKER_BIN="$FAKE_DOCKER" \
OPENWRT_SDK_IMAGE='egress-manager-sdk:test' \
OPENWRT_SDK_CACHE_VOLUME='egress-manager-cache-test' \
OPENWRT_DOWNLOADS_URL='https://mirror.example.test' \
    "$SCRIPT" 24.10.8 25.12.5

[ "$(wc -l < "$DOCKER_LOG" | tr -d ' ')" -eq 2 ] || {
    echo "FAIL: wrapper did not issue exactly one image build and one container run" >&2
    exit 1
}

BUILD_CALL=$(sed -n '1p' "$DOCKER_LOG")
RUN_CALL=$(sed -n '2p' "$DOCKER_LOG")

for required_argument in \
    $'build\t--platform\tlinux/amd64' \
    $'--file\t'"$PROJECT_DIR"$'/docker/openwrt-sdk.Dockerfile' \
    $'--tag\tegress-manager-sdk:test' \
    "$PROJECT_DIR/docker"; do
    case "$BUILD_CALL" in
        *"$required_argument"*) ;;
        *) echo "FAIL: image build is missing '$required_argument': $BUILD_CALL" >&2; exit 1 ;;
    esac
done

for required_argument in \
    $'--platform\tlinux/amd64' \
    $'--env\tOPENWRT_SDK_CACHE_DIR=/var/cache/openwrt-sdk' \
    $'--env\tOPENWRT_DOWNLOADS_URL=https://mirror.example.test' \
    $'--volume\tegress-manager-cache-test:/var/cache/openwrt-sdk' \
    $'--volume\t'"$PROJECT_DIR"$':/workspace' \
    $'--workdir\t/workspace' \
    $'egress-manager-sdk:test\t24.10.8\t25.12.5'; do
    case "$RUN_CALL" in
        *"$required_argument"*) ;;
        *) echo "FAIL: container run is missing '$required_argument': $RUN_CALL" >&2; exit 1 ;;
    esac
done

: > "$DOCKER_LOG"
set +e
DOCKER_LOG="$DOCKER_LOG" OPENWRT_DOCKER_BIN="$FAKE_DOCKER" "$SCRIPT" >/dev/null 2>&1
RC=$?
set -e
[ "$RC" -eq 64 ] && [ ! -s "$DOCKER_LOG" ] || {
    echo "FAIL: an empty release list must fail before Docker is called" >&2
    exit 1
}

echo "PASS: Docker SDK wrapper preserves image and per-release build caches"
