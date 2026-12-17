#!/bin/bash
# test-cidr.sh - Comprehensive CIDR validation tests

. /usr/lib/egress-manager/common.sh
TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
[ -f "$TEST_LIB" ] && . "$TEST_LIB"

suite_start "CIDR Validation (is_valid_cidr)"

# ── Valid CIDRs ──

# Standard private ranges
assert_success "Valid: 10.0.0.0/8" is_valid_cidr 10.0.0.0/8
assert_success "Valid: 172.16.0.0/12" is_valid_cidr 172.16.0.0/12
assert_success "Valid: 192.168.0.0/16" is_valid_cidr 192.168.0.0/16

# Single host
assert_success "Valid: 8.8.8.8/32" is_valid_cidr 8.8.8.8/32
assert_success "Valid: 1.2.3.4/32" is_valid_cidr 1.2.3.4/32

# Edge mask values
assert_success "Valid: 0.0.0.0/0" is_valid_cidr 0.0.0.0/0
assert_success "Valid: 128.0.0.0/1" is_valid_cidr 128.0.0.0/1
assert_success "Valid: 255.255.255.255/32" is_valid_cidr 255.255.255.255/32

# Various masks
assert_success "Valid: 5.1.41.0/24" is_valid_cidr 5.1.41.0/24
assert_success "Valid: 5.1.48.0/21" is_valid_cidr 5.1.48.0/21
assert_success "Valid: 77.88.0.0/18" is_valid_cidr 77.88.0.0/18
assert_success "Valid: 109.252.0.0/16" is_valid_cidr 109.252.0.0/16

# Boundary octets
assert_success "Valid: 0.0.0.0/32" is_valid_cidr 0.0.0.0/32
assert_success "Valid: 255.255.255.0/24" is_valid_cidr 255.255.255.0/24
assert_success "Valid: 1.0.0.0/8" is_valid_cidr 1.0.0.0/8

# ── Invalid CIDRs ──

# Missing mask
assert_failure "Invalid: no mask (192.168.0.0)" is_valid_cidr 192.168.0.0

# Octet > 255
assert_failure "Invalid: octet > 255 (256.0.0.0/24)" is_valid_cidr 256.0.0.0/24
assert_failure "Invalid: octet > 255 (1.2.3.256/24)" is_valid_cidr 1.2.3.256/24

# Mask out of range
assert_failure "Invalid: mask > 32 (1.2.3.4/33)" is_valid_cidr 1.2.3.4/33
assert_failure "Invalid: negative mask (1.2.3.4/-1)" is_valid_cidr "1.2.3.4/-1"

# Non-numeric mask
assert_failure "Invalid: non-numeric mask (1.2.3.4/abc)" is_valid_cidr 1.2.3.4/abc

# Wrong number of octets
assert_failure "Invalid: 3 octets (1.2.3/24)" is_valid_cidr 1.2.3/24
assert_failure "Invalid: 5 octets (1.2.3.4.5/24)" is_valid_cidr 1.2.3.4.5/24

# Non-numeric octets
assert_failure "Invalid: alpha octets (abc.def.ghi.jkl/24)" is_valid_cidr abc.def.ghi.jkl/24

# Empty string
assert_failure "Invalid: empty string" is_valid_cidr ""

# Random strings
assert_failure "Invalid: random text (hello)" is_valid_cidr hello
assert_failure "Invalid: partial (1.2.3)" is_valid_cidr 1.2.3

# Mask with spaces
assert_failure "Invalid: mask with space (1.2.3.4/ 24)" is_valid_cidr "1.2.3.4/ 24"

# IPv4 entries without a prefix are treated as single-host routes.
assert_output "Bare IPv4 normalizes to /32" "1.2.3.4/32" normalize_ipv4_entry 1.2.3.4
assert_output "IPv4 CIDR keeps its prefix" "10.0.0.0/8" normalize_ipv4_entry 10.0.0.0/8
assert_output "Host bits are zeroed during normalization" "198.51.100.0/24" normalize_ipv4_entry 198.51.100.1/24
assert_failure "Default route /0 is rejected for List entries" normalize_ipv4_entry 0.0.0.0/0
assert_failure "Invalid IPv4 entry is rejected" normalize_ipv4_entry 999.2.3.4

# ── count_valid_cidrs ──

suite_start "CIDR Counting (count_valid_cidrs)"

# Valid files
assert_output "Count ru.zone = 9" "9" count_valid_cidrs /etc/egress-manager/fixtures/ru.zone
assert_output "Count steam.zone = 8" "8" count_valid_cidrs /etc/egress-manager/fixtures/steam.zone
assert_output "Count single.zone = 1" "1" count_valid_cidrs /etc/egress-manager/fixtures/single.zone
assert_output "Count edge_cases.zone = 8" "8" count_valid_cidrs /etc/egress-manager/fixtures/edge_cases.zone

# Mixed content
# mixed.zone has six valid non-/0 CIDRs plus bare IPv4 address 192.168.0.0 = 7 valid entries.
assert_output "Count mixed.zone = 7" "7" count_valid_cidrs /etc/egress-manager/fixtures/mixed.zone

# Edge cases
assert_output "Count empty.zone = 0" "0" count_valid_cidrs /etc/egress-manager/fixtures/empty.zone
assert_output "Count invalid.zone = 0" "0" count_valid_cidrs /etc/egress-manager/fixtures/invalid.zone
assert_output "Count comments_only.zone = 0" "0" count_valid_cidrs /etc/egress-manager/fixtures/comments_only.zone
assert_output "Count duplicates.zone = 5" "5" count_valid_cidrs /etc/egress-manager/fixtures/duplicates.zone
assert_output "Count IPs with hash and slash comments = 4" "4" \
    count_valid_cidrs /etc/egress-manager/fixtures/ip-comments.zone

# Non-existent file
assert_output "Count non-existent file = 0" "0" count_valid_cidrs /etc/egress-manager/fixtures/nonexistent.zone

# ── normalize_cidrs ──

suite_start "CIDR Normalization (normalize_cidrs)"

# Verify normalized output has correct count
RU_COUNT=$(normalize_cidrs /etc/egress-manager/fixtures/ru.zone | wc -l)
assert_equals "Normalize ru.zone line count" "9" "$RU_COUNT"

STEAM_COUNT=$(normalize_cidrs /etc/egress-manager/fixtures/steam.zone | wc -l)
assert_equals "Normalize steam.zone line count" "8" "$STEAM_COUNT"

# Verify each line is a valid CIDR
RU_FIRST=$(normalize_cidrs /etc/egress-manager/fixtures/ru.zone | head -1)
assert_str_equals "Normalize ru.zone first line" "5.1.41.0/24" "$RU_FIRST"

# Verify CRLF file normalizes correctly
CRLF_COUNT=$(normalize_cidrs /etc/egress-manager/fixtures/crlf.zone | wc -l)
assert_equals "Normalize crlf.zone line count" "9" "$CRLF_COUNT"

# Verify mixed file extracts only valid CIDRs
MIXED_COUNT=$(normalize_cidrs /etc/egress-manager/fixtures/mixed.zone | wc -l)
assert_equals "Normalize mixed.zone line count" "7" "$MIXED_COUNT"

IP_COMMENT_EXPECTED=$(printf '%s\n' \
    '1.2.3.4/32' \
    '5.6.7.8/32' \
    '9.10.0.0/16' \
    '11.12.13.14/32')
assert_output "Normalize IPs and ignore hash and slash comments" "$IP_COMMENT_EXPECTED" \
    normalize_cidrs /etc/egress-manager/fixtures/ip-comments.zone

# Verify each normalized line is valid
ALL_VALID=1
while IFS= read -r cidr; do
    if ! is_valid_cidr "$cidr"; then
        ALL_VALID=0
        break
    fi
done < <(normalize_cidrs /etc/egress-manager/fixtures/mixed.zone)
assert_equals "All normalized lines are valid CIDRs" "1" "$ALL_VALID"

# Verify empty file produces no output
EMPTY_OUT=$(normalize_cidrs /etc/egress-manager/fixtures/empty.zone)
assert_str_equals "Normalize empty.zone produces no output" "" "$EMPTY_OUT"

# Verify invalid file produces no output
INVALID_OUT=$(normalize_cidrs /etc/egress-manager/fixtures/invalid.zone)
assert_str_equals "Normalize invalid.zone produces no output" "" "$INVALID_OUT"

# Verify non-existent file produces no output
NONEXIST_OUT=$(normalize_cidrs /etc/egress-manager/fixtures/nonexistent.zone)
assert_str_equals "Normalize nonexistent file produces no output" "" "$NONEXIST_OUT"
