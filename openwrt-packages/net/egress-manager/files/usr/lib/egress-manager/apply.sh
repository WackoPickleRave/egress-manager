#!/bin/sh
# SPDX-License-Identifier: MIT
# apply.sh - Compile and transactionally install Group routing state.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
MODEL_SH="${EGRESS_MANAGER_MODEL_SH:-/usr/lib/egress-manager/model.sh}"
# shellcheck disable=SC1090
. "$COMMON_SH"
if ! command -v validate_model >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$MODEL_SH"
fi

NFT_BIN="${EGRESS_MANAGER_NFT_BIN:-nft}"
IP_BIN="${EGRESS_MANAGER_IP_BIN:-ip}"
CONNTRACK_BIN="${EGRESS_MANAGER_CONNTRACK_BIN:-conntrack}"
UPDATE_SH="${EGRESS_MANAGER_UPDATE_SH:-/usr/lib/egress-manager/update.sh}"
CLEANUP_SH="${EGRESS_MANAGER_CLEANUP_SH:-/usr/lib/egress-manager/cleanup.sh}"
LOCK_FILE="${EGRESS_MANAGER_APPLY_LOCK_FILE:-/var/lock/egress-manager.apply}"
EGRESS_STATE_FILE="${EGRESS_MANAGER_EGRESS_STATE_FILE:-/var/run/egress-manager/egresses.json}"
GROUP_STATE_FILE="${EGRESS_MANAGER_GROUP_STATE_FILE:-/var/run/egress-manager/groups.json}"
MATERIALIZED_DIR="${EGRESS_MANAGER_MATERIALIZED_DIR:-/etc/egress-manager/materialized}"
SYSFS_NET_DIR="${EGRESS_MANAGER_SYSFS_NET_DIR:-/sys/class/net}"
ROUTING_SH="${EGRESS_MANAGER_ROUTING_SH:-${COMMON_SH%/*}/routing.sh}"
# shellcheck disable=SC1090
. "$ROUTING_SH"

if [ "$(uci_get_global "enabled" "1")" != "1" ]; then
    "$CLEANUP_SH"
    exit $?
fi

mkdir -p "${LOCK_FILE%/*}" || exit 1
exec 9>"$LOCK_FILE"
# Wait for a concurrent apply or cleanup (reload, health, LuCI) to finish.
if ! egm_flock_wait "${EGRESS_MANAGER_LOCK_WAIT:-300}" 9; then
    log_msg err "apply.sh: timed out waiting for another apply"
    exit 1
fi

# Holding the lock proves no apply is running, so leftover staging ownership
# belongs to an apply that was killed. Remove everything it may have staged.
if [ -f "$STATE_FILE.pending" ]; then
    log_msg warn "apply.sh: recovering from an interrupted apply"
    if ! EGRESS_MANAGER_APPLY_LOCK_HELD=1 "$CLEANUP_SH"; then
        log_msg err "apply.sh: cleanup of the interrupted apply failed"
        exit 1
    fi
fi

group_state_field() {
    local group="$1"
    local field="$2"
    local value=""

    validate_safe_name "$group" || return 1
    validate_safe_name "$field" || return 1
    [ -f "$GROUP_STATE_FILE" ] || return 1
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$GROUP_STATE_FILE" -e "@.groups[\"$group\"].$field" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg group "$group" --arg field "$field" \
            '.groups[$group][$field] // empty' "$GROUP_STATE_FILE" 2>/dev/null)
    else
        return 1
    fi
    [ "$value" != "null" ] && printf '%s' "$value"
}

state_owned_rows() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.owned_rows[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.owned_rows[]? // empty' "$file" 2>/dev/null
    fi
}

state_group_field() {
    local file="$1"
    local group="$2"
    local field="$3"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e "@.groups[@.id=\"$group\"].$field" 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r --arg id "$group" --arg field "$field" \
            '.groups[]? | select(.id == $id) | .[$field] // empty' "$file" 2>/dev/null
    fi
}

state_source_reply_tables() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_tables[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_tables[]? // empty' "$file" 2>/dev/null
    fi
}

state_source_reply_rows() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_rows[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_rows[]? // empty' "$file" 2>/dev/null
    fi
}

state_source_reply_local_routes() {
    local file="$1"

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e '@.source_reply_local_routes[*]' 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r '.source_reply_local_routes[]? // empty' "$file" 2>/dev/null
    fi
}

delete_exact_rule() {
    local priority="$1"
    local mark="$2"
    local table="$3"

    "$IP_BIN" rule del priority "$priority" fwmark "$mark" table "$table" \
        >/dev/null 2>&1 || true
}

delete_source_reply_rule() {
    local source="$1"
    local table="$2"
    local specific_priority="$3"
    local reply_priority="$4"

    # r5 recorded an additional main-table rule. Remove that obsolete
    # suppressor while deleting either legacy or current source-rule ownership.
    if [ -n "$specific_priority" ]; then
        "$IP_BIN" rule del priority "$specific_priority" from "$source" \
            table main suppress_prefixlength 0 >/dev/null 2>&1 || true
    fi
    "$IP_BIN" rule del priority "$reply_priority" from "$source" \
        table "$table" >/dev/null 2>&1 || true
}

delete_source_reply_route() {
    local device="$1"
    local gateway="$2"
    local source="$3"
    local table="$4"

    "$IP_BIN" -4 route del table "$table" default via "$gateway" dev "$device" \
        onlink src "$source" >/dev/null 2>&1 || true
}

profile_in_use() {
    local entries

    # An unreadable conntrack table counts as in use: never drop live flows.
    entries=$("$CONNTRACK_BIN" -L -f ipv4 --mark "$1/$ROUTING_MASK" 2>/dev/null) || return 0
    [ -n "$entries" ]
}

# Check whether an Egress (and its L3 device) is currently reported online in
# egresses.json. Returns failure if state is missing or the Egress is offline.
egress_state_online() {
    local egress="$1"
    local device="$2"
    local status=""
    local cur_device=""

    validate_safe_name "$device" || return 1
    [ -f "$EGRESS_STATE_FILE" ] || return 1
    if [ -n "$egress" ] && validate_safe_name "$egress"; then
        if command -v jsonfilter >/dev/null 2>&1; then
            status=$(jsonfilter -i "$EGRESS_STATE_FILE" -e "@.egresses[\"$egress\"].status" 2>/dev/null)
            cur_device=$(jsonfilter -i "$EGRESS_STATE_FILE" -e "@.egresses[\"$egress\"].device" 2>/dev/null)
        elif command -v jq >/dev/null 2>&1; then
            status=$(jq -r --arg e "$egress" '.egresses[$e].status // empty' "$EGRESS_STATE_FILE" 2>/dev/null)
            cur_device=$(jq -r --arg e "$egress" '.egresses[$e].device // empty' "$EGRESS_STATE_FILE" 2>/dev/null)
        else
            return 1
        fi
        [ "$status" = "online" ] && [ "$cur_device" = "$device" ]
        return
    fi
    if command -v jsonfilter >/dev/null 2>&1; then
        [ -n "$(jsonfilter -i "$EGRESS_STATE_FILE" \
            -e "@.egresses[@.device=\"$device\" && @.status=\"online\"].status" 2>/dev/null)" ]
        return
    elif command -v jq >/dev/null 2>&1; then
        jq -e --arg d "$device" \
            'any(.egresses[]?; .status == "online" and .device == $d)' \
            "$EGRESS_STATE_FILE" >/dev/null 2>&1
        return
    fi
    return 1
}

# Find the OpenWrt logical network name associated with an L3 device for
# ubus gateway fallback when table main lacks a default route on that device.
find_network_for_device() {
    local target_dev="$1"
    local _id
    local net=""
    local _rest
    local dev

    validate_safe_name "$target_dev" || return 1
    if [ -f "$EGRESS_STATE_FILE" ]; then
        if command -v jsonfilter >/dev/null 2>&1; then
            net=$(jsonfilter -i "$EGRESS_STATE_FILE" \
                -e "@.egresses[@.device=\"$target_dev\"].network" 2>/dev/null | head -1)
        elif command -v jq >/dev/null 2>&1; then
            net=$(jq -r --arg d "$target_dev" \
                '.egresses[]? | select(.device == $d) | .network // empty' \
                "$EGRESS_STATE_FILE" 2>/dev/null | head -1)
        fi
        if [ -n "$net" ] && validate_safe_name "$net"; then
            printf '%s' "$net"
            return 0
        fi
    fi
    if [ -f "$MODEL_DIR/egresses" ]; then
        while IFS='|' read -r _id net _rest; do
            [ -n "$net" ] || continue
            dev=$(resolve_network_device "$net" 2>/dev/null || true)
            if [ "$dev" = "$target_dev" ]; then
                printf '%s' "$net"
                return 0
            fi
        done < "$MODEL_DIR/egresses"
    fi
    return 1
}

source_reply_rule_present() {
    local source="$1"
    local table="$2"
    local priority="$3"

    "$IP_BIN" -4 rule list priority "$priority" 2>/dev/null | awk \
        -v expected_source="$source" -v expected_table="$table" '
        BEGIN {
            bare_source = expected_source
            sub(/\/32$/, "", bare_source)
        }
        {
            source_ok = 0
            table_ok = 0
            for (i = 1; i <= NF; i++) {
                if ($i == "from" && \
                    ($(i + 1) == expected_source || $(i + 1) == bare_source))
                    source_ok = 1
                if (($i == "lookup" || $i == "table") && $(i + 1) == expected_table)
                    table_ok = 1
            }
            if (source_ok && table_ok)
                found = 1
        }
        END { exit(found ? 0 : 1) }
    '
}

WORK_DIR=$(mktemp -d) || exit 1
MODEL_DIR="$WORK_DIR/model"
NEW_STATE=""
cleanup_apply_temp() {
    rm -rf "$WORK_DIR"
    [ -n "$NEW_STATE" ] && rm -f "$NEW_STATE"
}
trap cleanup_apply_temp EXIT

validate_model "$MODEL_DIR" || exit 1
[ -f "$GROUP_STATE_FILE" ] || {
    log_msg err "apply.sh: Group runtime state is unavailable"
    exit 1
}

NFT_TABLE=$(uci_get_global "nft_table" "inet egress_manager")
case "$NFT_TABLE" in
    *' '*)
        NFT_FAMILY="${NFT_TABLE%% *}"
        NFT_TABLE_NAME="${NFT_TABLE#* }"
        ;;
    *)
        log_msg err "apply.sh: invalid nft_table: $NFT_TABLE"
        exit 1
        ;;
esac
case "$NFT_FAMILY" in inet|ip) ;; *) exit 1 ;; esac
validate_safe_name "$NFT_TABLE_NAME" || exit 1

DEFAULT_GROUP=$(cut -d '|' -f1 "$MODEL_DIR/global")
DEFAULT_STATUS=$(group_state_field "$DEFAULT_GROUP" "status")
DEFAULT_NETWORK=$(group_state_field "$DEFAULT_GROUP" "network")
DEFAULT_DEVICE=$(group_state_field "$DEFAULT_GROUP" "device")
case "$DEFAULT_STATUS" in
    online|degraded)
        ;;
    *)
        log_msg err "apply.sh: default Group has no online Egress"
        exit 1
        ;;
esac
if ! validate_safe_name "$DEFAULT_NETWORK" || ! validate_safe_name "$DEFAULT_DEVICE"; then
    log_msg err "apply.sh: default Group has no usable Egress device"
    exit 1
fi
awk -F '|' '{ printf "%010d|%s\n", $2 + 0, $0 }' "$MODEL_DIR/groups" | \
    sort | cut -d '|' -f2- > "$WORK_DIR/groups-ordered"
# shellcheck disable=SC2034 # MARK_BASE and TABLE_BASE are consumed by routing.sh.
MARK_BASE=$(cut -d '|' -f2 "$MODEL_DIR/global")
# shellcheck disable=SC2034
TABLE_BASE=$(cut -d '|' -f3 "$MODEL_DIR/global")
PRIORITY_BASE=$(cut -d '|' -f4 "$MODEL_DIR/global")
TCP_MSS_CLAMP=$(cut -d '|' -f6 "$MODEL_DIR/global")
[ -n "$TCP_MSS_CLAMP" ] || TCP_MSS_CLAMP=1
BLOCK_INGRESS_IPV6=$(cut -d '|' -f7 "$MODEL_DIR/global")
[ -n "$BLOCK_INGRESS_IPV6" ] || BLOCK_INGRESS_IPV6=0

: > "$WORK_DIR/source-reply-tables"
: > "$WORK_DIR/source-reply-rows"
WAN_REPLY_SOURCE=""
WAN_REPLY_SOURCE_IP=""
WAN_REPLY_DEVICE=""
WAN_REPLY_GATEWAY=""
WAN_REPLY_TABLE=""
WAN_REPLY_PRIORITY=""
if [ -s "$MODEL_DIR/wan_reply" ]; then
    IFS='|' read -r WAN_REPLY_DEVICE WAN_REPLY_TABLE < "$MODEL_DIR/wan_reply"
    WAN_REPLY_PRIORITY=$((PRIORITY_BASE - 1))
    WAN_REPLY_ROUTE=$(
        "$IP_BIN" -4 route show default dev "$WAN_REPLY_DEVICE" 2>/dev/null | \
            sed -n '1p'
    )
    WAN_REPLY_GATEWAY=$(printf '%s\n' "$WAN_REPLY_ROUTE" | awk '
        { for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }
    ')
    if [ -z "$WAN_REPLY_GATEWAY" ]; then
        wan_reply_network=$(find_network_for_device "$WAN_REPLY_DEVICE" 2>/dev/null || true)
        WAN_REPLY_GATEWAY=$(detect_wan_gw "$WAN_REPLY_DEVICE" "$wan_reply_network")
    fi
    if [ -z "$WAN_REPLY_GATEWAY" ] || ! is_valid_cidr "$WAN_REPLY_GATEWAY/32"; then
        log_msg warn "cannot discover WAN reply gateway for device: $WAN_REPLY_DEVICE; skipping manual WAN reply routing"
        WAN_REPLY_GATEWAY=""
        WAN_REPLY_SOURCE=""
        WAN_REPLY_SOURCE_IP=""
    else
        WAN_REPLY_SOURCE=$(printf '%s\n' "$WAN_REPLY_ROUTE" | awk '
            { for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }
        ')
        if [ -z "$WAN_REPLY_SOURCE" ]; then
            WAN_REPLY_ADDRESSES=$(
                "$IP_BIN" -4 -o addr show dev "$WAN_REPLY_DEVICE" scope global 2>/dev/null | \
                    awk '$3 == "inet" { split($4, address, "/"); print address[1] }'
            )
            wan_reply_addr_count=$(printf '%s\n' "$WAN_REPLY_ADDRESSES" | awk 'NF { count++ } END { print count + 0 }')
            if [ "$wan_reply_addr_count" -eq 0 ]; then
                log_msg warn "cannot discover WAN reply source IPv4 for device: $WAN_REPLY_DEVICE; skipping manual WAN reply routing"
                WAN_REPLY_GATEWAY=""
                WAN_REPLY_SOURCE=""
                WAN_REPLY_SOURCE_IP=""
            elif [ "$wan_reply_addr_count" -gt 1 ]; then
                log_msg err "cannot uniquely discover WAN reply source IPv4 for device: $WAN_REPLY_DEVICE"
                exit 1
            else
                WAN_REPLY_SOURCE=$WAN_REPLY_ADDRESSES
            fi
        fi
        if [ -n "$WAN_REPLY_SOURCE" ]; then
            WAN_REPLY_SOURCE=$(normalize_ipv4_entry "$WAN_REPLY_SOURCE" 2>/dev/null) || {
                log_msg warn "cannot discover WAN reply source IPv4 for device: $WAN_REPLY_DEVICE; skipping manual WAN reply routing"
                WAN_REPLY_GATEWAY=""
                WAN_REPLY_SOURCE=""
                WAN_REPLY_SOURCE_IP=""
            }
        fi
        if [ -n "$WAN_REPLY_SOURCE" ]; then
            WAN_REPLY_SOURCE_IP=${WAN_REPLY_SOURCE%/32}
            printf 'manual|%s|%s|%s|%s\n' "$WAN_REPLY_DEVICE" "$WAN_REPLY_GATEWAY" \
                "$WAN_REPLY_SOURCE_IP" "$WAN_REPLY_TABLE" > "$WORK_DIR/source-reply-tables"
            printf 'manual|%s|%s||%s\n' "$WAN_REPLY_SOURCE" "$WAN_REPLY_TABLE" \
                "$WAN_REPLY_PRIORITY" > "$WORK_DIR/source-reply-rows"
        fi
    fi
fi

mkdir -p "$WORK_DIR/sets" || exit 1
while IFS='|' read -r group routing_id _mark _table _priority enabled; do
    [ "$enabled" = "1" ] || continue
    : > "$WORK_DIR/sets/${routing_id}_b"
    : > "$WORK_DIR/sets/${routing_id}_f"
done < "$WORK_DIR/groups-ordered"

LIST_COUNT=0
TOTAL_CIDRS=0
ENABLED_LISTS=0
UNMATERIALIZED_SYNC_LISTS=0
UNMATERIALIZED_ASYNC_LISTS=0
: > "$WORK_DIR/list-state"
while IFS='|' read -r list_id group fallback source_type content_type enabled; do
    [ "$enabled" = "1" ] || continue
    ENABLED_LISTS=$((ENABLED_LISTS + 1))
    path="$MATERIALIZED_DIR/${list_id}.zone"
    if [ ! -f "$path" ]; then
        if [ "${EGRESS_MANAGER_SKIP_ASYNC_UPDATE:-0}" != "1" ] || \
           { [ "$source_type" != "remote" ] && [ "$content_type" != "domain" ]; }; then
            "$UPDATE_SH" one "$list_id" 9>&- >/dev/null 2>&1 || true
        fi
    fi
    if [ ! -f "$path" ]; then
        log_msg warn "apply.sh: materialization unavailable for List $list_id"
        if [ "$source_type" = "remote" ] || [ "$content_type" = "domain" ]; then
            UNMATERIALIZED_ASYNC_LISTS=$((UNMATERIALIZED_ASYNC_LISTS + 1))
        else
            UNMATERIALIZED_SYNC_LISTS=$((UNMATERIALIZED_SYNC_LISTS + 1))
        fi
        continue
    fi
    routing_id=$(model_row_field "$MODEL_DIR/groups" "$group" 2)
    [ -n "$routing_id" ] || exit 1
    list_normalized="$WORK_DIR/list-${list_id}.normalized"
    normalize_cidrs "$path" | sort -u > "$list_normalized"
    list_count=$(wc -l < "$list_normalized" | tr -d ' ')
    if [ "$list_count" -eq 0 ]; then
        if [ "$source_type" = "remote" ] || [ "$content_type" = "domain" ]; then
            UNMATERIALIZED_ASYNC_LISTS=$((UNMATERIALIZED_ASYNC_LISTS + 1))
        else
            UNMATERIALIZED_SYNC_LISTS=$((UNMATERIALIZED_SYNC_LISTS + 1))
        fi
        continue
    fi
    if [ "$fallback" = "0" ]; then
        set_file="$WORK_DIR/sets/${routing_id}_b"
    else
        set_file="$WORK_DIR/sets/${routing_id}_f"
    fi
    cat "$list_normalized" >> "$set_file"
    LIST_COUNT=$((LIST_COUNT + 1))
    printf '%s|%s|%s\n' "$list_id" "$group" "$list_count" >> "$WORK_DIR/list-state"
done < "$MODEL_DIR/lists"
while IFS='|' read -r _group routing_id _mark _table _priority enabled; do
    [ "$enabled" = "1" ] || continue
    for kind in b f; do
        set_file="$WORK_DIR/sets/${routing_id}_${kind}"
        [ -s "$set_file" ] || continue
        sort -u "$set_file" > "${set_file}.tmp" && mv -f "${set_file}.tmp" "$set_file"
        count=$(wc -l < "$set_file" | tr -d ' ')
        TOTAL_CIDRS=$((TOTAL_CIDRS + count))
    done
done < "$WORK_DIR/groups-ordered"
if [ "$ENABLED_LISTS" -gt 0 ] && [ "$LIST_COUNT" -eq 0 ]; then
    if [ "$UNMATERIALIZED_SYNC_LISTS" -eq 0 ] && [ "$UNMATERIALIZED_ASYNC_LISTS" -gt 0 ]; then
        log_msg warn "apply.sh: enabled remote/domain Lists awaiting materialization; applying default Group routing"
    else
        log_msg err "apply.sh: no enabled List has usable materialized addresses"
        exit 1
    fi
fi

: > "$WORK_DIR/routes"
while IFS='|' read -r group routing_id mark table priority enabled; do
    [ "$enabled" = "1" ] || continue
    status=$(group_state_field "$group" "status")
    network=$(group_state_field "$group" "network")
    device=$(group_state_field "$group" "device")
    if { [ "$status" = "online" ] || [ "$status" = "degraded" ]; } && \
       validate_safe_name "$network" && validate_safe_name "$device"; then
        gateway=$(detect_wan_gw "$device" "$network")
        printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
            "$group" "$status" "$network" "$device" "$gateway" "$mark" "$table" "$priority" \
            >> "$WORK_DIR/routes"
    else
        printf '%s|offline||||%s|%s|%s\n' \
            "$group" "$mark" "$table" "$priority" >> "$WORK_DIR/routes"
    fi
done < "$WORK_DIR/groups-ordered"
# Mark, table and priority come from the profile selected below.
printf '__block|offline||||||\n' >> "$WORK_DIR/routes"

routing_init || exit 1
: > "$WORK_DIR/source-reply-local-routes"
if [ -n "$WAN_REPLY_SOURCE" ]; then
    awk -v wan_dev="$WAN_REPLY_DEVICE" -v tbl="$WAN_REPLY_TABLE" '
        NR == FNR { if ($0 != "") keep_dev[$0] = 1; next }
        {
            for (i = 1; i < NF; i++) {
                if ($i == "dev" && ($(i + 1) == wan_dev || ($(i + 1) in keep_dev))) {
                    print tbl "|" $0
                    break
                }
            }
        }
    ' "$MODEL_DIR/ingress_interfaces" "$WORK_DIR/specific-routes" \
        > "$WORK_DIR/source-reply-local-routes"
fi
# Automatic WAN reply profiles from older releases are no longer selectable.
awk -F '|' '$1 == "wan" { print }' "$WORK_DIR/profiles" > "$WORK_DIR/retired-profiles"
awk -F '|' '$1 != "wan" { print }' "$WORK_DIR/profiles" > "$WORK_DIR/profiles.current"
mv "$WORK_DIR/profiles.current" "$WORK_DIR/profiles" || exit 1
# Bind each Group selection to an immutable route profile. Old profiles
# remain reachable by established connections after the nftables switch.
: > "$WORK_DIR/selected-routes"
while IFS='|' read -r group status network device gateway _mark _table _priority; do
    case "$group" in
        __block)
            kind=block
            ;;
        *)
            routing_id=$(model_row_field "$MODEL_DIR/groups" "$group" 2)
            [ -n "$routing_id" ] || exit 1
            kind="group:$routing_id"
            ;;
    esac
    row=$(routing_profile "$kind" "$status" "$device" "$gateway") || exit 1
    IFS='|' read -r _kind _signature mark table priority <<EOF
$row
EOF
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$group" "$status" "$network" "$device" "$gateway" "$mark" "$table" "$priority" >> "$WORK_DIR/selected-routes"
done < "$WORK_DIR/routes"
mv "$WORK_DIR/selected-routes" "$WORK_DIR/routes"
DEFAULT_MARK=$(awk -F '|' -v id="$DEFAULT_GROUP" '$1==id {print $6}' "$WORK_DIR/routes")
BLOCK_MARK=$(awk -F '|' '$1=="__block" {print $6}' "$WORK_DIR/routes")
BLOCK_TABLE=$(awk -F '|' '$1=="__block" {print $7}' "$WORK_DIR/routes")
BLOCK_PRIORITY=$(awk -F '|' '$1=="__block" {print $8}' "$WORK_DIR/routes")

# Reclaim profiles that no Group selects and no connection still references,
# so route changes cannot exhaust the mark, table, and priority ranges.
: > "$WORK_DIR/profiles.kept"
while IFS= read -r row; do
    [ -n "$row" ] || continue
    profile_mark=$(printf '%s\n' "$row" | cut -d '|' -f3)
    if awk -F '|' -v mark="$profile_mark" '$6 == mark { found=1 } END { exit(found ? 0 : 1) }' \
        "$WORK_DIR/routes" || profile_in_use "$profile_mark"; then
        printf '%s\n' "$row" >> "$WORK_DIR/profiles.kept"
    else
        printf '%s\n' "$row" >> "$WORK_DIR/retired-profiles"
    fi
done < "$WORK_DIR/profiles"
mv "$WORK_DIR/profiles.kept" "$WORK_DIR/profiles" || exit 1

NFT_BATCH="$WORK_DIR/nft.batch"
{
    if "$NFT_BIN" list table "$NFT_FAMILY" "$NFT_TABLE_NAME" >/dev/null 2>&1; then
        printf 'delete table %s %s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    fi
    printf 'add table %s %s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    while IFS='|' read -r group routing_id mark _table _priority enabled; do
        [ "$enabled" = "1" ] || continue
        for kind in b f; do
            set_file="$WORK_DIR/sets/${routing_id}_${kind}"
            [ -s "$set_file" ] || continue
            set_name="egm_g${routing_id}_${kind}"
            printf 'add set %s %s %s { type ipv4_addr; flags interval; auto-merge; policy performance; }\n' \
                "$NFT_FAMILY" "$NFT_TABLE_NAME" "$set_name"
            printf 'add element %s %s %s { ' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$set_name"
            awk 'BEGIN { first=1 } { if (!first) printf ", "; printf "%s", $0; first=0 } END { print " }" }' \
                "$set_file"
        done
    done < "$WORK_DIR/groups-ordered"
    # Run at mangle priority (-150): strictly after conntrack (-200) and before
    # dstnat (-100) so destination-NAT/redirects do not race with classification.
    printf 'add chain %s %s mangle_prerouting { type filter hook prerouting priority -150; policy accept; }\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    printf 'add chain %s %s egm_classify\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    # Hash dispatch: non-ingress packets cost one lookup instead of every rule.
    ingress_vmap=$(awk '!seen[$0]++ { printf "%s\"%s\" : jump egm_classify", (n++ ? ", " : ""), $0 }' \
        "$MODEL_DIR/ingress_interfaces")
    printf 'add rule %s %s mangle_prerouting meta nfproto ipv4 iifname vmap { %s }\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$ingress_vmap"
    # Established connections restore their profile mark with one hash lookup.
    restore_vmap=""
    while IFS='|' read -r kind _signature mark table _priority; do
        [ "$kind" != wan ] || continue
        printf 'add chain %s %s egm_p%s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$table"
        printf 'add rule %s %s egm_p%s meta mark set (meta mark & %s) | %s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$table" "$ROUTING_KEEP" "$mark"
        restore_vmap="${restore_vmap:+$restore_vmap, }$mark : goto egm_p$table"
    done < "$WORK_DIR/profiles"
    [ -z "$restore_vmap" ] || \
        printf 'add rule %s %s egm_classify ct direction original ct mark & %s vmap { %s }\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$ROUTING_MASK" "$restore_vmap"
    # Reply packets of inbound/port-forwarded connections, router-local traffic,
    # loopback, and L2/IPv4 broadcast, multicast, or Class E traffic must not be
    # policy-classified.
    printf 'add rule %s %s egm_classify ct direction reply return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    printf 'add rule %s %s egm_classify meta pkttype != unicast return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    printf 'add rule %s %s egm_classify ip daddr 127.0.0.0/8 return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    printf 'add rule %s %s egm_classify fib daddr type local return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    printf 'add rule %s %s egm_classify ip daddr 224.0.0.0/3 return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
    while IFS='|' read -r group routing_id _mark _table _priority enabled; do
        [ "$enabled" = "1" ] || continue
        mark=$(awk -F '|' -v id="$group" '$1==id {print $6}' "$WORK_DIR/routes")
        status=$(group_state_field "$group" "status")
        if [ "$status" = "online" ] || [ "$status" = "degraded" ]; then
            block_target="$mark"
            fallback_target="$mark"
        else
            block_target="$BLOCK_MARK"
            fallback_target="$DEFAULT_MARK"
        fi
        if [ -s "$WORK_DIR/sets/${routing_id}_b" ]; then
            printf 'add rule %s %s egm_classify ip daddr @egm_g%s_b meta mark set (meta mark & %s) | %s ct mark set (ct mark & %s) | %s return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$routing_id" "$ROUTING_KEEP" "$block_target" "$ROUTING_KEEP" "$block_target"
        fi
        if [ -s "$WORK_DIR/sets/${routing_id}_f" ]; then
            printf 'add rule %s %s egm_classify ip daddr @egm_g%s_f meta mark set (meta mark & %s) | %s ct mark set (ct mark & %s) | %s return\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$routing_id" "$ROUTING_KEEP" "$fallback_target" "$ROUTING_KEEP" "$fallback_target"
        fi
    done < "$WORK_DIR/groups-ordered"
    printf 'add rule %s %s egm_classify meta mark set (meta mark & %s) | %s ct mark set (ct mark & %s) | %s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME" "$ROUTING_KEEP" "$DEFAULT_MARK" "$ROUTING_KEEP" "$DEFAULT_MARK"
    if [ "$TCP_MSS_CLAMP" = "1" ] || [ "$BLOCK_INGRESS_IPV6" = "1" ]; then
        printf 'add chain %s %s mangle_forward { type filter hook forward priority mangle; policy accept; }\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
        if [ "$TCP_MSS_CLAMP" = "1" ]; then
            printf 'add rule %s %s mangle_forward meta nfproto ipv4 tcp flags syn / syn,rst ct mark & %s != 0 tcp option maxseg size set rt mtu\n' \
                "$NFT_FAMILY" "$NFT_TABLE_NAME" "$ROUTING_MASK"
            awk -F '|' '$1 != "__block" && ($2 == "online" || $2 == "degraded") && $4 != "" && !seen[$4]++ { print $4 }' \
                "$WORK_DIR/routes" > "$WORK_DIR/nft-active-devices"
            while IFS= read -r dev; do
                [ -r "$SYSFS_NET_DIR/$dev/mtu" ] || continue
                dev_mtu=$(cat "$SYSFS_NET_DIR/$dev/mtu" 2>/dev/null)
                case "$dev_mtu" in ''|*[!0-9]*) continue ;; esac
                if [ "$dev_mtu" -ge 576 ] && [ "$dev_mtu" -lt 1500 ]; then
                    printf 'add rule %s %s mangle_forward iifname "%s" meta nfproto ipv4 tcp flags syn / syn,rst tcp option maxseg size set %s\n' \
                        "$NFT_FAMILY" "$NFT_TABLE_NAME" "$dev" "$((dev_mtu - 40))"
                fi
            done < "$WORK_DIR/nft-active-devices"
        fi
        if [ "$BLOCK_INGRESS_IPV6" = "1" ] && [ "$NFT_FAMILY" = "inet" ]; then
            ingress_set=$(awk '!seen[$0]++ { printf "%s\"%s\"", (n++ ? ", " : ""), $0 }' \
                "$MODEL_DIR/ingress_interfaces")
            printf 'add rule %s %s mangle_forward iifname { %s } meta nfproto ipv6 ip6 daddr 2000::/3 reject with icmpx type no-route\n' \
                "$NFT_FAMILY" "$NFT_TABLE_NAME" "$ingress_set"
        fi
    fi
} > "$NFT_BATCH"

"$NFT_BIN" --check -f "$NFT_BATCH" || {
    log_msg err "apply.sh: nftables preflight failed"
    exit 1
}

STATE_DIR="${STATE_FILE%/*}"
mkdir -p "$STATE_DIR" || exit 1
NEW_STATE=$(mktemp "$STATE_DIR/.state.XXXXXX") || exit 1
{
    printf '{"enabled":true,"timestamp":"%s",' "$(json_escape "$(utc_now)")"
    printf '"nft_family":"%s","nft_table":"%s",' \
        "$(json_escape "$NFT_FAMILY")" "$(json_escape "$NFT_TABLE_NAME")"
    printf '"block":{"mark":%s,"table":%s,"rule_priority":%s},' \
        "$BLOCK_MARK" "$BLOCK_TABLE" "$BLOCK_PRIORITY"
    printf '"groups":['
    first=1
    while IFS='|' read -r group status network device gateway mark table priority; do
        case "$group" in __*) continue ;; esac
        [ "$first" = "1" ] || printf ','
        first=0
        egress=$(group_state_field "$group" "egress")
        forced=$(group_state_field "$group" "forced")
        printf '{"id":"%s","mark":%s,"table":%s,"rule_priority":%s,' \
            "$(json_escape "$group")" "$mark" "$table" "$priority"
        printf '"status":"%s","egress":"%s","network":"%s","device":"%s","gateway":"%s","forced":"%s"}' \
            "$(json_escape "$status")" "$(json_escape "$egress")" "$(json_escape "$network")" \
            "$(json_escape "$device")" "$(json_escape "$gateway")" "$(json_escape "$forced")"
    done < "$WORK_DIR/routes"
    printf '],"owned_rows":['
    first=1
    while IFS='|' read -r kind signature mark table priority; do
        [ "$first" = "1" ] || printf ','
        first=0
        printf '"%s"' "$(json_escape "__profile_$signature|$mark/$ROUTING_MASK|$table|$priority")"
    done < "$WORK_DIR/profiles"
    printf '],"mark_mask":%s,"routing_boot":"%s","routing_profiles":[' "$ROUTING_MASK" "$ROUTING_BOOT"
    first=1
    while IFS= read -r row; do
        [ "$first" = 1 ] || printf ','
        first=0
        printf '"%s"' "$(json_escape "$row")"
    done < "$WORK_DIR/profiles"
    printf '],"source_reply_tables":['
    first=1
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        [ "$first" = "1" ] || printf ','
        first=0
        printf '"%s"' "$(json_escape "$row")"
    done < "$WORK_DIR/source-reply-tables"
    printf '],"source_reply_rows":['
    first=1
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        [ "$first" = "1" ] || printf ','
        first=0
        printf '"%s"' "$(json_escape "$row")"
    done < "$WORK_DIR/source-reply-rows"
    printf '],"source_reply_local_routes":['
    first=1
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        [ "$first" = "1" ] || printf ','
        first=0
        printf '"%s"' "$(json_escape "$row")"
    done < "$WORK_DIR/source-reply-local-routes"
    printf '],"lists_count":%s,"cidrs_count":%s}\n' "$LIST_COUNT" "$TOTAL_CIDRS"
} > "$NEW_STATE"

# Snapshot the old classifier before staging any unreachable profiles.
: > "$WORK_DIR/old-nft"
OLD_STATE_ENABLED=$(json_file_get "$STATE_FILE" enabled)
OLD_NFT_FAMILY=$(json_file_get "$STATE_FILE" nft_family)
OLD_NFT_TABLE=$(json_file_get "$STATE_FILE" nft_table)
if "$NFT_BIN" list table "$NFT_FAMILY" "$NFT_TABLE_NAME" > "$WORK_DIR/old-nft" 2>/dev/null; then
    :
else
    : > "$WORK_DIR/old-nft"
fi
if [ "$OLD_STATE_ENABLED" = "true" ] && [ -n "$OLD_NFT_TABLE" ] && \
   { [ "$OLD_NFT_TABLE" != "$NFT_TABLE_NAME" ] || [ "$OLD_NFT_FAMILY" != "$NFT_FAMILY" ]; }; then
    log_msg err "stop Egress Manager before changing nft_table"
    exit 1
fi
OLD_LISTS_COUNT=$(json_file_get "$STATE_FILE" lists_count)
case "$OLD_LISTS_COUNT" in ''|*[!0-9]*) OLD_LISTS_COUNT=0 ;; esac
state_owned_rows "$STATE_FILE" > "$WORK_DIR/old-owned"
: > "$WORK_DIR/old-group-routes"
while IFS='|' read -r group _status _network _device _gateway _mark _table _priority; do
    case "$group" in __*) continue ;; esac
    old_mark=$(state_group_field "$STATE_FILE" "$group" mark)
    old_device=$(state_group_field "$STATE_FILE" "$group" device)
    old_egress=$(state_group_field "$STATE_FILE" "$group" egress)
    old_status=$(state_group_field "$STATE_FILE" "$group" status)
    old_forced=$(state_group_field "$STATE_FILE" "$group" forced)
    [ -z "$old_mark" ] || \
        printf '%s|%s|%s|%s|%s|%s\n' \
            "$group" "$old_mark" "$old_device" "$old_egress" "$old_status" "$old_forced" \
            >> "$WORK_DIR/old-group-routes"
done < "$WORK_DIR/routes"
state_source_reply_tables "$STATE_FILE" > "$WORK_DIR/old-source-reply-tables"
state_source_reply_rows "$STATE_FILE" > "$WORK_DIR/old-source-reply-rows"
state_source_reply_local_routes "$STATE_FILE" > "$WORK_DIR/old-source-reply-local-routes"
: > "$WORK_DIR/old-wan-reply-routes"
if [ -n "$WAN_REPLY_SOURCE" ]; then
    "$IP_BIN" -4 route show table "$WAN_REPLY_TABLE" default \
        > "$WORK_DIR/old-wan-reply-routes" 2>/dev/null || true
fi
WAN_REPLY_RULE_PRESENT=0
if [ -n "$WAN_REPLY_SOURCE" ]; then
    if source_reply_rule_present "$WAN_REPLY_SOURCE" "$WAN_REPLY_TABLE" \
        "$WAN_REPLY_PRIORITY"; then
        WAN_REPLY_RULE_PRESENT=1
    else
        WAN_REPLY_PRIORITY_RULES=$(
            "$IP_BIN" -4 rule list priority "$WAN_REPLY_PRIORITY" 2>/dev/null
        )
        WAN_REPLY_OLD_RULE_PRESENT=0
        while IFS='|' read -r _id old_source old_table _specific old_priority; do
            [ "$old_priority" = "$WAN_REPLY_PRIORITY" ] || continue
            if source_reply_rule_present "$old_source" "$old_table" "$old_priority"; then
                WAN_REPLY_OLD_RULE_PRESENT=1
                break
            fi
        done < "$WORK_DIR/old-source-reply-rows"
        if printf '%s\n' "$WAN_REPLY_PRIORITY_RULES" | grep -q '[^[:space:]]' && \
           [ "$WAN_REPLY_OLD_RULE_PRESENT" = 0 ]; then
            log_msg err "manual WAN reply rule priority is already in use: $WAN_REPLY_PRIORITY"
            exit 1
        fi
    fi
fi

STAGING=0
SWITCHED=0
COMMITTED=0
WAN_REPLY_RULE_ADDED=0
WAN_REPLY_ROUTE_CHANGED=0
WAN_REPLY_LOCAL_CHANGED=0
finish_routing() {
    if [ "$COMMITTED" != 1 ] && [ "$STAGING" = 1 ]; then
        if [ "$SWITCHED" = 1 ]; then
            {
                printf 'delete table %s %s\n' "$NFT_FAMILY" "$NFT_TABLE_NAME"
                cat "$WORK_DIR/old-nft"
            } > "$WORK_DIR/restore-nft"
            if ! "$NFT_BIN" -f "$WORK_DIR/restore-nft"; then
                log_msg err "cannot restore nftables; retaining staged routes and recovery ownership"
                cleanup_apply_temp
                return
            fi
        fi
        if [ "$WAN_REPLY_RULE_ADDED" = 1 ]; then
            delete_source_reply_rule "$WAN_REPLY_SOURCE" "$WAN_REPLY_TABLE" "" \
                "$WAN_REPLY_PRIORITY"
        fi
        if [ "$WAN_REPLY_LOCAL_CHANGED" = 1 ]; then
            while IFS= read -r row; do
                [ -n "$row" ] || continue
                grep -qxF "$row" "$WORK_DIR/old-source-reply-local-routes" 2>/dev/null && continue
                tbl="${row%%|*}"
                route="${row#*|}"
                if [ -z "$tbl" ] || [ -z "$route" ]; then continue; fi
                # Kernel-generated route tokens, never shell-evaluated.
                # shellcheck disable=SC2086
                "$IP_BIN" -4 route del $route table "$tbl" >/dev/null 2>&1 || true
            done < "$WORK_DIR/source-reply-local-routes"
        fi
        if [ "$WAN_REPLY_ROUTE_CHANGED" = 1 ]; then
            delete_source_reply_route "$WAN_REPLY_DEVICE" "$WAN_REPLY_GATEWAY" \
                "$WAN_REPLY_SOURCE_IP" "$WAN_REPLY_TABLE"
            while IFS= read -r route; do
                [ -n "$route" ] || continue
                # Kernel-generated route tokens are restored verbatim.
                # shellcheck disable=SC2086
                "$IP_BIN" -4 route replace $route table "$WAN_REPLY_TABLE" \
                    >/dev/null 2>&1 || true
            done < "$WORK_DIR/old-wan-reply-routes"
        fi
        routing_unstage
        rm -f "$STATE_FILE.pending"
    fi
    cleanup_apply_temp
}
trap finish_routing EXIT
trap 'exit 1' HUP INT TERM
# Record ownership before mutation for recovery after an interrupted apply.
cp "$NEW_STATE" "$STATE_FILE.pending" || exit 1
STAGING=1
routing_stage || exit 1
if [ -n "$WAN_REPLY_SOURCE" ]; then
    if [ -s "$WORK_DIR/source-reply-local-routes" ]; then
        WAN_REPLY_LOCAL_CHANGED=1
        while IFS='|' read -r tbl route; do
            if [ -z "$tbl" ] || [ -z "$route" ]; then continue; fi
            # Kernel-generated route tokens, never shell-evaluated.
            # shellcheck disable=SC2086
            "$IP_BIN" -4 route replace $route table "$tbl" || exit 1
        done < "$WORK_DIR/source-reply-local-routes"
    fi
    "$IP_BIN" -4 route replace table "$WAN_REPLY_TABLE" default \
        via "$WAN_REPLY_GATEWAY" dev "$WAN_REPLY_DEVICE" onlink \
        src "$WAN_REPLY_SOURCE_IP" || exit 1
    WAN_REPLY_ROUTE_CHANGED=1
fi
if [ -n "$WAN_REPLY_SOURCE" ] && [ "$WAN_REPLY_RULE_PRESENT" = 0 ]; then
    "$IP_BIN" -4 rule add priority "$WAN_REPLY_PRIORITY" \
        from "$WAN_REPLY_SOURCE" table "$WAN_REPLY_TABLE" || exit 1
    WAN_REPLY_RULE_ADDED=1
fi
"$NFT_BIN" -f "$NFT_BATCH" || exit 1
SWITCHED=1
mv -f "$NEW_STATE" "$STATE_FILE" || exit 1
NEW_STATE=""
COMMITTED=1
rm -f "$STATE_FILE.pending"

# Retain immutable profiles for established connections. Retire only legacy
# release ownership after the new classifier has been installed.
while IFS='|' read -r id mark table priority; do
    case "$id" in __profile_*) continue ;; esac
    [ -n "$id" ] || continue
    delete_exact_rule "$priority" "$mark" "$table"
    "$IP_BIN" -4 route flush table "$table" >/dev/null 2>&1 || true
done < "$WORK_DIR/old-owned"
while IFS='|' read -r _kind _signature mark table priority; do
    [ -n "$mark" ] || continue
    "$IP_BIN" -4 rule del priority "$priority" fwmark "$mark/$ROUTING_MASK" \
        table "$table" >/dev/null 2>&1 || true
    [ "$table" = "$WAN_REPLY_TABLE" ] || \
        "$IP_BIN" -4 route flush table "$table" >/dev/null 2>&1 || true
done < "$WORK_DIR/retired-profiles"
# Drop connections pinned to a Group's old path when the previous Egress is
# offline/missing or forced state changed (pin or release). On clean failback
# while the previous Egress stays online, flush UDP flows (DNS/DoH/QUIC/VPN)
# immediately while letting established TCP sessions drain on their preserved
# profile. Also flush default-Group UDP flows when a non-default Group recovers
# from offline or async Lists materialize so fallen-back UDP re-classifies.
FLUSH_DEFAULT_UDP=0
FLUSH_BLOCK_UDP=0
if [ "$OLD_STATE_ENABLED" = "true" ] && [ "$LIST_COUNT" -gt "$OLD_LISTS_COUNT" ]; then
    FLUSH_DEFAULT_UDP=1
fi
while IFS='|' read -r group old_mark old_device old_egress old_status old_forced; do
    new_row=$(awk -F '|' -v id="$group" '$1 == id { print; exit }' "$WORK_DIR/routes")
    new_status=$(printf '%s\n' "$new_row" | cut -d '|' -f2)
    new_device=$(printf '%s\n' "$new_row" | cut -d '|' -f4)
    if [ "$group" != "$DEFAULT_GROUP" ] && [ "$old_status" = "offline" ] && \
       { [ "$new_status" = "online" ] || [ "$new_status" = "degraded" ]; }; then
        FLUSH_DEFAULT_UDP=1
        FLUSH_BLOCK_UDP=1
    fi
    [ "$old_device" != "$new_device" ] || continue
    awk -F '|' -v mark="$old_mark" '$6 == mark { found=1 } END { exit(found ? 0 : 1) }' \
        "$WORK_DIR/routes" && continue
    new_forced=$(group_state_field "$group" "forced")
    if [ -n "$new_forced" ] || [ "$old_forced" != "$new_forced" ] || \
       ! egress_state_online "$old_egress" "$old_device"; then
        "$CONNTRACK_BIN" -D -f ipv4 --mark "$old_mark/$ROUTING_MASK" >/dev/null 2>&1 || true
    else
        "$CONNTRACK_BIN" -D -f ipv4 -p udp --mark "$old_mark/$ROUTING_MASK" >/dev/null 2>&1 || true
    fi
done < "$WORK_DIR/old-group-routes"
if [ "$FLUSH_DEFAULT_UDP" = "1" ] && [ -n "$DEFAULT_MARK" ]; then
    "$CONNTRACK_BIN" -D -f ipv4 -p udp --mark "$DEFAULT_MARK/$ROUTING_MASK" >/dev/null 2>&1 || true
fi
if [ "$FLUSH_BLOCK_UDP" = "1" ] && [ -n "$BLOCK_MARK" ]; then
    "$CONNTRACK_BIN" -D -f ipv4 -p udp --mark "$BLOCK_MARK/$ROUTING_MASK" >/dev/null 2>&1 || true
fi
while IFS= read -r row; do
    [ -n "$row" ] || continue
    grep -qxF "$row" "$WORK_DIR/source-reply-local-routes" 2>/dev/null && continue
    tbl="${row%%|*}"
    route="${row#*|}"
    if [ -z "$tbl" ] || [ -z "$route" ]; then continue; fi
    # Kernel-generated route tokens, never shell-evaluated.
    # shellcheck disable=SC2086
    "$IP_BIN" -4 route del $route table "$tbl" >/dev/null 2>&1 || true
done < "$WORK_DIR/old-source-reply-local-routes"
while IFS='|' read -r _id source table specific_priority reply_priority; do
    [ -n "$source" ] || continue
    if [ "$source" = "$WAN_REPLY_SOURCE" ] && [ "$table" = "$WAN_REPLY_TABLE" ] && \
       [ "$reply_priority" = "$WAN_REPLY_PRIORITY" ]; then
        continue
    fi
    delete_source_reply_rule "$source" "$table" "$specific_priority" "$reply_priority"
done < "$WORK_DIR/old-source-reply-rows"
while IFS='|' read -r id device gateway source table; do
    [ -n "$id" ] || continue
    if [ "$id" = manual ]; then
        if [ "$device" = "$WAN_REPLY_DEVICE" ] && \
           [ "$gateway" = "$WAN_REPLY_GATEWAY" ] && \
           [ "$source" = "$WAN_REPLY_SOURCE_IP" ] && \
           [ "$table" = "$WAN_REPLY_TABLE" ]; then
            continue
        fi
        delete_source_reply_route "$device" "$gateway" "$source" "$table"
        continue
    fi
    # Four-field rows are legacy automatic reply tables.
    table="$source"
    [ -n "$table" ] || continue
    [ "$table" != "$WAN_REPLY_TABLE" ] || continue
    "$IP_BIN" -4 route flush table "$table" >/dev/null 2>&1 || true
done < "$WORK_DIR/old-source-reply-tables"
log_msg info "apply.sh: applied $TOTAL_CIDRS CIDRs from $LIST_COUNT Lists across Groups"
printf 'OK: %s CIDRs, %s Lists\n' "$TOTAL_CIDRS" "$LIST_COUNT"
