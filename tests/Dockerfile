FROM alpine:3.19

# Install tools similar to OpenWrt environment
RUN apk add --no-cache \
    bash \
    python3 \
    nftables \
    iproute2 \
    curl \
    ca-certificates \
    jq \
    shellcheck \
    sed \
    grep \
    coreutils \
    util-linux \
    procps \
    gawk

# Create required directories
RUN mkdir -p /etc/egress-manager/lists /etc/config /etc/iproute2 /var/log /var/lock \
    /etc/init.d /etc/hotplug.d/iface /etc/crontabs /usr/share/rpcd/ucode \
    /usr/share/rpcd/acl.d /usr/share/luci/menu.d \
    /www/luci-static/resources/view/egress-manager /src

# Copy the split packages as both runtime files and source contracts.
COPY openwrt-packages/net/egress-manager/files/usr/lib/egress-manager /usr/lib/egress-manager
COPY openwrt-packages/net/egress-manager/files/etc/config/egress-manager /etc/config/egress-manager
COPY openwrt-packages/net/egress-manager/files/etc/init.d/egress-manager /etc/init.d/egress-manager
COPY openwrt-packages/net/egress-manager/files/etc/uci-defaults/50-egress-manager /etc/uci-defaults/50-egress-manager
COPY openwrt-packages/net/egress-manager/files/etc/hotplug.d/iface/99-egress-manager /etc/hotplug.d/iface/99-egress-manager
COPY openwrt-luci/applications/luci-app-egress-manager/root/usr/share/rpcd/ucode/egress-manager.uc /usr/share/rpcd/ucode/egress-manager.uc
COPY openwrt-luci/applications/luci-app-egress-manager/root/usr/share/rpcd/acl.d/luci-app-egress-manager.json /usr/share/rpcd/acl.d/luci-app-egress-manager.json
COPY openwrt-luci/applications/luci-app-egress-manager/root/usr/share/luci/menu.d/luci-app-egress-manager.json /usr/share/luci/menu.d/luci-app-egress-manager.json
COPY openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/ /www/luci-static/resources/view/egress-manager/
COPY openwrt-packages /src/openwrt-packages
COPY openwrt-luci /src/openwrt-luci
COPY scripts /src/scripts
COPY tests /src/tests
COPY LICENSE README.md /src/
COPY docker/openwrt-opkg-install.sh /usr/local/bin/openwrt-opkg-install.sh
COPY docker/openwrt-apk-install.sh /usr/local/bin/openwrt-apk-install.sh

# Copy test mocks
COPY tests/mocks /usr/lib/egress-manager/mocks

# Copy test framework and test suites
COPY tests/lib /usr/lib/egress-manager/tests/lib
COPY tests/test-cidr.sh /usr/lib/egress-manager/tests/test-cidr.sh
COPY tests/test-sources.sh /usr/lib/egress-manager/tests/test-sources.sh
COPY tests/test-domain-resolve.sh /usr/lib/egress-manager/tests/test-domain-resolve.sh
COPY tests/test-update-list.sh /usr/lib/egress-manager/tests/test-update-list.sh
COPY tests/test-update-schedule.sh /usr/lib/egress-manager/tests/test-update-schedule.sh
COPY tests/test-routing-detect.sh /usr/lib/egress-manager/tests/test-routing-detect.sh
COPY tests/test-validate.sh /usr/lib/egress-manager/tests/test-validate.sh
COPY tests/test-fetch.sh /usr/lib/egress-manager/tests/test-fetch.sh
COPY tests/test-apply.sh /usr/lib/egress-manager/tests/test-apply.sh
COPY tests/test-apply-transaction.sh /usr/lib/egress-manager/tests/test-apply-transaction.sh
COPY tests/test-cleanup.sh /usr/lib/egress-manager/tests/test-cleanup.sh
COPY tests/test-cron.sh /usr/lib/egress-manager/tests/test-cron.sh
COPY tests/test-state.sh /usr/lib/egress-manager/tests/test-state.sh
COPY tests/test-error-handling.sh /usr/lib/egress-manager/tests/test-error-handling.sh
COPY tests/test-model.sh /usr/lib/egress-manager/tests/test-model.sh
COPY tests/test-migration.sh /usr/lib/egress-manager/tests/test-migration.sh
COPY tests/test-group-health.sh /usr/lib/egress-manager/tests/test-group-health.sh
COPY tests/test-group-routing.sh /usr/lib/egress-manager/tests/test-group-routing.sh
COPY tests/test-routing-profiles.py /usr/lib/egress-manager/tests/test-routing-profiles.py
COPY tests/test-rpcd.sh /usr/lib/egress-manager/tests/test-rpcd.sh
COPY tests/test-rpcd-runtime.sh /usr/lib/egress-manager/tests/test-rpcd-runtime.sh
COPY tests/test-wan-health.sh /usr/lib/egress-manager/tests/test-wan-health.sh
COPY tests/test-luci-lists-ui.sh /usr/lib/egress-manager/tests/test-luci-lists-ui.sh
COPY tests/test-luci-list-save-flow.sh /usr/lib/egress-manager/tests/test-luci-list-save-flow.sh
COPY tests/test-luci-egresses-ui.sh /usr/lib/egress-manager/tests/test-luci-egresses-ui.sh
COPY tests/test-luci-groups-ui.sh /usr/lib/egress-manager/tests/test-luci-groups-ui.sh
COPY tests/test-luci-settings-ui.sh /usr/lib/egress-manager/tests/test-luci-settings-ui.sh
COPY tests/test-luci-overview-ui.sh /usr/lib/egress-manager/tests/test-luci-overview-ui.sh
COPY tests/test-luci-logs-ui.sh /usr/lib/egress-manager/tests/test-luci-logs-ui.sh
COPY tests/test-openwrt-opkg-install.sh /usr/lib/egress-manager/tests/test-openwrt-opkg-install.sh
COPY tests/test-openwrt-apk-install.sh /usr/lib/egress-manager/tests/test-openwrt-apk-install.sh
COPY tests/test-backend-package.sh /usr/lib/egress-manager/tests/test-backend-package.sh
COPY tests/test-feed-ci.sh /usr/lib/egress-manager/tests/test-feed-ci.sh
COPY tests/test-luci-package.sh /usr/lib/egress-manager/tests/test-luci-package.sh
COPY tests/test-i18n.sh /usr/lib/egress-manager/tests/test-i18n.sh
COPY tests/test-pot-generator.sh /usr/lib/egress-manager/tests/test-pot-generator.sh
COPY tests/test-static-checks.sh /usr/lib/egress-manager/tests/test-static-checks.sh
COPY tests/test-sdk-build-script.sh /usr/lib/egress-manager/tests/test-sdk-build-script.sh
COPY tests/test-openwrt-docker-build.sh /usr/lib/egress-manager/tests/test-openwrt-docker-build.sh
COPY tests/test-qemu-smoke-script.sh /usr/lib/egress-manager/tests/test-qemu-smoke-script.sh
COPY tests/test-upstream-preparation.sh /usr/lib/egress-manager/tests/test-upstream-preparation.sh
COPY tests/test-cleanup-transaction.sh /usr/lib/egress-manager/tests/test-cleanup-transaction.sh
COPY tests/test-suite-isolation.sh /usr/lib/egress-manager/tests/test-suite-isolation.sh
COPY tests/test-routing-suite-isolation.sh /usr/lib/egress-manager/tests/test-routing-suite-isolation.sh
COPY tests/test-teardown-termination.sh /usr/lib/egress-manager/tests/test-teardown-termination.sh

# Copy test fixtures
COPY tests/fixtures /etc/egress-manager/fixtures

# Copy main test runner
COPY tests/run-tests.sh /usr/local/bin/run-tests.sh

# Make everything executable
RUN chmod +x /usr/lib/egress-manager/*.sh /usr/lib/egress-manager/mocks/* \
    /usr/lib/egress-manager/tests/test-*.sh \
    /usr/local/bin/openwrt-opkg-install.sh \
    /usr/local/bin/openwrt-apk-install.sh \
    /usr/local/bin/run-tests.sh \
    /src/scripts/build-openwrt-packages.sh \
    /src/scripts/build-openwrt-docker.sh \
    /src/scripts/generate-egress-manager-pot.sh \
    /src/scripts/prepare-upstream-submissions.sh \
    /src/scripts/qemu-smoke-openwrt.sh \
    /usr/share/rpcd/ucode/egress-manager.uc \
    /etc/init.d/egress-manager \
    /etc/uci-defaults/50-egress-manager

WORKDIR /src
CMD ["/usr/local/bin/run-tests.sh"]
