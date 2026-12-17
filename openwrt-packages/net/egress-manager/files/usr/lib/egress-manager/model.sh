#!/bin/sh
# SPDX-License-Identifier: MIT
# model.sh - Validate and normalize Egress Manager v2 configuration

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
if ! command -v uci_get >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$COMMON_SH"
fi

MODEL_MAX_MARK=4294967295
MODEL_MAX_ROUTE_ID=2147483647
MODEL_MAX_PRIORITY=32765
DEFAULT_CHECK_CMD='ping -I {device} -c 1 -W 2 {gateway}'

model_is_reserved_table() {
    case "$1" in
        0|253|254|255) return 0 ;;
        *) return 1 ;;
    esac
}

model_error() {
    printf 'model: %s\n' "$*" >&2
    return 1
}

model_row_field() {
    local file="$1"
    local id="$2"
    local field="$3"

    awk -F '|' -v expected_id="$id" -v expected_field="$field" '
        $1 == expected_id { print $expected_field; exit }
    ' "$file"
}

model_safe_add() {
    egm_safe_add "$1" "$2" 1 "$3"
}

validate_model() {
    local output_dir="$1"
    local work_dir
    local sections_dir
    local section
    local enabled
    local network
    local check_cmd
    local connect_delay
    local externally_managed
    local default_connect_delay
    local health_interval
    local default_group
    local mark_base
    local mark_mask
    local mask_info
    local _mark_keep
    local mark_step
    local mark_width
    local egress_probe_target
    local table_base
    local priority_base
    local nft_table
    local nft_family
    local nft_table_name
    local tcp_mss_clamp
    local block_ingress_ipv6
    local max_routing_id
    local routing_id
    local delta
    local mark
    local table
    local rule_priority
    local block_mark
    local block_table
    local block_priority
    local group
    local group_enabled
    local egress
    local priority
    local member_enabled
    local source_type
    local content_type
    local fallback
    local download_egress
    local ifname
    local wan_reply_device
    local wan_reply_table

    [ -n "$output_dir" ] || return 1
    work_dir="${output_dir}.tmp.$$"
    sections_dir="$work_dir/sections"
    rm -rf "$work_dir"
    mkdir -p "$sections_dir" || return 1

    for section in egress group group_member list; do
        if ! get_sections_file "$section" "$sections_dir/$section"; then
            rm -rf "$work_dir"
            model_error "cannot enumerate $section sections"
            return 1
        fi
    done

    : > "$work_dir/egresses"
    : > "$work_dir/groups"
    : > "$work_dir/members"
    : > "$work_dir/lists"
    : > "$work_dir/ingress_interfaces"
    : > "$work_dir/wan_reply"

    default_group=$(uci_get_global "default_group" "")
    wan_reply_device=$(uci_get_global "wan_reply_device" "")
    wan_reply_table=$(uci_get_global "wan_reply_table" "")
    if { [ -n "$wan_reply_device" ] && [ -z "$wan_reply_table" ]; } || \
       { [ -z "$wan_reply_device" ] && [ -n "$wan_reply_table" ]; }; then
        rm -rf "$work_dir"
        model_error "WAN reply device and table must be configured together"
        return 1
    fi
    if [ -n "$wan_reply_device" ]; then
        if ! validate_safe_name "$wan_reply_device"; then
            rm -rf "$work_dir"
            model_error "invalid WAN reply device"
            return 1
        fi
        if ! validate_safe_name "$wan_reply_table"; then
            rm -rf "$work_dir"
            model_error "invalid WAN reply table"
            return 1
        fi
        case "$wan_reply_table" in local|main|default|unspec|0|253|254|255)
            rm -rf "$work_dir"
            model_error "reserved WAN reply table"
            return 1
            ;;
        esac
        printf '%s|%s\n' "$wan_reply_device" "$wan_reply_table" > "$work_dir/wan_reply"
    fi
    tcp_mss_clamp=$(uci_get_global "tcp_mss_clamp" "1")
    case "$tcp_mss_clamp" in 0|1) ;; *)
        rm -rf "$work_dir"
        model_error "invalid tcp_mss_clamp value"
        return 1
    esac
    block_ingress_ipv6=$(uci_get_global "block_ingress_ipv6" "0")
    case "$block_ingress_ipv6" in 0|1) ;; *)
        rm -rf "$work_dir"
        model_error "invalid block_ingress_ipv6 value"
        return 1
    esac
    nft_table=$(uci_get_global "nft_table" "inet egress_manager")
    case "$nft_table" in
        *' '*)
            nft_family="${nft_table%% *}"
            nft_table_name="${nft_table#* }"
            ;;
        *)
            rm -rf "$work_dir"
            model_error "invalid nft_table: must be '<family> <name>'"
            return 1
            ;;
    esac
    case "$nft_family" in inet|ip) ;; *)
        rm -rf "$work_dir"
        model_error "invalid nft_table family: $nft_family"
        return 1
    esac
    if ! validate_safe_name "$nft_table_name"; then
        rm -rf "$work_dir"
        model_error "invalid nft_table name: $nft_table_name"
        return 1
    fi
    if [ "$block_ingress_ipv6" = "1" ] && [ "$nft_family" != "inet" ]; then
        rm -rf "$work_dir"
        model_error "block_ingress_ipv6 requires an inet nft_table family"
        return 1
    fi
    mark_mask=$(parse_uint "$(uci_get_global "mark_mask" "0x1fff0000")") || {
        rm -rf "$work_dir"
        model_error "invalid mark mask"
        return 1
    }
    if ! uint_in_range "$mark_mask" 1 "$MODEL_MAX_MARK"; then
        rm -rf "$work_dir"
        model_error "mark mask out of range"
        return 1
    fi
    mask_info=$(egm_parse_mark_mask "$mark_mask") || {
        rm -rf "$work_dir"
        model_error "mark mask must be a contiguous bitmask"
        return 1
    }
    IFS='|' read -r _mark_keep mark_step mark_width <<EOF
$mask_info
EOF
    mark_base=$(parse_uint "$(uci_get_global "mark_base" "0x10000000")") || {
        rm -rf "$work_dir"
        model_error "invalid mark base"
        return 1
    }
    if [ "$mark_base" = "0" ]; then
        rm -rf "$work_dir"
        model_error "mark base must be nonzero"
        return 1
    fi
    if ! uint_in_range "$mark_base" 1 "$MODEL_MAX_MARK"; then
        rm -rf "$work_dir"
        model_error "mark base overflow"
        return 1
    fi
    if ! egm_mark_fits_mask "$mark_base" "$mark_step" "$mark_width"; then
        rm -rf "$work_dir"
        model_error "mark base must fit inside mark_mask"
        return 1
    fi
    table_base=$(parse_uint "$(uci_get_global "rt_table_base" "40000")") || {
        rm -rf "$work_dir"
        model_error "invalid routing table base"
        return 1
    }
    if ! uint_in_range "$table_base" 1 "$MODEL_MAX_ROUTE_ID" || \
       model_is_reserved_table "$table_base"; then
        rm -rf "$work_dir"
        model_error "routing table base must not be 0, 253, 254, 255, or exceed $MODEL_MAX_ROUTE_ID"
        return 1
    fi
    priority_base=$(parse_uint "$(uci_get_global "mark_rule_priority_base" "20000")") || {
        rm -rf "$work_dir"
        model_error "invalid rule priority base"
        return 1
    }
    if [ -s "$work_dir/wan_reply" ]; then
        if [ "$priority_base" = "0" ] || [ "$priority_base" = "1" ]; then
            rm -rf "$work_dir"
            model_error "rule priority base must be greater than one when WAN reply routing is enabled"
            return 1
        fi
    elif [ "$priority_base" = "0" ]; then
        rm -rf "$work_dir"
        model_error "rule priority base must be positive"
        return 1
    fi
    if ! uint_in_range "$priority_base" 1 "$MODEL_MAX_PRIORITY"; then
        rm -rf "$work_dir"
        model_error "rule priority base must not exceed $MODEL_MAX_PRIORITY"
        return 1
    fi
    default_connect_delay=$(parse_uint "$(uci_get_global "connect_delay" "10")") || {
        rm -rf "$work_dir"
        model_error "invalid connect delay"
        return 1
    }
    health_interval=$(parse_uint "$(uci_get_global "health_interval" "60")") || {
        rm -rf "$work_dir"
        model_error "invalid health interval"
        return 1
    }
    [ "$health_interval" != "0" ] || {
        rm -rf "$work_dir"
        model_error "health interval must be positive"
        return 1
    }

    while IFS= read -r section; do
        [ -n "$section" ] || continue
        if ! validate_uci_id "$section"; then
            rm -rf "$work_dir"
            model_error "invalid egress id: $section"
            return 1
        fi
        enabled=$(uci_get "$section" "enabled" "1")
        case "$enabled" in 0|1) ;; *)
            rm -rf "$work_dir"
            model_error "egress $section has invalid enabled value"
            return 1
        esac
        network=$(uci_get "$section" "network" "")
        check_cmd=$(uci_get "$section" "check_cmd" "$DEFAULT_CHECK_CMD")
        connect_delay=$(uci_get "$section" "connect_delay" "$default_connect_delay")
        externally_managed=$(uci_get "$section" "externally_managed" "1")
        if ! validate_safe_name "$network"; then
            rm -rf "$work_dir"
            model_error "egress $section has invalid network"
            return 1
        fi
        case "$check_cmd" in *'{device}'*) ;; *)
            rm -rf "$work_dir"
            model_error "egress $section check command must contain {device}"
            return 1
        esac
        connect_delay=$(parse_uint "$connect_delay") || {
            rm -rf "$work_dir"
            model_error "egress $section has invalid connect delay"
            return 1
        }
        case "$externally_managed" in 0|1) ;; *)
            rm -rf "$work_dir"
            model_error "egress $section has invalid externally_managed value"
            return 1
        esac
        egress_probe_target=$(uci_get "$section" "probe_target" "")
        if [ -n "$egress_probe_target" ]; then
            case "$egress_probe_target" in
                */*)
                    rm -rf "$work_dir"
                    model_error "egress $section has invalid probe_target"
                    return 1
                    ;;
            esac
            if ! is_valid_cidr "$egress_probe_target/32"; then
                rm -rf "$work_dir"
                model_error "egress $section has invalid probe_target"
                return 1
            fi
        fi
        # check_cmd stays last: it may contain "|", and read keeps the remainder.
        printf '%s|%s|%s|%s|%s|%s\n' \
            "$section" "$network" "$connect_delay" "$enabled" \
            "$externally_managed" "$check_cmd" \
            >> "$work_dir/egresses"
    done < "$sections_dir/egress"

    [ -s "$work_dir/egresses" ] || {
        rm -rf "$work_dir"
        model_error "no egress sections configured"
        return 1
    }

    while IFS= read -r section; do
        [ -n "$section" ] || continue
        if ! validate_uci_id "$section"; then
            rm -rf "$work_dir"
            model_error "invalid group id: $section"
            return 1
        fi
        enabled=$(uci_get "$section" "enabled" "1")
        case "$enabled" in 0|1) ;; *)
            rm -rf "$work_dir"
            model_error "group $section has invalid enabled value"
            return 1
        esac
        routing_id=$(parse_uint "$(uci_get "$section" "routing_id" "")") || {
            rm -rf "$work_dir"
            model_error "group $section has invalid routing_id"
            return 1
        }
        [ "$routing_id" != "0" ] || {
            rm -rf "$work_dir"
            model_error "group $section routing_id must be positive"
            return 1
        }
        if ! uint_in_range "$routing_id" 1 "$MODEL_MAX_ROUTE_ID"; then
            rm -rf "$work_dir"
            model_error "group $section routing_id overflow"
            return 1
        fi
        if awk -F '|' -v rid="$routing_id" '$2 == rid { found=1 } END { exit(found ? 0 : 1) }' \
            "$work_dir/groups"; then
            rm -rf "$work_dir"
            model_error "duplicate routing_id: $routing_id"
            return 1
        fi
        delta=$((routing_id - 1))
        if ! uint_in_range "$delta" 0 "$mark_width"; then
            rm -rf "$work_dir"
            model_error "group $section mark overflow"
            return 1
        fi
        mark=$(egm_safe_add "$mark_base" "$delta" "$mark_step" "$MODEL_MAX_MARK") || {
            rm -rf "$work_dir"
            model_error "group $section mark overflow"
            return 1
        }
        [ "$mark" != "0" ] || {
            rm -rf "$work_dir"
            model_error "group $section derived mark must be nonzero"
            return 1
        }
        egm_mark_fits_mask "$mark" "$mark_step" "$mark_width" || {
            rm -rf "$work_dir"
            model_error "group $section mark overflow"
            return 1
        }
        table=$(model_safe_add "$table_base" "$delta" "$MODEL_MAX_ROUTE_ID") || {
            rm -rf "$work_dir"
            model_error "group $section routing table overflow"
            return 1
        }
        if model_is_reserved_table "$table"; then
            rm -rf "$work_dir"
            model_error "group $section routing table uses reserved table: $table"
            return 1
        fi
        rule_priority=$(model_safe_add "$priority_base" "$delta" "$MODEL_MAX_PRIORITY") || {
            rm -rf "$work_dir"
            model_error "group $section rule priority overflow"
            return 1
        }
        printf '%s|%s|%s|%s|%s|%s\n' \
            "$section" "$routing_id" "$mark" "$table" "$rule_priority" "$enabled" \
            >> "$work_dir/groups"
    done < "$sections_dir/group"

    [ -s "$work_dir/groups" ] || {
        rm -rf "$work_dir"
        model_error "no group sections configured"
        return 1
    }

    max_routing_id=$(awk -F '|' '$6 == 1 && $2 > max { max=$2 } END { print max + 0 }' \
        "$work_dir/groups")
    if ! uint_in_range "$max_routing_id" 0 "$mark_width"; then
        rm -rf "$work_dir"
        model_error "blocking mark overflow"
        return 1
    fi
    block_mark=$(egm_safe_add "$mark_base" "$max_routing_id" "$mark_step" "$MODEL_MAX_MARK") || {
        rm -rf "$work_dir"
        model_error "blocking mark overflow"
        return 1
    }
    egm_mark_fits_mask "$block_mark" "$mark_step" "$mark_width" || {
        rm -rf "$work_dir"
        model_error "blocking mark overflow"
        return 1
    }
    block_table=$(model_safe_add "$table_base" "$max_routing_id" "$MODEL_MAX_ROUTE_ID") || {
        rm -rf "$work_dir"
        model_error "blocking routing table overflow"
        return 1
    }
    if model_is_reserved_table "$block_table"; then
        rm -rf "$work_dir"
        model_error "blocking routing table uses reserved table: $block_table"
        return 1
    fi
    block_priority=$(model_safe_add "$priority_base" "$max_routing_id" "$MODEL_MAX_PRIORITY") || {
        rm -rf "$work_dir"
        model_error "blocking rule priority overflow"
        return 1
    }
    uint_in_range "$block_priority" 1 "$MODEL_MAX_PRIORITY" || {
        rm -rf "$work_dir"
        model_error "blocking rule priority overflow"
        return 1
    }
    if [ -z "$default_group" ] || \
       [ "$(model_row_field "$work_dir/groups" "$default_group" 6)" != "1" ]; then
        rm -rf "$work_dir"
        model_error "default group is missing or disabled: $default_group"
        return 1
    fi

    while IFS= read -r section; do
        [ -n "$section" ] || continue
        if ! validate_uci_id "$section"; then
            rm -rf "$work_dir"
            model_error "invalid group member id: $section"
            return 1
        fi
        group=$(uci_get "$section" "group" "")
        egress=$(uci_get "$section" "egress" "")
        priority=$(parse_uint "$(uci_get "$section" "priority" "100")") || {
            rm -rf "$work_dir"
            model_error "group member $section has invalid priority"
            return 1
        }
        if [ -z "$(model_row_field "$work_dir/groups" "$group" 1)" ]; then
            rm -rf "$work_dir"
            model_error "group member $section references unknown group: $group"
            return 1
        fi
        member_enabled=$(model_row_field "$work_dir/egresses" "$egress" 4)
        if [ -z "$member_enabled" ]; then
            rm -rf "$work_dir"
            model_error "group member $section references unknown egress: $egress"
            return 1
        fi
        if awk -F '|' -v gid="$group" -v eid="$egress" \
            '$1 == gid && $2 == eid { found=1 } END { exit(found ? 0 : 1) }' \
            "$work_dir/members"; then
            rm -rf "$work_dir"
            model_error "group $group has duplicate egress: $egress"
            return 1
        fi
        if [ "$member_enabled" = "1" ] && \
           [ "$(model_row_field "$work_dir/groups" "$group" 6)" = "1" ]; then
            printf '%s|%s|%s\n' "$group" "$egress" "$priority" >> "$work_dir/members"
        fi
    done < "$sections_dir/group_member"

    while IFS= read -r section; do
        [ -n "$section" ] || continue
        if ! validate_uci_id "$section"; then
            rm -rf "$work_dir"
            model_error "invalid list id: $section"
            return 1
        fi
        enabled=$(uci_get "$section" "enabled" "1")
        case "$enabled" in 0|1) ;; *)
            rm -rf "$work_dir"
            model_error "list $section has invalid enabled value"
            return 1
        esac
        group=$(uci_get "$section" "group" "")
        fallback=$(uci_get "$section" "fallback_default" "1")
        source_type=$(uci_get "$section" "source_type" "")
        content_type=$(uci_get "$section" "content_type" "ip")
        case "$fallback" in 0|1) ;; *)
            rm -rf "$work_dir"
            model_error "list $section has invalid fallback_default"
            return 1
        esac
        case "$source_type" in inline|local|remote) ;; *)
            rm -rf "$work_dir"
            model_error "list $section has invalid source_type"
            return 1
        esac
        case "$content_type" in ip|domain) ;; *)
            rm -rf "$work_dir"
            model_error "list $section has invalid content_type"
            return 1
        esac
        download_egress=$(uci_get "$section" "download_egress" "")
        if [ -n "$download_egress" ] && \
           [ -z "$(model_row_field "$work_dir/egresses" "$download_egress" 4)" ]; then
            rm -rf "$work_dir"
            model_error "list $section references unknown download egress: $download_egress"
            return 1
        fi
        group_enabled=$(model_row_field "$work_dir/groups" "$group" 6)
        if [ -z "$group_enabled" ] || \
           { [ "$enabled" = "1" ] && [ "$group_enabled" != "1" ]; }; then
            rm -rf "$work_dir"
            model_error "list $section references unknown or disabled group: $group"
            return 1
        fi
        printf '%s|%s|%s|%s|%s|%s\n' \
            "$section" "$group" "$fallback" "$source_type" "$content_type" "$enabled" \
            >> "$work_dir/lists"
    done < "$sections_dir/list"

    uci_get_list "global" "ingress_interface" | while IFS= read -r ifname; do
        [ -n "$ifname" ] || continue
        validate_safe_name "$ifname" || exit 1
        printf '%s\n' "$ifname"
    done > "$work_dir/ingress_interfaces" || {
        rm -rf "$work_dir"
        model_error "invalid ingress interface"
        return 1
    }
    [ -s "$work_dir/ingress_interfaces" ] || {
        rm -rf "$work_dir"
        model_error "no ingress interfaces configured"
        return 1
    }

    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
        "$default_group" "$mark_base" "$table_base" "$priority_base" \
        "$default_connect_delay" "$tcp_mss_clamp" "$block_ingress_ipv6" "$mark_mask" \
        > "$work_dir/global"
    rm -rf "$sections_dir"
    rm -rf "$output_dir"
    mv "$work_dir" "$output_dir"
}

if [ "${0##*/}" = "model.sh" ]; then
    validate_model "${1:-}" || exit 1
fi
