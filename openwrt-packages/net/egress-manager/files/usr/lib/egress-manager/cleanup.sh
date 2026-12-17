#!/bin/sh
# SPDX-License-Identifier: MIT
# cleanup.sh - Remove only identifiers owned by Egress Manager state.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
MODEL_SH="${EGRESS_MANAGER_MODEL_SH:-/usr/lib/egress-manager/model.sh}"
# shellcheck disable=SC1090
. "$COMMON_SH"
if [ -f "$MODEL_SH" ] && ! command -v validate_model >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$MODEL_SH"
fi

NFT_BIN="${EGRESS_MANAGER_NFT_BIN:-nft}"
IP_BIN="${EGRESS_MANAGER_IP_BIN:-ip}"
RC=0
LOCK_FILE="${EGRESS_MANAGER_APPLY_LOCK_FILE:-/var/lock/egress-manager.apply}"
# apply.sh already holds the lock when it recovers an interrupted apply.
if [ "${EGRESS_MANAGER_APPLY_LOCK_HELD:-0}" != "1" ]; then
    mkdir -p "${LOCK_FILE%/*}" || exit 1
    exec 8>"$LOCK_FILE"
    egm_flock_wait "${EGRESS_MANAGER_LOCK_WAIT:-300}" 8 || exit 1
fi
WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

cleanup_state_rows() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.owned_rows[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.owned_rows[]? // empty' "$file" 2>/dev/null
    fi
}

cleanup_symmetric_reply_rows() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.symmetric_reply_rows[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.symmetric_reply_rows[]? // empty' "$file" 2>/dev/null
    fi
}

# Current and legacy source-address reply ownership share this state reader.
# Legacy rows may include an additional suppressor priority.
cleanup_source_reply_tables() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_tables[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_tables[]? // empty' "$file" 2>/dev/null
    fi
}

cleanup_source_reply_rows() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_rows[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_rows[]? // empty' "$file" 2>/dev/null
    fi
}

cleanup_source_reply_local_routes() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_local_routes[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_local_routes[]? // empty' "$file" 2>/dev/null
    fi
}

cleanup_config_rows() {
    local model_dir="$WORK_DIR/model"
    local max_routing_id
    local mark_base
    local mark_mask
    local mask_info
    local _mark_keep
    local mark_step
    local _mark_width
    local table_base
    local priority_base
    local block_mark
    local block_table
    local block_priority
    local group
    local _routing_id
    local mark
    local table
    local priority
    local enabled

    command -v validate_model >/dev/null 2>&1 || return 0
    validate_model "$model_dir" >/dev/null 2>&1 || return 0
    mark_mask=$(parse_uint "$(uci_get_global "mark_mask" "0x1fff0000")") || return 0
    mask_info=$(egm_parse_mark_mask "$mark_mask") || return 0
    IFS='|' read -r _mark_keep mark_step _mark_width <<EOF
$mask_info
EOF
    while IFS='|' read -r group _routing_id mark table priority enabled; do
        [ "$enabled" = "1" ] || continue
        printf '%s|%s/%s|%s|%s\n' "$group" "$mark" "$mark_mask" "$table" "$priority"
    done < "$model_dir/groups"
    max_routing_id=$(awk -F '|' '$6 == 1 && $2 > max { max=$2 } END { print max + 0 }' \
        "$model_dir/groups")
    mark_base=$(cut -d '|' -f2 "$model_dir/global")
    table_base=$(cut -d '|' -f3 "$model_dir/global")
    priority_base=$(cut -d '|' -f4 "$model_dir/global")
    block_mark=$(egm_safe_add "$mark_base" "$max_routing_id" "$mark_step" "$MODEL_MAX_MARK") || return 0
    block_table=$(model_safe_add "$table_base" "$max_routing_id" "$MODEL_MAX_ROUTE_ID") || return 0
    block_priority=$(model_safe_add "$priority_base" "$max_routing_id" "${MODEL_MAX_PRIORITY:-32765}") || return 0
    printf '__block|%s/%s|%s|%s\n' "$block_mark" "$mark_mask" "$block_table" "$block_priority"
}

# Remove unlocked orphaned probe rules (tables 52000..52999, priority 19900,
# dynamic priority below mark_rule_priority_base, or legacy 32767) left behind
# by killed health checks or remote List downloads.
cleanup_orphan_probe_rules() {
    local probe_lock_prefix="${EGRESS_MANAGER_PROBE_LOCK_PREFIX:-/var/lock/egress-manager.probe}"
    local probe_rows="$WORK_DIR/orphan-probes"
    local rules
    local probe_prio
    local oif_dev
    local probe_table
    local probe_lock

    rules=$("$IP_BIN" -4 rule show 2>/dev/null) || return 0
    printf '%s\n' "$rules" | awk '
        {
            prio = $1
            sub(/:$/, "", prio)
            oif = ""
            tbl = ""
            for (i = 2; i < NF; i++) {
                if ($i == "oif") oif = $(i + 1)
                else if ($i == "lookup" || $i == "table") tbl = $(i + 1)
            }
            if (prio ~ /^[0-9]+$/ && tbl ~ /^[0-9]+$/ &&
                (tbl + 0) >= 52000 && (tbl + 0) <= 52999 &&
                (oif != "" || prio == "19900" || prio == "32767"))
                print prio "|" oif "|" tbl
        }
    ' | sort -u > "$probe_rows"

    [ -s "$probe_rows" ] || return 0
    mkdir -p "${probe_lock_prefix%/*}" 2>/dev/null || true
    while IFS='|' read -r probe_prio oif_dev probe_table; do
        if [ -z "$probe_prio" ] || [ -z "$probe_table" ]; then continue; fi
        probe_lock="${probe_lock_prefix}.${probe_table}"
        (
            exec 6>"$probe_lock" || exit 0
            flock -n 6 2>/dev/null || exit 0
            if [ -n "$oif_dev" ] && validate_safe_name "$oif_dev"; then
                "$IP_BIN" -4 rule del priority "$probe_prio" oif "$oif_dev" table "$probe_table" \
                    >/dev/null 2>&1 || true
            else
                "$IP_BIN" -4 rule del priority "$probe_prio" table "$probe_table" \
                    >/dev/null 2>&1 || true
            fi
            "$IP_BIN" -4 route flush table "$probe_table" >/dev/null 2>&1 || true
        )
    done < "$probe_rows"
}

if grep -q '"enabled"[[:space:]]*:[[:space:]]*true' "$STATE_FILE" 2>/dev/null; then
    cleanup_state_rows "$STATE_FILE" > "$WORK_DIR/rows"
    cleanup_symmetric_reply_rows "$STATE_FILE" > "$WORK_DIR/symmetric-reply-rows"
    cleanup_source_reply_tables "$STATE_FILE" > "$WORK_DIR/source-reply-tables"
    cleanup_source_reply_rows "$STATE_FILE" > "$WORK_DIR/source-reply-rows"
    cleanup_source_reply_local_routes "$STATE_FILE" > "$WORK_DIR/source-reply-local-routes"
else
    cleanup_config_rows > "$WORK_DIR/rows"
    : > "$WORK_DIR/symmetric-reply-rows"
    : > "$WORK_DIR/source-reply-tables"
    : > "$WORK_DIR/source-reply-rows"
    : > "$WORK_DIR/source-reply-local-routes"
fi

NFT_FAMILY=$(json_file_get "$STATE_FILE" "nft_family")
NFT_TABLE_NAME=$(json_file_get "$STATE_FILE" "nft_table")
if [ -z "$NFT_FAMILY" ] || [ -z "$NFT_TABLE_NAME" ]; then
    CONFIG_NFT_TABLE=$(uci_get_global "nft_table" "inet egress_manager")
    case "$CONFIG_NFT_TABLE" in
        *' '*)
            NFT_FAMILY="${CONFIG_NFT_TABLE%% *}"
            NFT_TABLE_NAME="${CONFIG_NFT_TABLE#* }"
            ;;
        *)
            NFT_FAMILY=""
            NFT_TABLE_NAME=""
            ;;
    esac
fi

# An interrupted staging transaction may own additional, not yet active tables.
if [ -f "$STATE_FILE.pending" ]; then
    cleanup_state_rows "$STATE_FILE.pending" >> "$WORK_DIR/rows"
    cleanup_source_reply_tables "$STATE_FILE.pending" >> "$WORK_DIR/source-reply-tables"
    cleanup_source_reply_rows "$STATE_FILE.pending" >> "$WORK_DIR/source-reply-rows"
    cleanup_source_reply_local_routes "$STATE_FILE.pending" >> "$WORK_DIR/source-reply-local-routes"
    sort -u "$WORK_DIR/rows" > "$WORK_DIR/rows.tmp" && mv -f "$WORK_DIR/rows.tmp" "$WORK_DIR/rows"
    sort -u "$WORK_DIR/source-reply-tables" > "$WORK_DIR/source-reply-tables.tmp" && \
        mv -f "$WORK_DIR/source-reply-tables.tmp" "$WORK_DIR/source-reply-tables"
    sort -u "$WORK_DIR/source-reply-rows" > "$WORK_DIR/source-reply-rows.tmp" && \
        mv -f "$WORK_DIR/source-reply-rows.tmp" "$WORK_DIR/source-reply-rows"
    sort -u "$WORK_DIR/source-reply-local-routes" > "$WORK_DIR/source-reply-local-routes.tmp" && \
        mv -f "$WORK_DIR/source-reply-local-routes.tmp" "$WORK_DIR/source-reply-local-routes"
fi

if validate_safe_name "$NFT_FAMILY" && validate_safe_name "$NFT_TABLE_NAME" && \
   "$NFT_BIN" list table "$NFT_FAMILY" "$NFT_TABLE_NAME" >/dev/null 2>&1; then
    "$NFT_BIN" delete table "$NFT_FAMILY" "$NFT_TABLE_NAME" >/dev/null 2>&1 || RC=1
fi

while IFS='|' read -r id mark table priority; do
    [ -n "$id" ] || continue
    case "$id" in __profile_*)
        # Prevent stale saved marks selecting a different profile after restart.
        "${EGRESS_MANAGER_CONNTRACK_BIN:-conntrack}" -D -f ipv4 --mark "$mark" >/dev/null 2>&1 || true
        ;;
    esac
    # The complete priority/mark/table tuple is application-owned. A missing
    # rule is harmless and makes cleanup idempotent.
    "$IP_BIN" rule del priority "$priority" fwmark "$mark" table "$table" \
        >/dev/null 2>&1 || true
    "$IP_BIN" route flush table "$table" >/dev/null 2>&1 || RC=1
done < "$WORK_DIR/rows"

cleanup_orphan_probe_rules

while IFS='|' read -r id _device _gateway mark mask table specific_priority \
    reply_priority; do
    [ -n "$id" ] || continue
    "$IP_BIN" rule del priority "$specific_priority" fwmark "$mark/$mask" \
        table main suppress_prefixlength 0 >/dev/null 2>&1 || true
    "$IP_BIN" rule del priority "$reply_priority" fwmark "$mark/$mask" \
        table "$table" >/dev/null 2>&1 || true
    "$IP_BIN" route flush table "$table" >/dev/null 2>&1 || RC=1
done < "$WORK_DIR/symmetric-reply-rows"

while IFS='|' read -r id source table specific_priority reply_priority; do
    [ -n "$id" ] || continue
    # r5 state may still own the removed main-table suppressor rule.
    if [ -n "$specific_priority" ]; then
        "$IP_BIN" rule del priority "$specific_priority" from "$source" \
            table main suppress_prefixlength 0 >/dev/null 2>&1 || true
    fi
    "$IP_BIN" rule del priority "$reply_priority" from "$source" \
        table "$table" >/dev/null 2>&1 || true
done < "$WORK_DIR/source-reply-rows"

while IFS='|' read -r id device gateway source table; do
    [ -n "$id" ] || continue
    if [ "$id" = manual ]; then
        "$IP_BIN" -4 route del table "$table" default via "$gateway" dev "$device" \
            onlink src "$source" >/dev/null 2>&1 || true
        continue
    fi
    # Four-field rows are legacy automatic reply tables.
    table="$source"
    "$IP_BIN" route flush table "$table" >/dev/null 2>&1 || RC=1
done < "$WORK_DIR/source-reply-tables"

while IFS='|' read -r table route; do
    if [ -z "$table" ] || [ -z "$route" ]; then continue; fi
    # Kernel-generated route tokens, never shell-evaluated.
    # shellcheck disable=SC2086
    "$IP_BIN" -4 route del $route table "$table" >/dev/null 2>&1 || true
done < "$WORK_DIR/source-reply-local-routes"

if [ -f "$STATE_FILE" ]; then
    state_dir="${STATE_FILE%/*}"
    new_state=$(mktemp "$state_dir/.state-disabled.XXXXXX") || RC=1
    if [ -n "${new_state:-}" ]; then
        if sed 's/"enabled"[[:space:]]*:[[:space:]]*true/"enabled":false/' \
            "$STATE_FILE" > "$new_state" && mv -f "$new_state" "$STATE_FILE"; then
            :
        else
            rm -f "$new_state"
            RC=1
        fi
    fi
fi

[ "$RC" -eq 0 ] || log_msg err "cleanup.sh: cleanup incomplete"
[ "$RC" -ne 0 ] || rm -f "$STATE_FILE.pending"
exit "$RC"
