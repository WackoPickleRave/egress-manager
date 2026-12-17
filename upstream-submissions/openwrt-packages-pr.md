## Package Details

**Maintainer:** Your Name <you@example.com>

**Description:**

This adds `egress-manager`, an architecture-independent policy-based traffic
routing service. It accepts IPv4 addresses, CIDRs, and domain Lists, creates an
isolated nftables table, marks ingress traffic, and sends it through reusable
Egress Groups with application-owned policy-routing tables.

The service supports local, inline, and remote sources, per-domain
last-known-good A records, multiple ingress interfaces, shared Egress health,
automatic per-Group failover, and transactional apply and cleanup operations.
A safe feed CI test validates the installed source parser without changing
routing state.

The companion `luci-app-egress-manager` pull request will be opened against
`openwrt/luci` after this pull request receives a URL.

## Run Testing Details

- **OpenWrt Version:** 25.12.5 and 24.10.8
- **OpenWrt Target/Subtarget:** x86/64
- **OpenWrt Device:** official x86/64 generic image under QEMU

Testing covered official SDK builds for APK and IPK, package installation,
service start and reload, ubus status, nftables state, policy routing, reboot
persistence, and cleanup after service stop.

## Release Notes

Initial package release, version 1.0.0-r1.

## Formalities

- [x] I reviewed `CONTRIBUTING.md`.
- [x] The package has no downstream patches.
- [x] The package was compiled with the declared dependencies.
- [x] The installed service was run-tested on OpenWrt.
