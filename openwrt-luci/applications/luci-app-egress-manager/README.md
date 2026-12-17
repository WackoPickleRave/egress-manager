# luci-app-egress-manager

## Installation

This package adds a LuCI interface for the standalone `egress-manager` service. It
depends on `luci-base` and `egress-manager`. It uses a native rpcd ucode module and does
not require Lua or `luci-lua-runtime`.

## Views

- Overview shows service, Group, Egress, List, address, and error state.
- Lists manages inline, local, and remote IPv4/CIDR or domain sources and binds
  each List to an Egress Group with explicit default fallback behavior.
- Egresses defines reusable OpenWrt networks, shared health checks, and whether
  each interface is managed externally or by Egress Manager.
- Groups assigns Egresses and per-Group priorities.
- Settings manages ingress interfaces, an optional WAN reply output device and
  routing table, the default Group, source schedule, health timing, logging, and
  advanced routing identifiers.
- Logs shows the last 100 matching system-log lines and refreshes in place.

All menu routes are declared in `root/usr/share/luci/menu.d`; there is no Lua
controller.

## `luci.egress-manager` RPC methods

Read methods are `status`, `runtime`, `list_status`, `logs`, `get_interfaces`,
`get_network_interfaces`, and `job_status`. Write methods are `apply`,
`cleanup`, `update_list`, `force_egress`, and `validate`. The ucode backend
validates identifiers and restricts validation to managed sources or absolute
paths configured in UCI.

## ACL

The ACL grants read access to runtime state, logs, interface choices, List
status, UCI configuration, and managed source files. Write access is limited
to the five mutating RPC methods, UCI changes, and managed inline sources.

## Development

Use `include ../../luci.mk`; it packages `htdocs`, `root`, and `po`
automatically. Check the package contract and ucode source before building in a
LuCI checkout:

```sh
bash tests/test-luci-package.sh
bash tests/test-rpcd.sh
ucode -c root/usr/share/rpcd/ucode/egress-manager.uc
```

## Translation workflow

English source strings are wrapped with LuCI `_()` calls. The template lives
at `po/templates/egress-manager.pot`. Translations should be maintained through the
OpenWrt Weblate workflow; this repository intentionally contains no language
catalogs.

## License

MIT. See [LICENSE](LICENSE).
