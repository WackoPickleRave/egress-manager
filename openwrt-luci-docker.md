# Local OpenWrt LuCI Docker Stand

This stand runs the official OpenWrt 25.12.5 x86/64 rootfs and installs LuCI
plus the local split `egress-manager` and `luci-app-egress-manager` files. The
build downloads the release rootfs from `downloads.openwrt.org` and verifies
its published SHA256 before extracting it. It is intended for UI and rpcd/UCI
checks on macOS-friendly Docker runtimes.

Start it:

```bash
docker compose up --build openwrt-luci
```

The Compose stand uses the Tetaneutral mirror for the signed OpenWrt package
feeds by default because the official CDN can time out from Docker networks.
Override the feed host when needed:

```bash
OPENWRT_DOWNLOADS_URL=https://downloads.openwrt.org docker compose up --build openwrt-luci
```

Open:

```text
http://localhost:8081
```

Useful commands:

```bash
docker compose exec openwrt-luci sh
docker compose exec openwrt-luci apk list -I
docker compose exec openwrt-luci ubus -v list luci.egress-manager
logread | grep egress-manager
ubus call system board
ubus call luci.egress-manager status
```

Notes:

- This container is for checking the web UI, LuCI routing, UCI saves, and rpcd
  methods.
- On Apple Silicon Macs this stand runs the official x86/64 OpenWrt rootfs
  under Docker emulation.
- Full routing behavior should still be validated on an OpenWrt VM or real
  router because Docker shares the host kernel and network model.
- The stand uses `apk` only. It does not install `opkg`, `luci-compat`, Lua, or
  a Lua controller.
- An unauthenticated request to `/cgi-bin/luci/` returns HTTP 403 with the
  `x-luci-login-required` header by design. The root document returns HTTP 200.
