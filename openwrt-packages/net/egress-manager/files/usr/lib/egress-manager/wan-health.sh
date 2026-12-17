#!/bin/sh
# SPDX-License-Identifier: MIT
# Compatibility entry point retained for upgrades and existing automation.

HEALTH_SH="${EGRESS_MANAGER_HEALTH_SH:-/usr/lib/egress-manager/health.sh}"
exec "$HEALTH_SH" "$@"
