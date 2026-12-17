#!/bin/sh
# SPDX-License-Identifier: MIT
# migrate.sh - Transactionally migrate legacy Egress Manager UCI to schema v2

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
MODEL_SH="${EGRESS_MANAGER_MODEL_SH:-/usr/lib/egress-manager/model.sh}"
if ! command -v uci_get >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$COMMON_SH"
fi
if ! command -v validate_model >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$MODEL_SH"
fi

MIGRATION_LEGACY_DEFAULT_CHECK='ping -I {device} -c 1 -W 2 8.8.8.8'
MIGRATION_DEFAULT_CHECK='ping -I {device} -c 1 -W 2 {gateway}'

migration_id() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g'
}

migration_section_exists() {
    [ -n "$(uci -q get "${CONFIG_NAME}.$1" 2>/dev/null)" ]
}

migration_ensure_section() {
    local id="$1"
    local type="$2"

    if ! migration_section_exists "$id"; then
        uci -q set "${CONFIG_NAME}.${id}=${type}" || return 1
    fi
    [ "$(uci -q get "${CONFIG_NAME}.${id}" 2>/dev/null)" = "$type" ]
}

migration_unique_id() {
    local base="$1"
    local expected_type="$2"
    local id="$base"
    local suffix=2
    local existing_type

    while migration_section_exists "$id"; do
        existing_type=$(uci -q get "${CONFIG_NAME}.${id}" 2>/dev/null)
        [ "$existing_type" = "$expected_type" ] && {
            printf '%s\n' "$id"
            return 0
        }
        id="${base}_${suffix}"
        suffix=$((suffix + 1))
    done
    printf '%s\n' "$id"
}

migration_find_egress() {
    local network="$1"
    local sections_file="$2"
    local id

    get_sections_file "egress" "$sections_file"
    while IFS= read -r id; do
        [ "$(uci_get "$id" "network" "")" = "$network" ] || continue
        printf '%s\n' "$id"
        return 0
    done < "$sections_file"
    return 1
}

migration_ensure_egress() {
    local network="$1"
    local enabled="${2:-1}"
    local check_cmd="${3:-$MIGRATION_DEFAULT_CHECK}"
    local connect_delay="${4:-}"
    local sections_file="$5"
    local id
    local base

    [ "$check_cmd" != "$MIGRATION_LEGACY_DEFAULT_CHECK" ] || \
        check_cmd="$MIGRATION_DEFAULT_CHECK"

    id=$(migration_find_egress "$network" "$sections_file" 2>/dev/null) && {
        [ "$enabled" = "1" ] && uci -q set "${CONFIG_NAME}.${id}.enabled=1"
        printf '%s\n' "$id"
        return 0
    }
    base="egress_$(migration_id "$network")"
    id=$(migration_unique_id "$base" "egress") || return 1
    migration_ensure_section "$id" "egress" || return 1
    uci -q set "${CONFIG_NAME}.${id}.name=$network" || return 1
    uci -q set "${CONFIG_NAME}.${id}.enabled=$enabled" || return 1
    uci -q set "${CONFIG_NAME}.${id}.network=$network" || return 1
    uci -q set "${CONFIG_NAME}.${id}.check_cmd=$check_cmd" || return 1
    if [ -n "$connect_delay" ]; then
        uci -q set "${CONFIG_NAME}.${id}.connect_delay=$connect_delay" || return 1
    fi
    printf '%s\n' "$id"
}

migration_create_group() {
    local id="$1"
    local name="$2"
    local routing_id="$3"

    migration_ensure_section "$id" "group" || return 1
    uci -q set "${CONFIG_NAME}.${id}.name=$name" || return 1
    uci -q set "${CONFIG_NAME}.${id}.enabled=1" || return 1
    uci -q set "${CONFIG_NAME}.${id}.routing_id=$routing_id" || return 1
}

migration_create_member() {
    local group="$1"
    local egress="$2"
    local priority="$3"
    local base
    local id

    base="member_$(migration_id "$group")_$(migration_id "$egress")"
    id=$(migration_unique_id "$base" "group_member") || return 1
    migration_ensure_section "$id" "group_member" || return 1
    uci -q set "${CONFIG_NAME}.${id}.group=$group" || return 1
    uci -q set "${CONFIG_NAME}.${id}.egress=$egress" || return 1
    uci -q set "${CONFIG_NAME}.${id}.priority=$priority" || return 1
}

migration_validate() {
    local output_dir="$1"

    if [ -n "${EGRESS_MANAGER_MODEL_VALIDATE_CMD:-}" ]; then
        "$EGRESS_MANAGER_MODEL_VALIDATE_CMD" "$output_dir"
    else
        validate_model "$output_dir"
    fi
}

migration_repair_v2_anonymous_sections() {
    local temp_dir="$1"
    local extended_show="$temp_dir/sections-extended.show"
    local id_show="$temp_dir/sections-id.show"
    local extended_sections="$temp_dir/sections-extended"
    local id_sections="$temp_dir/sections-id"
    local anonymous_sections="$temp_dir/sections-anonymous"
    local reversed_sections="$temp_dir/sections-anonymous-reversed"
    local type
    local id

    uci -q show "$CONFIG_NAME" > "$extended_show" || return 1
    uci -q -X show "$CONFIG_NAME" > "$id_show" || return 1
    : > "$extended_sections"
    : > "$id_sections"
    for type in egress group group_member list; do
        sed -n "s/^${CONFIG_NAME}\.\([^.=]*\)=${type}$/\1|${type}/p" \
            "$extended_show" >> "$extended_sections"
        sed -n "s/^${CONFIG_NAME}\.\([^.=]*\)=${type}$/\1|${type}/p" \
            "$id_show" >> "$id_sections"
    done

    awk -F '|' '
        FILENAME == ARGV[1] {
            extended[FNR] = $1
            section_type[FNR] = $2
            next
        }
        extended[FNR] ~ /^@/ && $2 == section_type[FNR] {
            print $1 "|" $2
        }
    ' "$extended_sections" "$id_sections" > "$anonymous_sections"
    awk '{ rows[NR] = $0 } END { for (i = NR; i > 0; i--) print rows[i] }' \
        "$anonymous_sections" > "$reversed_sections"

    while IFS='|' read -r id type; do
        [ -n "$id" ] || continue
        validate_safe_name "$id" || return 1
        case "$type" in egress|group|group_member|list) ;; *) return 1 ;; esac
        # Assigning the internal cfg ID as the explicit name converts the
        # section from anonymous to named without changing existing references.
        uci -q rename "${CONFIG_NAME}.${id}=${id}" || return 1
    done < "$reversed_sections"
}

migration_repair_v2_ingress() {
    local temp_dir="$1"
    local current_values="$temp_dir/ingress-current"
    local normalized_values="$temp_dir/ingress-normalized"
    local value
    local id

    uci_get_list "global" "ingress_interface" > "$current_values" 2>/dev/null || true
    : > "$normalized_values"
    while IFS= read -r value; do
        for id in $value; do
            validate_safe_name "$id" || return 1
            printf '%s\n' "$id" >> "$normalized_values"
        done
    done < "$current_values"
    [ -s "$normalized_values" ] || printf '%s\n' 'br-lan' > "$normalized_values"

    cmp -s "$current_values" "$normalized_values" && return 0

    uci -q delete "${CONFIG_NAME}.global.ingress_interface" 2>/dev/null || true
    while IFS= read -r id; do
        uci -q add_list "${CONFIG_NAME}.global.ingress_interface=$id" || return 1
    done < "$normalized_values"
    return 0
}

migration_repair_v2_check_commands() {
    local temp_dir="$1"
    local egress_sections="$temp_dir/egresses-check-command"
    local id

    get_sections_file "egress" "$egress_sections" || return 1
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        if [ "$(uci_get "$id" "check_cmd" "$MIGRATION_DEFAULT_CHECK")" = \
             "$MIGRATION_LEGACY_DEFAULT_CHECK" ]; then
            uci -q set "${CONFIG_NAME}.${id}.check_cmd=$MIGRATION_DEFAULT_CHECK" || return 1
        fi
    done < "$egress_sections"
}

migration_ensure_compatible_mark_mask() {
    local raw_base
    local raw_mask
    local base_dec
    local mask_dec
    local mask_info
    local _keep
    local step
    local width
    local compat_mask

    raw_base=$(uci_get_global "mark_base" "0x10000000")
    raw_mask=$(uci_get_global "mark_mask" "0x1fff0000")
    base_dec=$(parse_uint "$raw_base" 2>/dev/null) || return 0
    mask_dec=$(parse_uint "$raw_mask" 2>/dev/null) || return 0
    uint_in_range "$base_dec" 1 4294967295 || return 0
    uint_in_range "$mask_dec" 1 4294967295 || return 0
    mask_info=$(egm_parse_mark_mask "$mask_dec" 2>/dev/null) || return 0
    IFS='|' read -r _keep step width <<EOF
$mask_info
EOF
    if egm_mark_fits_mask "$base_dec" "$step" "$width"; then
        return 0
    fi
    if uint_in_range "$base_dec" 1 65535; then
        compat_mask="0x0000ffff"
    elif uint_in_range "$base_dec" 1 16777215; then
        compat_mask="0x00ffffff"
    else
        compat_mask="0xffffffff"
    fi
    uci -q set "${CONFIG_NAME}.global.mark_mask=${compat_mask}" || return 1
}

migration_repair_v2() {
    local temp_dir="$1"
    local option

    migration_repair_v2_anonymous_sections "$temp_dir" || return 1
    migration_repair_v2_ingress "$temp_dir" || return 1
    migration_repair_v2_check_commands "$temp_dir" || return 1
    migration_ensure_compatible_mark_mask || return 1
    if [ -z "$(uci_get_global "wan_reply_device" "")" ] && \
       [ -n "$(uci_get_global "wan_reply_table" "")" ]; then
        uci -q delete "${CONFIG_NAME}.global.wan_reply_table" 2>/dev/null || true
    fi
    for option in wan_reply_zone wan_reply_ip wan_reply_rule_priority; do
        uci -q delete "${CONFIG_NAME}.global.${option}" 2>/dev/null || true
    done
    migration_validate "$temp_dir/model-repaired"
}

migration_stage_v2() {
    local temp_dir="$1"
    local list_sections="$temp_dir/lists"
    local wan_sections="$temp_dir/wans"
    local egress_sections="$temp_dir/egresses"
    local ingress_values="$temp_dir/ingress"
    local id
    local network
    local enabled
    local priority
    local check_cmd
    local delay
    local egress
    local group
    local source_type
    local next_routing_id=1
    local default_group=""
    local priority_members=0

    get_sections_file "list" "$list_sections" || return 1
    get_sections_file "wan" "$wan_sections" || return 1
    uci_get_list "global" "incoming_interface" > "$ingress_values" 2>/dev/null || true

    uci -q set "${CONFIG_NAME}.global.mark_base=$(uci_get_global "mark" "0x10000000")" || return 1
    migration_ensure_compatible_mark_mask || return 1
    uci -q set "${CONFIG_NAME}.global.rt_table_base=$(uci_get_global "rt_table" "40000")" || return 1
    uci -q set "${CONFIG_NAME}.global.mark_rule_priority_base=$(uci_get_global "mark_rule_priority" "20000")" || return 1
    uci -q set "${CONFIG_NAME}.global.health_interval=$(uci_get_global "wan_health_interval" "60")" || return 1
    uci -q set "${CONFIG_NAME}.global.connect_delay=$(uci_get_global "wan_connect_delay" "10")" || return 1

    uci -q delete "${CONFIG_NAME}.global.ingress_interface" 2>/dev/null || true
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        uci -q add_list "${CONFIG_NAME}.global.ingress_interface=$id" || return 1
    done < "$ingress_values"
    if [ ! -s "$ingress_values" ]; then
        uci -q add_list "${CONFIG_NAME}.global.ingress_interface=br-lan" || return 1
    fi

    if [ -s "$wan_sections" ]; then
        group="migrated_priority"
        migration_create_group "$group" "Migrated Priority" "$next_routing_id" || return 1
        next_routing_id=$((next_routing_id + 1))
        while IFS= read -r id; do
            [ -n "$id" ] || continue
            enabled=$(uci_get "$id" "enabled" "1")
            [ "$enabled" = "1" ] || continue
            network=$(uci_get "$id" "network" "")
            [ -n "$network" ] || network=$(uci_get "$id" "ifname" "")
            validate_safe_name "$network" || return 1
            priority=$(uci_get "$id" "priority" "100")
            check_cmd=$(uci_get "$id" "check_cmd" "$MIGRATION_DEFAULT_CHECK")
            delay=$(uci_get "$id" "connect_delay" "")
            egress=$(migration_ensure_egress "$network" "1" "$check_cmd" "$delay" "$egress_sections") || return 1
            migration_create_member "$group" "$egress" "$priority" || return 1
            priority_members=$((priority_members + 1))
        done < "$wan_sections"
        if [ "$priority_members" -gt 0 ]; then
            default_group="$group"
        else
            uci -q delete "${CONFIG_NAME}.${group}" || return 1
        fi
    fi

    while IFS= read -r id; do
        [ -n "$id" ] || continue
        source_type=$(uci_get "$id" "type" "")
        case "$source_type" in inline|local|remote) ;; *) return 1 ;; esac
        uci -q set "${CONFIG_NAME}.${id}.source_type=$source_type" || return 1
        uci -q set "${CONFIG_NAME}.${id}.content_type=ip" || return 1
        uci -q set "${CONFIG_NAME}.${id}.fallback_default=1" || return 1
        network=$(uci_get_list "$id" "wan" | sed -n '1p')
        if [ -n "$network" ]; then
            validate_safe_name "$network" || return 1
            egress=$(migration_ensure_egress "$network" "1" "$MIGRATION_DEFAULT_CHECK" "" "$egress_sections") || return 1
            group="group_$(migration_id "$network")"
            if ! migration_section_exists "$group"; then
                migration_create_group "$group" "$network" "$next_routing_id" || return 1
                next_routing_id=$((next_routing_id + 1))
                migration_create_member "$group" "$egress" "100" || return 1
            fi
        elif [ -n "$default_group" ]; then
            group="$default_group"
        else
            return 1
        fi
        uci -q set "${CONFIG_NAME}.${id}.group=$group" || return 1
        [ -n "$default_group" ] || default_group="$group"
    done < "$list_sections"

    [ -n "$default_group" ] || return 1
    uci -q set "${CONFIG_NAME}.global.default_group=$default_group" || return 1
    if [ -z "$(uci_get_global "wan_reply_device" "")" ] && \
       [ -n "$(uci_get_global "wan_reply_table" "")" ]; then
        uci -q delete "${CONFIG_NAME}.global.wan_reply_table" 2>/dev/null || true
    fi

    migration_validate "$temp_dir/model-before-cleanup" || return 1

    while IFS= read -r id; do
        [ -n "$id" ] || continue
        uci -q delete "${CONFIG_NAME}.${id}.type" 2>/dev/null || true
        uci -q delete "${CONFIG_NAME}.${id}.wan" 2>/dev/null || true
    done < "$list_sections"
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        uci -q delete "${CONFIG_NAME}.${id}" || return 1
    done < "$wan_sections"

    for id in mark rt_table mark_rule_priority reply_rule_priority wan_reply_zone wan_reply_ip \
        wan_reply_rule_priority set_name incoming_interface \
        wan_health_enabled wan_health_interval wan_connect_delay; do
        uci -q delete "${CONFIG_NAME}.global.${id}" 2>/dev/null || true
    done
    uci -q set "${CONFIG_NAME}.global.schema_version=2" || return 1
    migration_validate "$temp_dir/model-final" || return 1
}

migrate_config() {
    local version
    local temp_dir
    local backup
    local migration_ok=0

    version=$(uci_get_global "schema_version" "")
    temp_dir=$(mktemp -d) || return 1
    backup="$temp_dir/egress-manager.uci"
    if ! uci -q export "$CONFIG_NAME" > "$backup"; then
        rm -rf "$temp_dir"
        return 1
    fi

    if [ "$version" = "2" ]; then
        migration_repair_v2 "$temp_dir" && migration_ok=1
    else
        migration_stage_v2 "$temp_dir" && migration_ok=1
    fi
    if [ "$migration_ok" -eq 1 ] && uci -q commit "$CONFIG_NAME"; then
        rm -rf "$temp_dir"
        return 0
    fi

    uci -q import "$CONFIG_NAME" < "$backup" >/dev/null 2>&1 || true
    uci -q commit "$CONFIG_NAME" >/dev/null 2>&1 || true
    rm -rf "$temp_dir"
    return 1
}

if [ "${0##*/}" = "migrate.sh" ]; then
    migrate_config
fi
