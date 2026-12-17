# egress-manager

## Installation

`egress-manager` is the standalone backend package for Egress Manager. Install it
from an OpenWrt feed, then edit `/etc/config/egress-manager` and start the service.

```sh
/etc/init.d/egress-manager enable
/etc/init.d/egress-manager start
```

The package does not require LuCI.

## Service commands

```sh
/etc/init.d/egress-manager start
/etc/init.d/egress-manager stop
/etc/init.d/egress-manager restart
/usr/lib/egress-manager/apply.sh
/usr/lib/egress-manager/cleanup.sh
/usr/lib/egress-manager/health.sh once
/usr/lib/egress-manager/update.sh one LIST_ID
/usr/lib/egress-manager/update.sh all
/usr/lib/egress-manager/update.sh changed
/usr/lib/egress-manager/update.sh scheduled
```

## UCI configuration

The `global` section controls service enablement, the default Group, ingress
interfaces, source refreshes, health timing, logging, and routing identifier
bases. A named `egress` section defines one reusable OpenWrt logical network
and its shared health check. A named `group` contains `group_member` references
to Egresses with independent priorities. A named `list` targets one Group.

Traffic entering through an `ingress_interface` is matched against Lists.
Unmatched traffic uses `default_group`. If a List's Group is unavailable,
`fallback_default=1` sends it through the default Group; with
`fallback_default=0`, matching traffic is blocked. Health selection is
automatic for every enabled Egress, including Egresses that are not currently
assigned to a Group. The default Check Command pings the gateway learned from
the Egress device (`{gateway}`), rather than a fixed Internet address. On a
point-to-point tunnel without a gateway (WireGuard, tun), `{gateway}` probes
the configured `probe_target` (default `8.8.8.8`) through the device instead.
Custom commands can use `{network}`, `{device}`, `{gateway}`, and `{target}`
placeholders, may contain pipes, and are stopped after 15 seconds. Check
Commands run as root through `sh -c`, so write access to the `egress-manager`
UCI configuration is equivalent to root access.

When a Group switches to another Egress, connections pinned to the previous
Egress are removed from conntrack so clients reconnect through the new path.
Configuration changes are reconciled in place; established connections on
unchanged paths are kept.

For router-local replies, `wan_reply_device` and `wan_reply_table` optionally
create a dedicated routing table (including local/LAN/ingress/target-device
routes and a default route) and source-address policy rule. The gateway and
source IPv4 are discovered from the selected device; if the device temporarily
lacks a gateway or IPv4 address, apply logs a warning and skips manual WAN
reply routing rather than aborting Group routing. The rule priority is one less
than `mark_rule_priority_base`, so it precedes Group mark rules. Leave both
values empty to disable the feature. This does not affect port-forwarded
traffic.

By default, `tcp_mss_clamp=1` clamps forwarded IPv4 TCP SYN MSS to the egress
path MTU (and clamps ingress SYN MSS on active tunnel devices with MTU below
1500) to avoid path-MTU stalls. Set `tcp_mss_clamp=0` to disable MSS clamping.

A failed check leaves the Egress network active so later health cycles can retry
it. If every Egress in the default Group is offline, routing stays on the last
selected default Egress and reports the Group as degraded. When no previous
selection exists, the highest-priority enabled member is used as that degraded
fallback.

Egress interfaces are externally managed by default. With
`externally_managed=1`, Egress Manager checks and routes through the configured
OpenWrt network but never calls `ifup` or `ifdown` for it. Set the option to `0`
only when Egress Manager should control that network's interface state.

The package preserves `/etc/config/egress-manager`, inline List sources, and
domain last-known-good caches across upgrades and sysupgrade.

## List sources and content

- `local` reads entries from an absolute configured file path.
- `inline` reads `/etc/egress-manager/sources/<list-id>.source`.
- `remote` downloads an HTTP or HTTPS source and publishes it only after
  successful validation.

Set `option json_path` to a `jsonfilter` expression (leading `@` is added
automatically when omitted) to extract entries from a JSON source before
normalization. Examples: `ru.msk[*]`, `response.servers[*].host`, or
`response.servers[@.type="SteamCache"].host`. Legacy ordered `list json_key`
options (`list json_key 'ru'`, `list json_key 'msk'`) remain supported when
`json_path` is unset.

`content_type=ip` accepts IPv4 addresses and CIDRs; bare addresses become
`/32`. `content_type=domain` accepts plain DNS names and resolves all IPv4 A
records. A failed domain retains only its own previous address set while other
domains receive fresh results. URLs, wildcard names, embedded ports, and IPv4
literals are skipped in domain mode. Invalid entries never reject a whole
List: up to 20 are reported in the List status, which becomes `degraded`, and
the remaining valid entries are used. Blank lines and `#` or `//` comments are
supported in both modes.

Remote sources refresh daily at `update_hour`; domain Lists re-resolve every
hour. Domain routing uses the router's own resolver, so clients using DoH or
another DNS server may receive addresses that are not in the List.

Routing is IPv4-only. By default (`block_ingress_ipv6=0`), IPv6 traffic is not
classified and follows the main IPv6 routing table; set `block_ingress_ipv6=1`
(requires an `inet` `nft_table` family) or disable IPv6 on ingress interfaces
if List traffic must never bypass its Group.

## nftables and iproute2 behavior

The apply operation validates a complete nftables transaction before changing
live state. Every enabled Group owns a mark, routing table, policy rule, and
two interval sets for fallback and fail-closed behavior. State is written only
after nftables and routing changes succeed. Cleanup removes the exact tuples
recorded as application-owned and leaves unrelated policy rules untouched. The
optional WAN reply source rule and default route are also tracked exactly.

## Dependencies

`ip-full`, `nftables-json`, `kmod-nft-fib`, `curl`, `ca-bundle`, `flock`, `jsonfilter`,
`resolveip`, and `conntrack`.

## Diagnostics

Inspect `/var/run/egress-manager/state.json`,
`/var/run/egress-manager/egresses.json`,
`/var/run/egress-manager/groups.json`, and
`/etc/egress-manager/list-status/<list-id>.json`. System log messages use the
`egress-manager` tag. Validate source content with:

```sh
/usr/lib/egress-manager/validate.sh /absolute/path/to/list.zone
/usr/lib/egress-manager/validate.sh /absolute/path/to/domains.txt domain
```

## License

MIT. See [LICENSE](LICENSE).
