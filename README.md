# Egress Manager for OpenWrt

Policy-based IPv4 egress routing manager for OpenWrt with a native LuCI web interface.

Egress Manager installs transactional `nftables` and `iproute2` policy-routing rules that steer ingress traffic through reusable **Egresses** and priority-ordered **Groups**. Traffic is matched against **Lists** of IPv4 addresses, CIDRs, or DNS domains loaded from inline definitions, local files, or remote HTTP(S) sources.

## Features

- **Flexible Lists**: Supports IPv4 addresses, CIDRs, and domain names from inline, local file, or remote HTTP(S) sources (including JSON extraction via `jsonfilter` expressions).
- **Resilient DNS Resolution**: Re-resolves domain Lists hourly and keeps per-domain last-known-good IPv4 A records when DNS partially fails.
- **Reusable Egresses & Groups**: Define OpenWrt logical networks once, attach shared health checks, and combine them into Groups with per-Group priorities and automatic failover.
- **Transactional Apply & Cleanup**: Validates complete `nftables` transactions before touching live rules, reconciles changes in place, and cleans up only application-owned rules and tables.
- **Optional WAN Reply Routing**: Keeps router-local replies on a selected WAN device (`wan_reply_device` / `wan_reply_table`) while preserving local-subnet routes and degrading non-fatally if the interface is temporarily down.
- **Path-MTU Safety**: Automatically clamps forwarded TCP SYN MSS (`tcp_mss_clamp=1`) to prevent stalls on tunnel interfaces.
- **Modern LuCI UI**: Pure JavaScript views, JSON menu/ACL declarations, and a native `rpcd` ucode backend — no Lua runtime required.

## Supported OpenWrt Versions

- **OpenWrt 25.12 and newer** (`apk`) — primary target
- **OpenWrt 24.10** (`opkg`) — compatibility target

Older OpenWrt releases are not supported.

## Installation

Download the `egress-manager` and `luci-app-egress-manager` packages for your OpenWrt release from **GitHub Releases** (or build them locally, see [Building Packages](#building-packages)), copy them to `/tmp` on your router, and install them.

### OpenWrt 25.12+ (`apk`)

```sh
apk update
apk add --allow-untrusted /tmp/egress-manager-*.apk /tmp/luci-app-egress-manager-*.apk
/etc/init.d/egress-manager enable
/etc/init.d/egress-manager start
```

### OpenWrt 24.10 (`opkg`)

```sh
opkg update
opkg install /tmp/egress-manager_*.ipk /tmp/luci-app-egress-manager_*.ipk
/etc/init.d/egress-manager enable
/etc/init.d/egress-manager start
```

### Deploy Local Builds to a Router

To build (optionally), upload, and install packages on your router interactively over SSH:

```sh
./scripts/deploy-openwrt.sh
```

Or pass options directly:

```sh
./scripts/deploy-openwrt.sh --host 192.168.1.1 --release 25.12.5 --build
./scripts/deploy-openwrt.sh --host 192.168.1.1 --release 24.10.8 --skip-build
```

Run `./scripts/deploy-openwrt.sh --help` for all supported flags.

## Architecture

The project is split into two upstream-style OpenWrt packages:

- **`egress-manager`** (`openwrt-packages/net/egress-manager`) — standalone backend service. Owns UCI configuration, `procd` lifecycle, List materialization, DNS resolution, shared Egress health checks, `nftables`, policy routing, and runtime state. Does not require LuCI.
- **`luci-app-egress-manager`** (`openwrt-luci/applications/luci-app-egress-manager`) — LuCI JavaScript views, JSON menu/ACL definitions, and native `rpcd` ucode RPC module. Depends on `egress-manager` and `luci-base`.

See [openwrt-packages/net/egress-manager/README.md](openwrt-packages/net/egress-manager/README.md) and [openwrt-luci/applications/luci-app-egress-manager/README.md](openwrt-luci/applications/luci-app-egress-manager/README.md) for detailed UCI, RPC, and service documentation.

## Repository Layout

- `openwrt-packages/net/egress-manager` — backend package for the OpenWrt packages feed.
- `openwrt-luci/applications/luci-app-egress-manager` — LuCI package for the OpenWrt LuCI feed.
- `scripts` — reproducible SDK build, Docker build, router deploy, QEMU smoke, and upstream preparation scripts.
- `docker` — Dockerfiles and helper scripts for local LuCI and SDK containers.
- `tests` — package-contract, behavior, RPC, and UI test suites.
- `upstream-submissions` — templates and instructions for submitting packages to `openwrt/packages` and `openwrt/luci`.

## Building Packages

### Linux x86_64 (native SDK)

```sh
./scripts/build-openwrt-packages.sh --dry-run 25.12.5
./scripts/build-openwrt-packages.sh --dry-run 24.10.8
./scripts/build-openwrt-packages.sh 25.12.5
./scripts/build-openwrt-packages.sh 24.10.8
```

Built packages and `SHA256SUMS` are written to `artifacts/<release>/`.

### macOS / Non-x86_64 (cached Docker SDK)

Use the Docker wrapper to build inside a `linux/amd64` container while caching the OpenWrt SDK and feeds across runs:

```sh
./scripts/build-openwrt-docker.sh 25.12.5
./scripts/build-openwrt-docker.sh 24.10.8
./scripts/build-openwrt-docker.sh 25.12.5 24.10.8
```

Image and cache volume names can be customized with environment variables:

```sh
OPENWRT_SDK_IMAGE=my-openwrt-sdk:bookworm \
OPENWRT_SDK_CACHE_VOLUME=my-openwrt-sdk-cache \
./scripts/build-openwrt-docker.sh 25.12.5
```

To reset cached SDK state:

```sh
docker volume rm egress-manager-openwrt-sdk-cache
docker image rm egress-manager-openwrt-sdk:bookworm
```

## Local LuCI Preview

To test the LuCI views and `rpcd` ucode backend locally in Docker, see [openwrt-luci-docker.md](openwrt-luci-docker.md).

## Development & Testing

Run local contract tests from the repository root. The full behavior suite runs inside a privileged Alpine container because it creates temporary network interfaces, `nftables` tables, routes, and policy rules:

```sh
bash tests/test-backend-package.sh
bash tests/test-luci-package.sh
bash tests/test-rpcd.sh
docker build -f tests/Dockerfile -t egress-manager-tests .
docker run --rm --privileged --cap-add NET_ADMIN egress-manager-tests
```

QEMU smoke testing (after building `25.12.5` artifacts):

```sh
./scripts/qemu-smoke-openwrt.sh --dry-run
./scripts/qemu-smoke-openwrt.sh
```

## Upstream Submission

Submit `openwrt-packages/net/egress-manager` as a pull request to `openwrt/packages`, and `openwrt-luci/applications/luci-app-egress-manager` separately to `openwrt/luci`. See [upstream-submissions/README.md](upstream-submissions/README.md) for the workflow.

## License

MIT. See [LICENSE](LICENSE).
