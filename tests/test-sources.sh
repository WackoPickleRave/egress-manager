#!/bin/bash
# Strict IP/domain source parsing and storage-path contracts.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "List source parsing"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
COMMON_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/common.sh"
SOURCE_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/source.sh"
VALIDATE_SH="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/validate.sh"
VALID_FIXTURE="$PROJECT_DIR/tests/fixtures/domains.zone"
INVALID_FIXTURE="$PROJECT_DIR/tests/fixtures/domains-invalid.zone"

assert_file_exists "source parser exists" "$SOURCE_SH"
if [ ! -f "$SOURCE_SH" ]; then
    [ "$TESTS_FAILED" -eq 0 ]
    exit $?
fi

SOURCE_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export PATH="$PROJECT_DIR/tests/mocks:$PATH"
export UCI_CONFIG_DIR="$SOURCE_TEST_DIR/config"
export EGRESS_MANAGER_COMMON_SH="$COMMON_SH"
export EGRESS_MANAGER_SOURCES_DIR="$SOURCE_TEST_DIR/sources"
export EGRESS_MANAGER_DOWNLOADS_DIR="$SOURCE_TEST_DIR/downloads"
export EGRESS_MANAGER_LISTS_DIR="$SOURCE_TEST_DIR/lists"
mkdir -p "$UCI_CONFIG_DIR" "$EGRESS_MANAGER_SOURCES_DIR" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR" "$EGRESS_MANAGER_LISTS_DIR"

cleanup_sources_test() {
    rm -rf "$SOURCE_TEST_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
}
trap cleanup_sources_test EXIT

cat > "$UCI_CONFIG_DIR/egress-manager" <<EOF
config global 'global'
config list 'local_list'
    option path '$SOURCE_TEST_DIR/external.zone'
EOF

# shellcheck disable=SC1090
. "$SOURCE_SH"

assert_success "valid domain source normalizes" normalize_domain_source \
    "$VALID_FIXTURE" "$SOURCE_TEST_DIR/domains.normalized"
EXPECTED_DOMAINS=$(printf '%s\n' example.com multi.example mixed.case.example)
assert_str_equals "domains canonicalize and deduplicate in first-seen order" \
    "$EXPECTED_DOMAINS" "$(cat "$SOURCE_TEST_DIR/domains.normalized")"

while IFS= read -r invalid; do
    [ -n "$invalid" ] || continue
    assert_failure "invalid domain is rejected: $invalid" validate_domain "$invalid"
done < "$INVALID_FIXTURE"
LONG_LABEL="$(printf 'a%.0s' {1..64}).example"
LONG_NAME="$(printf 'abcd%.0s' {1..63}).example"
assert_failure "domain label longer than 63 bytes is rejected" validate_domain "$LONG_LABEL"
assert_failure "domain name longer than 253 bytes is rejected" validate_domain "$LONG_NAME"
assert_success "terminal root dot is accepted" validate_domain 'Example.COM.'
assert_output "domain canonicalization lowercases and removes root dot" "example.com" \
    canonical_domain 'Example.COM.'

assert_failure "a source without any valid domain is rejected" normalize_domain_source \
    "$INVALID_FIXTURE" "$SOURCE_TEST_DIR/invalid.normalized"
assert_file_not_exists "invalid domain source publishes no output" \
    "$SOURCE_TEST_DIR/invalid.normalized"

cat > "$SOURCE_TEST_DIR/ip-valid" <<'EOF'
192.0.2.1
198.51.100.0/24
192.0.2.1 # duplicate
EOF
assert_success "IPv4 source accepts addresses and CIDRs" normalize_ip_source \
    "$SOURCE_TEST_DIR/ip-valid" "$SOURCE_TEST_DIR/ip.normalized"
assert_str_equals "bare IPv4 becomes /32 and duplicates are removed" \
    "$(printf '%s\n' 192.0.2.1/32 198.51.100.0/24)" \
    "$(cat "$SOURCE_TEST_DIR/ip.normalized")"
printf '192.0.2.1\nnot-an-ip 2001:db8::1\n' > "$SOURCE_TEST_DIR/ip-mixed"
assert_success "IPv4 source skips invalid entries in mixed content" normalize_ip_source \
    "$SOURCE_TEST_DIR/ip-mixed" "$SOURCE_TEST_DIR/ip-mixed.normalized" \
    "$SOURCE_TEST_DIR/ip-mixed.errors"
assert_str_equals "only valid IPv4 entries are published" "192.0.2.1/32" \
    "$(cat "$SOURCE_TEST_DIR/ip-mixed.normalized")"
assert_str_equals "skipped entries are reported" \
    "$(printf '%s\tinvalid ip entry skipped\n' not-an-ip 2001:db8::1)" \
    "$(cat "$SOURCE_TEST_DIR/ip-mixed.errors")"
printf 'not-an-ip\n' > "$SOURCE_TEST_DIR/ip-invalid"
assert_failure "IPv4 source without valid entries is rejected" normalize_ip_source \
    "$SOURCE_TEST_DIR/ip-invalid" "$SOURCE_TEST_DIR/ip-bad.normalized"
assert_file_not_exists "invalid IPv4 source publishes no output" \
    "$SOURCE_TEST_DIR/ip-bad.normalized"

printf 'inline\n' > "$EGRESS_MANAGER_SOURCES_DIR/inline_list.source"
printf 'legacy\n' > "$EGRESS_MANAGER_LISTS_DIR/legacy_list.zone"
assert_output "inline source uses application source storage" \
    "$EGRESS_MANAGER_SOURCES_DIR/inline_list.source" source_path inline_list inline
assert_output "migrated inline source falls back to legacy zone" \
    "$EGRESS_MANAGER_LISTS_DIR/legacy_list.zone" source_path legacy_list inline
assert_output "remote source uses last-known-good download storage" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_list.source" source_path remote_list remote
assert_output "local source retains its external UCI path" \
    "$SOURCE_TEST_DIR/external.zone" source_path local_list local

assert_output "validate command accepts domain content type" "3" \
    env EGRESS_MANAGER_COMMON_SH="$COMMON_SH" EGRESS_MANAGER_SOURCE_SH="$SOURCE_SH" \
    "$VALIDATE_SH" "$VALID_FIXTURE" domain
assert_failure "validate command rejects an invalid domain source" \
    env EGRESS_MANAGER_COMMON_SH="$COMMON_SH" EGRESS_MANAGER_SOURCE_SH="$SOURCE_SH" \
    "$VALIDATE_SH" "$INVALID_FIXTURE" domain
assert_output "validate command keeps IP as its default content type" "2" \
    env EGRESS_MANAGER_COMMON_SH="$COMMON_SH" EGRESS_MANAGER_SOURCE_SH="$SOURCE_SH" \
    "$VALIDATE_SH" "$SOURCE_TEST_DIR/ip-valid"
assert_failure "validate command rejects empty usable content" \
    env EGRESS_MANAGER_COMMON_SH="$COMMON_SH" EGRESS_MANAGER_SOURCE_SH="$SOURCE_SH" \
    "$VALIDATE_SH" "$PROJECT_DIR/tests/fixtures/empty.zone" ip

cleanup_sources_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
