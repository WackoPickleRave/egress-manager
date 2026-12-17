#!/bin/sh
# SPDX-License-Identifier: MIT
# Generate the template with the official OpenWrt LuCI i18n scanner.

set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: $0 <openwrt-luci-checkout>" >&2
	exit 64
fi

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
package_dir="$project_dir/openwrt-luci/applications/luci-app-egress-manager"
luci_checkout=$(CDPATH='' cd -- "$1" && pwd)
scanner="$luci_checkout/build/i18n-scan.pl"

[ -x "$scanner" ] || {
	echo "Missing executable LuCI i18n scanner: $scanner" >&2
	exit 66
}

work_dir=$(mktemp -d)
cleanup() {
	rm -rf "$work_dir"
}
trap cleanup EXIT HUP INT TERM

mkdir -p "$work_dir/applications"
cp -R "$package_dir" "$work_dir/applications/"

(
	cd "$work_dir"
	"$scanner" applications/luci-app-egress-manager \
		> applications/luci-app-egress-manager/po/templates/egress-manager.pot
)

generated="$work_dir/applications/luci-app-egress-manager/po/templates/egress-manager.pot"
[ -s "$generated" ] || {
	echo "LuCI i18n scanner produced an empty template" >&2
	exit 1
}

cp "$generated" "$package_dir/po/templates/egress-manager.pot"
echo "Generated: $package_dir/po/templates/egress-manager.pot"
