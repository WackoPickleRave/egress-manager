## Pull request details

### Description

This adds `luci-app-egress-manager`, the LuCI interface for the
`egress-manager` service.

It provides JavaScript views for service status, IPv4/CIDR and domain Lists,
reusable Egresses, Egress Groups, settings, and logs. Menu entries and ACL
permissions are JSON-based, while the `luci.egress-manager` ubus object is
implemented as a native rpcd ucode module. No Lua controller or Lua runtime
dependency is introduced.

This pull request depends on the companion `openwrt/packages` pull request.
Add its URL here before submission: **BACKEND_PR_URL**.

### Screenshot or video of changes

Not included. The application was functionally exercised through its ubus
contract on an official OpenWrt QEMU image.

### Maintainer

Your Name <you@example.com>

---

## Tested on

**OpenWrt version:** OpenWrt 25.12.5

**LuCI version:** LuCI package built from the OpenWrt 25.12.5 feed

**Web browser(s):** LuCI resources and RPC contract tested without a manual
browser session

---

## Checklist

- [x] The application uses JavaScript views, JSON menu and ACL declarations,
  and native rpcd ucode.
- [x] The gettext template was generated with `build/i18n-scan.pl`.
- [x] Changed JavaScript, JSON, and Markdown files pass the repository ESLint
  configuration.
- [ ] Add the companion `openwrt/packages` PR URL before submission.
