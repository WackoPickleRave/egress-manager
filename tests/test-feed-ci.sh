#!/bin/bash
# Functional contract for the openwrt/packages feed CI test.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "OpenWrt feed CI"

BACKEND="${EGRESS_MANAGER_BACKEND_PACKAGE_DIR:-openwrt-packages/net/egress-manager}"
CI_TEST="$BACKEND/test.sh"

assert_file_exists "feed CI test exists" "$CI_TEST"

if [ -x "$CI_TEST" ] && [ -x /usr/lib/egress-manager/validate.sh ]; then
    assert_success "feed CI validates an installed egress-manager package" "$CI_TEST" egress-manager 1.0.0
    assert_failure "feed CI rejects an unknown package" "$CI_TEST" unknown-package 1.0.0
else
    fail "feed CI test is executable in the installed package environment" "missing executable or installed validator"
fi

[ "$TESTS_FAILED" -eq 0 ]
