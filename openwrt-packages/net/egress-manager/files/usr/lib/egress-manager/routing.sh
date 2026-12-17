#!/bin/sh
# SPDX-License-Identifier: MIT
# Immutable routing profiles: nftables is the only traffic-selection switch.

# Collect L3 devices of enabled configured Egresses (excluding ingress
# interfaces) along with their online/offline state from egresses.json so a
# Group's routing table drops offline-egress and foreign broad public routes
# while keeping /32 host routes and private/VPN subnets on online devices.
routing_collect_egress_devices() {
    local egress_state_file="${EGRESS_STATE_FILE:-${EGRESS_MANAGER_EGRESS_STATE_FILE:-/var/run/egress-manager/egresses.json}}"
    local sysfs_net_dir="${SYSFS_NET_DIR:-${EGRESS_MANAGER_SYSFS_NET_DIR:-/sys/class/net}}"
    local raw_devices="$WORK_DIR/egress-devices.raw"
    local online_devices="$WORK_DIR/online-egress-devices"
    local offline_devices="$WORK_DIR/offline-egress-devices"
    local ingress_filter="$WORK_DIR/ingress-filter"
    local egress_id
    local network
    local _delay
    local enabled
    local _rest
    local egress_status
    local dev
    local proto
    local status

    : > "$raw_devices"
    : > "$online_devices"
    : > "$offline_devices"
    : > "$ingress_filter"
    if [ -n "${MODEL_DIR:-}" ] && [ -f "$MODEL_DIR/ingress_interfaces" ]; then
        cp "$MODEL_DIR/ingress_interfaces" "$ingress_filter"
    fi
    if [ -n "${MODEL_DIR:-}" ] && [ -f "$MODEL_DIR/egresses" ]; then
        while IFS='|' read -r egress_id network _delay enabled _rest; do
            [ "$enabled" = "1" ] || continue
            dev=""
            egress_status=""
            if [ -f "$egress_state_file" ] && validate_safe_name "$egress_id"; then
                if command -v jsonfilter >/dev/null 2>&1; then
                    egress_status=$(jsonfilter -i "$egress_state_file" -e "@.egresses[\"$egress_id\"].status" 2>/dev/null || true)
                    dev=$(jsonfilter -i "$egress_state_file" -e "@.egresses[\"$egress_id\"].device" 2>/dev/null || true)
                elif command -v jq >/dev/null 2>&1; then
                    egress_status=$(jq -r --arg id "$egress_id" '.egresses[$id].status // empty' "$egress_state_file" 2>/dev/null || true)
                    dev=$(jq -r --arg id "$egress_id" '.egresses[$id].device // empty' "$egress_state_file" 2>/dev/null || true)
                fi
                [ "$egress_status" != "null" ] || egress_status=""
                [ "$dev" != "null" ] || dev=""
            fi
            if [ -z "$dev" ] && validate_safe_name "$network"; then
                status=$(ubus -S call "network.interface.$network" status 2>/dev/null || true)
                if [ -n "$status" ]; then
                    if command -v jsonfilter >/dev/null 2>&1; then
                        dev=$(printf '%s' "$status" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
                        [ -n "$dev" ] || dev=$(printf '%s' "$status" | jsonfilter -e '@.device' 2>/dev/null || true)
                    elif command -v jq >/dev/null 2>&1; then
                        dev=$(printf '%s' "$status" | jq -r '.l3_device // .device // empty' 2>/dev/null || true)
                    else
                        dev=$(printf '%s' "$status" | sed -n 's/.*"l3_device"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
                        [ -n "$dev" ] || dev=$(printf '%s' "$status" | sed -n 's/.*"device"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
                    fi
                fi
                if [ -z "$dev" ]; then
                    dev=$(uci -q get "network.${network}.device" 2>/dev/null || true)
                    [ -n "$dev" ] || dev=$(uci -q get "network.${network}.ifname" 2>/dev/null || true)
                    if [ -z "$dev" ]; then
                        proto=$(uci -q get "network.${network}.proto" 2>/dev/null || true)
                        case "$proto" in
                            wireguard|amneziawg)
                                dev="$network"
                                ;;
                            *)
                                [ -e "$sysfs_net_dir/$network" ] && dev="$network"
                                ;;
                        esac
                    fi
                fi
            fi
            if [ -n "$dev" ] && validate_safe_name "$dev"; then
                printf '%s\n' "$dev" >> "$raw_devices"
                case "$egress_status" in
                    online) printf '%s\n' "$dev" >> "$online_devices" ;;
                    offline) printf '%s\n' "$dev" >> "$offline_devices" ;;
                esac
            fi
        done < "$MODEL_DIR/egresses"
    elif [ -f "$egress_state_file" ]; then
        : > "$WORK_DIR/egress-state-devices"
        if command -v jsonfilter >/dev/null 2>&1; then
            jsonfilter -i "$egress_state_file" -e '@.egresses.*.device' \
                > "$WORK_DIR/egress-state-devices" 2>/dev/null || true
            jsonfilter -i "$egress_state_file" -e '@.egresses[@.status="online"].device' \
                >> "$online_devices" 2>/dev/null || true
            jsonfilter -i "$egress_state_file" -e '@.egresses[@.status="offline"].device' \
                >> "$offline_devices" 2>/dev/null || true
        elif command -v jq >/dev/null 2>&1; then
            jq -r '.egresses[]?.device // empty' "$egress_state_file" \
                > "$WORK_DIR/egress-state-devices" 2>/dev/null || true
            jq -r '.egresses[]? | select(.status == "online") | .device // empty' "$egress_state_file" \
                >> "$online_devices" 2>/dev/null || true
            jq -r '.egresses[]? | select(.status == "offline") | .device // empty' "$egress_state_file" \
                >> "$offline_devices" 2>/dev/null || true
        fi
        while IFS= read -r dev; do
            if [ -n "$dev" ] && validate_safe_name "$dev"; then
                printf '%s\n' "$dev" >> "$raw_devices"
            fi
        done < "$WORK_DIR/egress-state-devices"
    fi
    if [ -f "$WORK_DIR/routes" ]; then
        awk -F '|' '$4 != "" { print $4 }' "$WORK_DIR/routes" >> "$raw_devices"
        awk -F '|' '$2 == "online" && $4 != "" { print $4 }' \
            "$WORK_DIR/routes" >> "$online_devices"
    fi
    awk '
        FILENAME == ARGV[1] { if ($0 != "") ingress[$0] = 1; next }
        FILENAME == ARGV[2] { if ($0 != "") online[$0] = 1; next }
        FILENAME == ARGV[3] { if ($0 != "") offline[$0] = 1; next }
        $0 != "" && !($0 in ingress) && !seen[$0]++ {
            state = (($0 in offline) && !($0 in online)) ? "offline" : "online"
            print $0 "|" state
        }
    ' "$ingress_filter" "$online_devices" "$offline_devices" "$raw_devices" | \
        sort > "$WORK_DIR/egress-devices"
    rm -f "$raw_devices" "$online_devices" "$offline_devices" "$ingress_filter"
}

# Filter normalized main routes for one target Egress device: keep local, LAN,
# ingress, and target-device routes. For another enabled Egress device, drop
# every route when that Egress is offline, and when online keep /32 host routes
# (ISP DNS, static WAN endpoints) and RFC1918/CGNAT/link-local subnets (e.g.
# corporate split-tunnel VPNs) while dropping broad public non-/32 routes.
routing_filter_routes_for_device() {
    local target_device="$1"

    if [ ! -s "$WORK_DIR/egress-devices" ]; then
        cat "$WORK_DIR/specific-routes"
        return 0
    fi
    awk -v target="$target_device" '
        function is_host_or_private(dest,    parts, oct, mask, o1, o2) {
            if (dest ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/)
                return 1
            if (split(dest, parts, "/") != 2)
                return 0
            if (parts[2] !~ /^[0-9]+$/)
                return 0
            mask = parts[2] + 0
            if (mask == 32)
                return 1
            if (split(parts[1], oct, ".") != 4)
                return 0
            o1 = oct[1] + 0
            o2 = oct[2] + 0
            if (o1 == 10 && mask >= 8)
                return 1
            if (o1 == 172 && o2 >= 16 && o2 <= 31 && mask >= 12)
                return 1
            if (o1 == 192 && o2 == 168 && mask >= 16)
                return 1
            if (o1 == 100 && o2 >= 64 && o2 <= 127 && mask >= 10)
                return 1
            if (o1 == 169 && o2 == 254 && mask >= 16)
                return 1
            return 0
        }
        NR == FNR {
            n = split($0, row, "|")
            dev = row[1]
            state = (n >= 2 ? row[2] : "online")
            if (dev != "" && dev != target) {
                other_egress[dev] = 1
                if (state == "offline")
                    offline_egress[dev] = 1
            }
            next
        }
        {
            drop = 0
            for (i = 1; i < NF; i++) {
                if ($i == "dev") {
                    rdev = $(i + 1)
                    if (rdev in other_egress) {
                        if ((rdev in offline_egress) || !is_host_or_private($1)) {
                            drop = 1
                            break
                        }
                    }
                }
            }
            if (!drop) print
        }
    ' "$WORK_DIR/egress-devices" "$WORK_DIR/specific-routes"
}

# Strict rp_filter=1 drops asymmetric policy-routed replies on secondary Egress
# devices. Warn and relax per-device rp_filter to 2 (loose) when safe.
routing_check_rp_filter() {
    local device="$1"
    local conf_dir="${EGRESS_MANAGER_PROC_IPV4_CONF_DIR:-/proc/sys/net/ipv4/conf}"
    local dev_file="$conf_dir/$device/rp_filter"
    local all_file="$conf_dir/all/rp_filter"
    local dev_val=""
    local all_val=""

    validate_safe_name "$device" || return 0
    [ -r "$dev_file" ] || return 0
    dev_val=$(cat "$dev_file" 2>/dev/null) || return 0
    [ "$dev_val" = "1" ] || return 0
    [ -r "$all_file" ] && all_val=$(cat "$all_file" 2>/dev/null || true)
    if [ "$all_val" = "1" ]; then
        log_msg warn "routing: strict rp_filter=1 on $device and all/rp_filter=1 may drop policy-routed replies"
        return 0
    fi
    if [ -w "$dev_file" ] && printf '2\n' > "$dev_file" 2>/dev/null; then
        log_msg warn "routing: relaxed strict rp_filter=1 to 2 (loose) on $device for policy routing"
    else
        log_msg warn "routing: strict rp_filter=1 on $device may drop policy-routed replies"
    fi
}

routing_init() {
    local mask_info

    ROUTING_BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)
    ROUTING_MASK=$(parse_uint "$(uci_get_global mark_mask 0x1fff0000)") || return 1
    mask_info=$(egm_parse_mark_mask "$ROUTING_MASK") || return 1
    # shellcheck disable=SC2034 # ROUTING_KEEP is consumed by apply.sh.
    IFS='|' read -r ROUTING_KEEP ROUTING_STEP ROUTING_WIDTH <<EOF
$mask_info
EOF
    if ! egm_mark_fits_mask "$MARK_BASE" "$ROUTING_STEP" "$ROUTING_WIDTH"; then
        log_msg err "mark_base must be nonzero and fit inside mark_mask"
        return 1
    fi
    : > "$WORK_DIR/profiles"
    : > "$WORK_DIR/new-profiles"
    : > "$WORK_DIR/repair-profiles"
    if [ "$(json_file_get "$STATE_FILE" enabled)" = true ] && \
       [ "$(json_file_get "$STATE_FILE" routing_boot)" = "$ROUTING_BOOT" ]; then
        if command -v jsonfilter >/dev/null 2>&1; then
            jsonfilter -i "$STATE_FILE" -e '@.routing_profiles[*]' > "$WORK_DIR/profiles" 2>/dev/null || true
        else
            jq -r '.routing_profiles[]? // empty' "$STATE_FILE" > "$WORK_DIR/profiles" || return 1
        fi
    fi
    if [ -s "$WORK_DIR/profiles" ] && [ "$(json_file_get "$STATE_FILE" mark_mask)" != "$ROUTING_MASK" ]; then
        log_msg err "stop Egress Manager before changing mark_mask"
        return 1
    fi
    normalize_main_routes "$IP_BIN" > "$WORK_DIR/specific-routes" || return 1
    routing_collect_egress_devices
}

routing_profile() {
    local kind="$1" status="$2" device="$3" gateway="$4"
    local profile="$WORK_DIR/route-profile" signature row _kind _sig slot mark table priority
    : > "$profile"
    if [ "$status" = online ] || [ "$status" = degraded ]; then
        routing_filter_routes_for_device "$device" > "$profile"
        if [ -n "$gateway" ]; then
            is_valid_cidr "$gateway/32" || return 1
            # A host route makes off-subnet DHCP gateways explicit in this table.
            printf '%s/32 dev %s scope link\n' "$gateway" "$device" >> "$profile"
            printf 'default via %s dev %s\n' "$gateway" "$device" >> "$profile"
        elif "$IP_BIN" -o link show dev "$device" | grep -q 'POINTOPOINT'; then
            printf 'default dev %s\n' "$device" >> "$profile"
        else
            log_msg err "no gateway for $device; refusing an on-link Internet default"
            return 1
        fi
    else
        printf 'unreachable default\n' > "$profile"
    fi
    signature=$( { printf '%s\n' "$kind"; cat "$profile"; } | sha256sum | awk '{print $1}')
    row=$(awk -F '|' -v key="$signature" '$2 == key {print; exit}' "$WORK_DIR/profiles")
    if [ -n "$row" ]; then
        IFS='|' read -r _kind _sig mark table priority <<EOF
$row
EOF
        if ! profile_kernel_intact "$mark" "$ROUTING_MASK" "$table" "$priority" "$IP_BIN"; then
            cp "$profile" "$WORK_DIR/profile-$table" || return 1
            if ! awk -F '|' -v t="$table" '$4 == t { found=1 } END { exit(found ? 0 : 1) }' \
                "$WORK_DIR/repair-profiles"; then
                printf '%s\n' "$row" >> "$WORK_DIR/repair-profiles"
            fi
        fi
        printf '%s\n' "$row"
        return 0
    fi
    # Take the lowest free slot: apply.sh reclaims unselected profiles once
    # conntrack no longer references them, so slots must be reused or the
    # range runs out after enough route changes. Exhaustion still fails safely.
    local occupied rules
    rules=$("$IP_BIN" -4 rule show)
    slot=0
    while :; do
        mark=$(egm_safe_add "$MARK_BASE" "$slot" "$ROUTING_STEP" 4294967295 2>/dev/null) || mark=""
        table=$(egm_safe_add "$TABLE_BASE" "$slot" 1 2147483647 2>/dev/null) || table=""
        priority=$(egm_safe_add "$PRIORITY_BASE" "$slot" 1 32765 2>/dev/null) || priority=""
        if [ -z "$mark" ] || ! egm_mark_fits_mask "$mark" "$ROUTING_STEP" "$ROUTING_WIDTH" || \
            [ -z "$table" ] || [ -z "$priority" ]; then
            log_msg err "routing profile range exhausted or invalid; stop service before reallocating"
            return 1
        fi
        # Never allocate Linux reserved routing tables (default, main, local).
        case "$table" in
            253|254|255)
                slot=$((slot + 1))
                continue
                ;;
        esac
        # Kept and freshly allocated profiles are not necessarily installed yet.
        if [ "$table" = "${WAN_REPLY_TABLE:-}" ] || \
           awk -F '|' -v m="$mark" -v t="$table" '$3 == m || $4 == t { found=1 } END { exit(found ? 0 : 1) }' \
               "$WORK_DIR/profiles"; then
            slot=$((slot + 1))
            continue
        fi
        # Never repurpose an occupied table or priority, including legacy state.
        occupied=$("$IP_BIN" -4 route show table "$table" 2>/dev/null)
        if [ -z "$occupied" ] && ! printf '%s\n' "$rules" | awk -v p="$priority:" -v t="$table" \
            '$1==p {found=1} {for(i=1;i<NF;i++) if(($i=="lookup" || $i=="table") && $(i+1)==t) found=1} END {exit(found?0:1)}'; then
            break
        fi
        slot=$((slot + 1))
    done
    printf '%s|%s|%s|%s|%s\n' "$kind" "$signature" "$mark" "$table" "$priority" >> "$WORK_DIR/profiles"
    printf '%s|%s|%s|%s|%s\n' "$kind" "$signature" "$mark" "$table" "$priority" >> "$WORK_DIR/new-profiles"
    cp "$profile" "$WORK_DIR/profile-$table" || return 1
    printf '%s|%s|%s|%s|%s\n' "$kind" "$signature" "$mark" "$table" "$priority"
}

routing_stage() {
    local kind signature mark table priority route dev
    while IFS='|' read -r kind signature mark table priority; do
        [ -n "$table" ] || continue
        while IFS= read -r route; do
            [ -n "$route" ] || continue
            # Kernel-generated route tokens, never shell-evaluated.
            # shellcheck disable=SC2086
            "$IP_BIN" -4 route replace $route table "$table" || return 1
        done < "$WORK_DIR/profile-$table"
        "$IP_BIN" -4 rule add priority "$priority" fwmark "$mark/$ROUTING_MASK" table "$table" || return 1
    done < "$WORK_DIR/new-profiles"
    while IFS='|' read -r kind signature mark table priority; do
        [ -n "$table" ] || continue
        log_msg warn "routing: repairing missing kernel state for profile table $table (priority $priority)"
        while IFS= read -r route; do
            [ -n "$route" ] || continue
            # Kernel-generated route tokens, never shell-evaluated.
            # shellcheck disable=SC2086
            "$IP_BIN" -4 route replace $route table "$table" || return 1
        done < "$WORK_DIR/profile-$table"
        if ! profile_rule_present "$mark" "$ROUTING_MASK" "$table" "$priority" "$IP_BIN"; then
            "$IP_BIN" -4 rule add priority "$priority" fwmark "$mark/$ROUTING_MASK" table "$table" || return 1
        fi
    done < "$WORK_DIR/repair-profiles"
    if [ -f "$WORK_DIR/routes" ]; then
        awk -F '|' '$1 != "__block" && ($2 == "online" || $2 == "degraded") && $4 != "" && !seen[$4]++ { print $4 }' \
            "$WORK_DIR/routes" > "$WORK_DIR/active-devices"
        while IFS= read -r dev; do
            routing_check_rp_filter "$dev"
        done < "$WORK_DIR/active-devices"
    fi
}

routing_unstage() {
    local kind signature mark table priority
    while IFS='|' read -r kind signature mark table priority; do
        [ -n "$table" ] || continue
        "$IP_BIN" -4 rule del priority "$priority" fwmark "$mark/$ROUTING_MASK" table "$table" >/dev/null 2>&1 || true
        "$IP_BIN" -4 route flush table "$table" >/dev/null 2>&1 || true
    done < "$WORK_DIR/new-profiles"
}
