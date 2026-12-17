#!/bin/bash
# Static apply-engine contracts; behavioral transactions live in dedicated suites.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "multi-Group apply engine contracts"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
APPLY="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager/apply.sh"
[ -f "$APPLY" ] || APPLY="/usr/lib/egress-manager/apply.sh"
ROUTING="${APPLY%/*}/routing.sh"

assert_file_exists "apply engine exists" "$APPLY"
assert_file_contains "apply validates the complete v2 model" "$APPLY" 'validate_model "$MODEL_DIR"'
assert_file_contains "apply preflights nftables" "$APPLY" '"$NFT_BIN" --check -f "$NFT_BATCH"'
assert_file_contains "apply consumes materialized List output" "$APPLY" 'MATERIALIZED_DIR'
assert_file_contains "apply allocates per-Group fallback sets" "$APPLY" 'egm_g%s_f'
assert_file_contains "apply allocates per-Group fail-closed sets" "$APPLY" 'egm_g%s_b'
assert_file_contains "apply routes unmatched ingress traffic without clobbering foreign marks" "$APPLY" \
	'meta mark set (meta mark & %s) | %s'
assert_file_contains "routing installs unreachable offline profiles" "$ROUTING" 'unreachable default'
assert_file_contains "apply records exact ownership tuples" "$APPLY" '"owned_rows"'
assert_file_contains "apply installs the configured source reply rule" "$APPLY" \
		'from "$WAN_REPLY_SOURCE" table "$WAN_REPLY_TABLE"'
assert_file_contains "apply creates the managed WAN reply default route" "$APPLY" \
		'via "$WAN_REPLY_GATEWAY" dev "$WAN_REPLY_DEVICE" onlink'
assert_file_contains "apply derives the WAN reply priority before Group rules" "$APPLY" \
		'WAN_REPLY_PRIORITY=$((PRIORITY_BASE - 1))'
assert_file_contains "routing profiles reserve the managed WAN reply table" "$ROUTING" \
		'table" = "${WAN_REPLY_TABLE:-}'
assert_file_contains "apply rejects an occupied manual rule priority" "$APPLY" \
		'manual WAN reply rule priority is already in use'
assert_file_not_contains "apply removes automatic WAN ingress capture" "$APPLY" 'wan_prerouting'
assert_file_not_contains "apply removes automatic router reply marking" "$APPLY" 'mangle_output'
assert_file_contains "apply dispatches ingress interfaces through a verdict map" "$APPLY" \
	'mangle_prerouting meta nfproto ipv4 iifname vmap'
assert_file_not_contains "apply has no old symmetric reply ownership schema" "$APPLY" \
	'symmetric_reply_rows'
assert_file_contains "apply records manual source-rule ownership" "$APPLY" \
	'source_reply_rows'
assert_file_contains "apply contains rollback logic" "$APPLY" 'finish_routing'
assert_file_not_contains "apply has no legacy direct WAN binding" "$APPLY" 'uci_get_list "$list_id" "wan"'
