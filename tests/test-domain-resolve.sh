#!/bin/bash
# Per-domain last-known-good A-record resolution contract.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "domain A-record resolution"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
SOURCE_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/source.sh"
RESOLVE_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/resolve.sh"

assert_file_exists "domain resolver exists" "$RESOLVE_SH"
if [ ! -f "$RESOLVE_SH" ]; then
    [ "$TESTS_FAILED" -eq 0 ]
    exit $?
fi

RESOLVE_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
export PATH="$PROJECT_DIR/tests/mocks:$PATH"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_SOURCE_SH="$SOURCE_SH"
trap 'rm -rf "$RESOLVE_TEST_DIR"; PATH="$ORIGINAL_PATH"; export PATH' EXIT

cat > "$RESOLVE_TEST_DIR/domains" <<'EOF'
multi.example
changed.example
failed.example
empty.example
duplicate.example
never.example
EOF
cat > "$RESOLVE_TEST_DIR/previous.json" <<'EOF'
{"domains":[
{"name":"changed.example","addresses":["198.51.100.19"]},
{"name":"failed.example","addresses":["203.0.113.30","203.0.113.31"]},
{"name":"removed.example","addresses":["192.0.2.99"]}
]}
EOF

# shellcheck disable=SC1090
. "$RESOLVE_SH"
assert_success "partial DNS failures retain usable per-domain cache" resolve_domains \
    "$RESOLVE_TEST_DIR/domains" "$RESOLVE_TEST_DIR/previous.json" \
    "$RESOLVE_TEST_DIR/cache.json" "$RESOLVE_TEST_DIR/materialized.zone" \
    "$RESOLVE_TEST_DIR/errors.tsv"

assert_file_contains "first A record is retained" "$RESOLVE_TEST_DIR/materialized.zone" \
    '192.0.2.10/32'
assert_file_contains "all A records for one domain are retained" \
    "$RESOLVE_TEST_DIR/materialized.zone" '192.0.2.11/32'
assert_file_contains "changed domain publishes its new A record" \
    "$RESOLVE_TEST_DIR/materialized.zone" '198.51.100.20/32'
assert_file_not_contains "changed domain does not merge its old A record" \
    "$RESOLVE_TEST_DIR/materialized.zone" '198.51.100.19/32'
assert_file_contains "failed domain retains first previous A record" \
    "$RESOLVE_TEST_DIR/materialized.zone" '203.0.113.30/32'
assert_file_contains "failed domain retains every previous A record" \
    "$RESOLVE_TEST_DIR/materialized.zone" '203.0.113.31/32'
assert_file_not_contains "removed domain disappears immediately" \
    "$RESOLVE_TEST_DIR/cache.json" 'removed.example'
assert_file_not_contains "removed domain address disappears from materialization" \
    "$RESOLVE_TEST_DIR/materialized.zone" '192.0.2.99/32'
assert_equals "duplicate A addresses across domains materialize once" "1" \
    "$(grep -c '^192.0.2.10/32$' "$RESOLVE_TEST_DIR/materialized.zone")"
assert_file_not_contains "never-resolved failure contributes no address" \
    "$RESOLVE_TEST_DIR/materialized.zone" 'never.example'
assert_file_contains "failed lookup identifies the exact domain" \
    "$RESOLVE_TEST_DIR/errors.tsv" $'failed.example\tDNS lookup failed'
assert_file_contains "empty lookup identifies the exact domain" \
    "$RESOLVE_TEST_DIR/errors.tsv" $'empty.example\tno IPv4 A records'
assert_file_contains "uncached failed lookup identifies the exact domain" \
    "$RESOLVE_TEST_DIR/errors.tsv" $'never.example\tDNS lookup failed'
assert_success "new domain cache is valid JSON" jq -e . "$RESOLVE_TEST_DIR/cache.json"
EXPECTED_MULTI='{"name":"multi.example","addresses":["192.0.2.10","192.0.2.11"]}'
assert_file_contains "cache stores all A records deterministically" \
    "$RESOLVE_TEST_DIR/cache.json" "$EXPECTED_MULTI"

FIRST_CACHE=$(cat "$RESOLVE_TEST_DIR/cache.json")
assert_success "repeated resolution succeeds" resolve_domains \
    "$RESOLVE_TEST_DIR/domains" "$RESOLVE_TEST_DIR/cache.json" \
    "$RESOLVE_TEST_DIR/cache-again.json" "$RESOLVE_TEST_DIR/materialized-again.zone" \
    "$RESOLVE_TEST_DIR/errors-again.tsv"
assert_str_equals "cache output is deterministic" "$FIRST_CACHE" \
    "$(cat "$RESOLVE_TEST_DIR/cache-again.json")"

rm -rf "$RESOLVE_TEST_DIR"
PATH="$ORIGINAL_PATH"
export PATH
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
