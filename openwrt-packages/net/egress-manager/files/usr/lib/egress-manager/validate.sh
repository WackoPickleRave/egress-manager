#!/bin/sh
# SPDX-License-Identifier: MIT
# validate.sh - Strictly validate and count an IP or domain List source.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
SOURCE_SH="${EGRESS_MANAGER_SOURCE_SH:-/usr/lib/egress-manager/source.sh}"
# shellcheck disable=SC1090
. "$COMMON_SH"
# shellcheck disable=SC1090
. "$SOURCE_SH"

FILE="${1:-}"
CONTENT_TYPE="${2:-ip}"

if [ -z "$FILE" ]; then
    printf 'Usage: %s <file> [ip|domain]\n' "$0" >&2
    exit 2
fi
if [ ! -f "$FILE" ]; then
    printf '0\n'
    exit 1
fi
case "$CONTENT_TYPE" in ip|domain) ;; *)
    printf '0\n'
    exit 2
    ;;
esac

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT
if [ "$CONTENT_TYPE" = "domain" ]; then
    normalize_domain_source "$FILE" "$WORK_DIR/normalized" || {
        printf '0\n'
        exit 1
    }
else
    normalize_ip_source "$FILE" "$WORK_DIR/normalized" || {
        printf '0\n'
        exit 1
    }
fi

COUNT=$(wc -l < "$WORK_DIR/normalized" | tr -d ' ')
[ "$COUNT" -gt 0 ] || {
    printf '0\n'
    exit 1
}
printf '%s\n' "$COUNT"
