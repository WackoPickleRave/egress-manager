#!/bin/sh
# SPDX-License-Identifier: MIT
# Copy the canonical packages into checked-out OpenWrt feed repositories.

set -eu

if [ "$#" -ne 2 ]; then
	echo "Usage: $0 <openwrt-packages-repo> <openwrt-luci-repo>" >&2
	exit 64
fi

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
packages_repo="$1"
luci_repo="$2"

[ -f "$packages_repo/CONTRIBUTING.md" ] || {
	echo "Not an openwrt/packages checkout: $packages_repo" >&2
	exit 66
}
[ -f "$luci_repo/luci.mk" ] || {
	echo "Not an openwrt/luci checkout: $luci_repo" >&2
	exit 66
}

if [ -e "$packages_repo/net/egress-manager" ] || \
	[ -e "$luci_repo/applications/luci-app-egress-manager" ]; then
	echo "Refusing to overwrite an existing upstream package tree" >&2
	exit 73
fi

cp -R "$project_dir/openwrt-packages/net/egress-manager" "$packages_repo/net/"
cp -R "$project_dir/openwrt-luci/applications/luci-app-egress-manager" "$luci_repo/applications/"

echo "Prepared: $packages_repo/net/egress-manager"
echo "Prepared: $luci_repo/applications/luci-app-egress-manager"
