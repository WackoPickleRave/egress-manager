# Upstream submission guide

The two packages must be submitted as separate pull requests against the
`master` branches of `openwrt/packages` and `openwrt/luci`.

## Required identity

Set the author identity independently in both checkouts before creating the
commits. The author and `Signed-off-by` identities must match.

```sh
git config user.name "Your Name"
git config user.email "you@example.com"
```

Do not use a GitHub noreply address. Verify the result with:

```sh
git config user.name
git config user.email
```

## Prepare clean checkouts

Create feature branches from the current upstream `master` branches. Suggested
branch names are `add-egress-manager-package` and `add-luci-app-egress-manager`.

From this project, copy both canonical trees into the clean checkouts:

```sh
scripts/prepare-upstream-submissions.sh \
    /path/to/openwrt-packages \
    /path/to/openwrt-luci
```

The command refuses to overwrite either destination tree. Review each checkout
independently:

```sh
git status --short
git diff --check
git diff --stat
```

## Submission order

1. Create the `openwrt/packages` commit using
   `openwrt-packages-commit-message.txt` and open the backend PR with
   `openwrt-packages-pr.md`.
2. Add the resulting backend PR URL to `openwrt-luci-pr.md`.
3. Create the `openwrt/luci` commit using
   `openwrt-luci-commit-message.txt`.
4. Open the LuCI PR as a draft because it depends on the backend PR.
5. Cross-link the LuCI PR from the backend PR after both URLs exist.

No generated APK or IPK files belong in either upstream pull request.

