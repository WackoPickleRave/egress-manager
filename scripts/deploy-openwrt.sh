#!/bin/bash
# SPDX-License-Identifier: MIT
# Build (optional), upload, and install egress-manager packages on an OpenWrt router.

set -euo pipefail

usage() {
    cat >&2 <<EOF
Usage: $0 [OPTIONS]

Interactive helper that builds (optionally), uploads, and installs
egress-manager and luci-app-egress-manager on an OpenWrt router over SSH.

Options:
  --host HOST          Router IP address or hostname (prompted if omitted)
  --user USER          SSH username (default: root)
  --port PORT          SSH port (default: 22)
  --release RELEASE    OpenWrt release: 25.12.5 (apk) or 24.10.8 (ipk)
  --build              Build packages via Docker SDK before deploying
  --skip-build         Use existing artifacts without prompting to rebuild
  --yes                Skip confirmation prompts
  -h, --help           Show this help message

Examples:
  $0
  $0 --host 192.168.1.1 --release 24.10.8 --build
  $0 --host 192.168.1.1 --release 25.12.5 --skip-build --yes
EOF
    exit "${1:-0}"
}

host=""
user="root"
port="22"
release=""
build_mode=""
assume_yes=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --host)
            [ "$#" -ge 2 ] || usage 64
            host="$2"
            shift 2
            ;;
        --user)
            [ "$#" -ge 2 ] || usage 64
            user="$2"
            shift 2
            ;;
        --port)
            [ "$#" -ge 2 ] || usage 64
            port="$2"
            shift 2
            ;;
        --release)
            [ "$#" -ge 2 ] || usage 64
            release="$2"
            shift 2
            ;;
        --build)
            build_mode="yes"
            shift
            ;;
        --skip-build)
            build_mode="no"
            shift
            ;;
        --yes)
            assume_yes=1
            shift
            ;;
        -h|--help)
            usage 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage 64
            ;;
    esac
done

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

if [ -z "$host" ]; then
    read -r -p "Router address (IP or hostname, e.g. 192.168.1.1): " host
fi
if [ -z "$host" ]; then
    echo "Error: router address is required." >&2
    exit 64
fi

if [ -z "$release" ]; then
    echo "Select OpenWrt target release:"
    echo "  1) 25.12.5 (apk)"
    echo "  2) 24.10.8 (ipk)"
    read -r -p "Choice [1]: " choice
    case "${choice:-1}" in
        1|25.12.5) release="25.12.5" ;;
        2|24.10.8) release="24.10.8" ;;
        *)
            echo "Error: unsupported choice '$choice'." >&2
            exit 64
            ;;
    esac
fi

case "$release" in
    25.12.*)
        pkg_ext="apk"
        pkg_mgr="apk"
        ;;
    24.10.*)
        pkg_ext="ipk"
        pkg_mgr="opkg"
        ;;
    *)
        echo "Error: unsupported release '$release' (expected 25.12.x or 24.10.x)." >&2
        exit 64
        ;;
esac

artifact_dir="$project_dir/artifacts/$release"

shopt -s nullglob
existing_pkgs=("$artifact_dir"/egress-manager*."$pkg_ext" "$artifact_dir"/luci-app-egress-manager*."$pkg_ext")
shopt -u nullglob

if [ -z "$build_mode" ]; then
    if [ "${#existing_pkgs[@]}" -lt 2 ]; then
        echo "Built .$pkg_ext packages for $release were not found in $artifact_dir."
        if [ "$assume_yes" -eq 1 ]; then
            build_mode="yes"
        else
            read -r -p "Build them now with scripts/build-openwrt-docker.sh? [Y/n]: " answer
            case "${answer:-Y}" in
                [Yy]*) build_mode="yes" ;;
                *) build_mode="no" ;;
            esac
        fi
    elif [ "$assume_yes" -eq 0 ]; then
        read -r -p "Existing .$pkg_ext packages found in $artifact_dir. Rebuild before deploying? [y/N]: " answer
        case "${answer:-N}" in
            [Yy]*) build_mode="yes" ;;
            *) build_mode="no" ;;
        esac
    else
        build_mode="no"
    fi
fi

if [ "$build_mode" = "yes" ]; then
    "$project_dir/scripts/build-openwrt-docker.sh" "$release"
fi

shopt -s nullglob
backend_pkgs=("$artifact_dir"/egress-manager*."$pkg_ext")
luci_pkgs=("$artifact_dir"/luci-app-egress-manager*."$pkg_ext")
shopt -u nullglob

if [ "${#backend_pkgs[@]}" -ne 1 ] || [ "${#luci_pkgs[@]}" -ne 1 ]; then
    echo "Error: expected exactly one egress-manager and one luci-app-egress-manager .$pkg_ext in $artifact_dir." >&2
    exit 1
fi

backend_pkg="${backend_pkgs[0]}"
luci_pkg="${luci_pkgs[0]}"
backend_base=$(basename -- "$backend_pkg")
luci_base=$(basename -- "$luci_pkg")
target="${user}@${host}"

echo ""
echo "Deployment summary:"
echo "  Target:   $target (port $port)"
echo "  Release:  $release ($pkg_mgr)"
echo "  Backend:  $backend_base"
echo "  LuCI app: $luci_base"
echo ""

if [ "$assume_yes" -eq 0 ]; then
    read -r -p "Upload and install on $target? [y/N]: " confirm
    case "${confirm:-N}" in
        [Yy]*) ;;
        *)
            echo "Aborted."
            exit 0
            ;;
    esac
fi

ssh_opts=(-p "$port")
scp_opts=(-O -P "$port")

echo "Cleaning previous temporary packages on $target..."
ssh "${ssh_opts[@]}" "$target" \
    "rm -f /tmp/egress-manager*.${pkg_ext} /tmp/luci-app-egress-manager*.${pkg_ext}"

echo "Uploading packages to $target:/tmp/..."
scp "${scp_opts[@]}" "$backend_pkg" "$luci_pkg" "${target}:/tmp/"

echo "Installing packages on $target..."
if [ "$pkg_mgr" = "apk" ]; then
    ssh "${ssh_opts[@]}" "$target" \
        "apk add --allow-untrusted '/tmp/${backend_base}' '/tmp/${luci_base}' && rm -f '/tmp/${backend_base}' '/tmp/${luci_base}'"
else
    ssh "${ssh_opts[@]}" "$target" \
        "opkg install --force-reinstall '/tmp/${backend_base}' '/tmp/${luci_base}' && rm -f '/tmp/${backend_base}' '/tmp/${luci_base}'"
fi

echo "Done. Packages installed on $target."
