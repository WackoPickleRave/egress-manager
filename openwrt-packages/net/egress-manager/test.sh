#!/bin/sh
# SPDX-License-Identifier: MIT

case "${1:-}" in
egress-manager)
	;;
*)
	echo "Unsupported package: ${1:-}" >&2
	exit 1
	;;
esac

fixture=$(mktemp) || exit 1
trap 'rm -f "$fixture"' EXIT HUP INT TERM
printf '198.51.100.0/24\n' > "$fixture"

count=$(/usr/lib/egress-manager/validate.sh "$fixture") || exit 1
[ "$count" = '1' ]
