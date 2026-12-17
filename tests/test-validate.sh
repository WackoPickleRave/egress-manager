#!/bin/bash
# test-validate.sh - Tests for validate.sh

. /usr/lib/egress-manager/common.sh
TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "validate.sh"

# ── Valid files ──

assert_output "validate ru.zone returns 9" "9" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/ru.zone
assert_output "validate steam.zone returns 8" "8" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/steam.zone
assert_output "validate single.zone returns 1" "1" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/single.zone
assert_output "validate edge_cases.zone returns 8" "8" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/edge_cases.zone

# ── Mixed content (invalid entries and /0 skipped) ──

assert_output "validate mixed.zone skips invalid entries and returns 7" "7" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/mixed.zone

# ── Edge cases ──

assert_output "validate empty.zone returns 0" "0" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/empty.zone
assert_output "validate invalid.zone returns 0" "0" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/invalid.zone
assert_output "validate comments_only.zone returns 0" "0" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/comments_only.zone
assert_output "validate duplicates.zone returns unique normalized count" "3" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/duplicates.zone

# ── CRLF handling ──

assert_output "validate crlf.zone returns 9" "9" /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/crlf.zone

# ── Error handling ──

# No file specified
OUTPUT=$(/usr/lib/egress-manager/validate.sh 2>&1)
RC=$?
assert_equals "validate.sh with no args exits 2" "2" "$RC"

# Non-existent file
OUTPUT=$(/usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/nonexistent.zone 2>&1)
RC=$?
assert_equals "validate.sh missing file exits 1" "1" "$RC"
assert_output_contains "validate.sh missing file prints 0" "0" echo "$OUTPUT"

# ── Exit codes ──

RC=0; /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/ru.zone >/dev/null 2>&1 || RC=$?
assert_equals "validate.sh valid file exits 0" "0" "$RC"

RC=0; /usr/lib/egress-manager/validate.sh /etc/egress-manager/fixtures/empty.zone >/dev/null 2>&1 || RC=$?
assert_equals "validate.sh empty file exits 1" "1" "$RC"

# ── Host-bit masking and /0 rejection (HIGH-03) ──

VALIDATE_TMP=$(mktemp -d)
printf '0.0.0.0/0\n' > "$VALIDATE_TMP/slash0.zone"
printf '198.51.100.1/24\n198.51.100.2/24\n' > "$VALIDATE_TMP/hostbits.zone"
assert_output "validate rejects /0-only list" "0" /usr/lib/egress-manager/validate.sh "$VALIDATE_TMP/slash0.zone"
assert_output "validate masks host bits and deduplicates equivalent CIDRs" "1" /usr/lib/egress-manager/validate.sh "$VALIDATE_TMP/hostbits.zone"
rm -rf "$VALIDATE_TMP"
