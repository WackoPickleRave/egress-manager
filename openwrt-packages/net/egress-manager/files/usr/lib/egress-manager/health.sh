#!/bin/sh
# SPDX-License-Identifier: MIT
# health.sh - Evaluate Egress health once and select every enabled Group.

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

HEALTH_LOCK_FILE="${EGRESS_MANAGER_HEALTH_LOCK_FILE:-/var/lock/egress-manager.health}"
EGRESS_STATE_FILE="${EGRESS_MANAGER_EGRESS_STATE_FILE:-/var/run/egress-manager/egresses.json}"
GROUP_STATE_FILE="${EGRESS_MANAGER_GROUP_STATE_FILE:-/var/run/egress-manager/groups.json}"
STATE_FILE="${STATE_FILE:-${EGRESS_MANAGER_STATE_FILE:-/var/run/egress-manager/state.json}}"
APPLY_SH="${EGRESS_MANAGER_APPLY_SH:-/usr/lib/egress-manager/apply.sh}"
CLEANUP_SH="${EGRESS_MANAGER_CLEANUP_SH:-/usr/lib/egress-manager/cleanup.sh}"
FORCED_DIR="${EGRESS_MANAGER_FORCED_DIR:-/var/run/egress-manager/forced}"
NFT_BIN="${EGRESS_MANAGER_NFT_BIN:-nft}"
IP_BIN="${EGRESS_MANAGER_IP_BIN:-ip}"
WG_BIN="${EGRESS_MANAGER_WG_BIN:-wg}"
HEALTH_DEFAULT_CHECK='ping -I {device} -c 1 -W 2 {gateway}'
HEALTH_CHECK_TIMEOUT="${EGRESS_MANAGER_CHECK_TIMEOUT:-15}"
# Tunnels have no next hop; a probe bound to the device still leaves through it.
HEALTH_P2P_TARGET="${EGRESS_MANAGER_P2P_TARGET:-8.8.8.8}"
HEALTH_MODE="once"
HEALTH_DAEMON_STOP=0
HEALTH_DAEMON_SLEEP_PID=""

health_resolve_probe_target() {
    local target

    if [ -n "${EGRESS_MANAGER_P2P_TARGET:-}" ]; then
        target="$EGRESS_MANAGER_P2P_TARGET"
    else
        target=$(uci_get_global "probe_target" "8.8.8.8")
    fi
    if validate_safe_name "$target"; then
        printf '%s' "$target"
    else
        printf '%s' "8.8.8.8"
    fi
}

health_resolve_threshold() {
    local env_val="$1"
    local uci_key="$2"
    local default_val="$3"
    local raw=""
    local val

    if [ -n "$env_val" ]; then
        raw="$env_val"
    else
        raw=$(uci_get_global "$uci_key" "")
    fi
    [ -n "$raw" ] || raw="$default_val"
    val=$(parse_uint "$raw" 2>/dev/null) || val="$default_val"
    [ "$val" -gt 0 ] || val="$default_val"
    printf '%s' "$val"
}

# Run a Check Command, killing it when it exceeds HEALTH_CHECK_TIMEOUT so a
# hung probe cannot stall the daemon while it holds the health lock.
health_run_check() {
    local command="$1"
    local pid
    local watchdog
    local rc

    if command -v timeout >/dev/null 2>&1; then
        timeout "$HEALTH_CHECK_TIMEOUT" sh -c "$command" >/dev/null 2>&1
        return
    fi
    sh -c "$command" >/dev/null 2>&1 &
    pid=$!
    (
        sleep "$HEALTH_CHECK_TIMEOUT" &
        sleep_pid=$!
        trap 'kill "$sleep_pid" 2>/dev/null; exit 0' TERM INT
        wait "$sleep_pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
    ) >/dev/null 2>&1 &
    watchdog=$!
    wait "$pid"
    rc=$?
    kill "$watchdog" 2>/dev/null || true
    wait "$watchdog" 2>/dev/null || true
    return "$rc"
}

health_expand_command() {
    local command="$1"
    local network="$2"
    local device="$3"
    local gateway="$4"
    local target="${5:-$HEALTH_P2P_TARGET}"

    printf '%s' "$command" | sed \
        -e "s/{network}/$network/g" \
        -e "s/{device}/$device/g" \
        -e "s/{gateway}/$gateway/g" \
        -e "s/{target}/$target/g"
}

health_state_field() {
    local state_file="$1"
    local egress="$2"
    local field="$3"

    awk -F '|' -v id="$egress" -v wanted="$field" \
        '$1 == id { print $wanted; exit }' "$state_file"
}

health_group_field() {
    local state_file="$1"
    local group="$2"
    local field="$3"
    local value=""

    validate_safe_name "$group" || return 1
    validate_safe_name "$field" || return 1
    [ -f "$state_file" ] || return 1
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$state_file" -e "@.groups[\"$group\"].$field" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg group "$group" --arg field "$field" \
            '.groups[$group][$field] // empty' "$state_file" 2>/dev/null)
    else
        return 1
    fi
    [ "$value" != "null" ] && printf '%s' "$value"
}

health_prev_egress_field() {
    local egress="$1"
    local field="$2"
    local value=""

    validate_safe_name "$egress" || return 1
    validate_safe_name "$field" || return 1
    [ -f "$EGRESS_STATE_FILE" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$EGRESS_STATE_FILE" -e "@.egresses[\"$egress\"].$field" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg egress "$egress" --arg field "$field" \
            '.egresses[$egress][$field] // empty' \
            "$EGRESS_STATE_FILE" 2>/dev/null)
    fi
    [ "$value" != "null" ] && printf '%s' "$value"
}

health_relax_rp_filter() {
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
    [ "$all_val" != "1" ] || return 0
    if [ -w "$dev_file" ]; then
        printf '2\n' > "$dev_file" 2>/dev/null || true
    fi
}

health_wg_is_split_tunnel() {
    local wg_allowed="$1"

    [ -n "$wg_allowed" ] || return 1
    printf '%s\n' "$wg_allowed" | awk '
        {
            for (i = 2; i <= NF; i++) {
                if ($i == "0.0.0.0/0") full = 1
                else if ($i == "0.0.0.0/1") low = 1
                else if ($i == "128.0.0.0/1") high = 1
            }
        }
        END { exit((full || (low && high)) ? 1 : 0) }
    '
}

health_wg_split_target() {
    local device="$1"
    local wg_allowed="$2"
    local peer_ip=""
    local local_ip=""
    local target=""

    peer_ip=$("$IP_BIN" -4 -o addr show dev "$device" 2>/dev/null | \
        awk '$3 == "inet" && $5 == "peer" { split($6, p, "/"); print p[1]; exit }')
    if [ -n "$peer_ip" ] && is_valid_cidr "$peer_ip/32"; then
        printf '%s' "$peer_ip"
        return 0
    fi
    local_ip=$("$IP_BIN" -4 -o addr show dev "$device" 2>/dev/null | \
        awk '$3 == "inet" { split($4, a, "/"); print a[1]; exit }')
    target=$(printf '%s\n' "$wg_allowed" | awk -v local_ip="$local_ip" '
        function parse_cidr(tok,    parts, oct, mask, ip_int, two_pow, net, host, o1, o2, o3, o4, k) {
            if (split(tok, parts, "/") != 2) return ""
            if (parts[2] !~ /^[0-9]+$/) return ""
            mask = parts[2] + 0
            if (mask < 1 || mask > 32) return ""
            if (split(parts[1], oct, ".") != 4) return ""
            for (k = 1; k <= 4; k++)
                if (oct[k] !~ /^[0-9]+$/ || (oct[k] + 0) > 255) return ""
            if (mask == 32) return parts[1]
            ip_int = (((oct[1] + 0) * 256 + (oct[2] + 0)) * 256 + (oct[3] + 0)) * 256 + (oct[4] + 0)
            two_pow = 1
            for (k = mask; k < 32; k++) two_pow *= 2
            net = int(ip_int / two_pow) * two_pow
            host = (mask <= 30) ? net + 1 : net
            o4 = host % 256; host = int(host / 256)
            o3 = host % 256; host = int(host / 256)
            o2 = host % 256; o1 = int(host / 256)
            return o1 "." o2 "." o3 "." o4
        }
        {
            for (i = 2; i <= NF; i++) {
                tok = $i
                if (tok ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/32$/) {
                    cand = parse_cidr(tok)
                    if (cand != "" && cand != local_ip && host32 == "")
                        host32 = cand
                } else if (tok ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) {
                    cand = parse_cidr(tok)
                    if (cand != "" && cand != local_ip && subhost == "")
                        subhost = cand
                }
            }
        }
        END {
            if (host32 != "") print host32
            else if (subhost != "") print subhost
        }
    ')
    if [ -n "$target" ] && is_valid_cidr "$target/32"; then
        printf '%s' "$target"
        return 0
    fi
    return 1
}

health_wg_handshake_fresh() {
    local device="$1"
    local now
    local hs_out

    command -v "$WG_BIN" >/dev/null 2>&1 || return 1
    hs_out=$("$WG_BIN" show "$device" latest-handshakes 2>/dev/null || true)
    [ -n "$hs_out" ] || return 1
    now=$(date '+%s' 2>/dev/null) || return 1
    case "$now" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$hs_out" | awk -v now="$now" '
        $2 ~ /^[0-9]+$/ && ($2 + 0) > 0 && (now - ($2 + 0)) <= 240 { found = 1 }
        END { exit(found ? 0 : 1) }
    '
}

health_check_egress() {
    local egress="$1"
    local network="$2"
    local check_cmd="$3"
    local delay="$4"
    local externally_managed="$5"
    local slot_hint="${6:-0}"
    local prev_status="${7:-}"
    local assigned="${8:-1}"
    local prev_fail_count="${9:-0}"
    local prev_ok_count="${10:-0}"
    local fail_threshold="${11:-1}"
    local probe_target="${12:-$HEALTH_P2P_TARGET}"
    local has_egress_probe_target="${13:-0}"
    local device=""
    local gateway=""
    local expanded=""
    local error=""
    local status="offline"
    local probe_gateway=""
    local link_info=""
    local wg_allowed=""
    local wg_split=0
    local wg_target=""
    local probe_failed=0
    local fail_count=0
    local ok_count=0

    case "$prev_fail_count" in ''|*[!0-9]*) prev_fail_count=0 ;; esac
    case "$prev_ok_count" in ''|*[!0-9]*) prev_ok_count=0 ;; esac
    case "$fail_threshold" in ''|*[!0-9]*) fail_threshold=1 ;; esac
    [ "$fail_threshold" -gt 0 ] || fail_threshold=1

    device=$(resolve_network_device "$network" 2>/dev/null) || device=""
    if [ -z "$device" ]; then
        if [ "$externally_managed" = "1" ]; then
            error="device unavailable; interface is externally managed"
        elif [ "$assigned" != "1" ]; then
            error="device unavailable; egress is unassigned"
        elif ! ifup "$network" >/dev/null 2>&1; then
            error="ifup failed"
        else
            [ "$delay" = "0" ] || sleep "$delay"
            device=$(resolve_network_device "$network" 2>/dev/null) || device=""
        fi
    fi

    if [ -z "$error" ]; then
        if [ -z "$device" ]; then
            error="device unavailable"
        else
            link_info=$("$IP_BIN" -o link show dev "$device" 2>/dev/null || true)
            if [ -n "$link_info" ]; then
                case "$link_info" in
                    *NO-CARRIER*|*'state DOWN'*)
                        error="link is down"
                        ;;
                esac
            fi
        fi
    fi

    if [ -z "$error" ]; then
        health_relax_rp_filter "$device"
        gateway=$(detect_wan_gw "$device" "$network")
        if [ -n "$gateway" ] && ! is_valid_cidr "$gateway/32"; then
            gateway=""
        fi
        probe_gateway="$gateway"
        case "$check_cmd" in
            *'{gateway}'*)
                if [ -z "$gateway" ] && \
                   printf '%s\n' "$link_info" | grep -q 'POINTOPOINT'; then
                    if [ "$has_egress_probe_target" != "1" ] && \
                       command -v "$WG_BIN" >/dev/null 2>&1; then
                        wg_allowed=$("$WG_BIN" show "$device" allowed-ips 2>/dev/null || true)
                        if health_wg_is_split_tunnel "$wg_allowed"; then
                            wg_split=1
                            wg_target=$(health_wg_split_target "$device" "$wg_allowed" 2>/dev/null || true)
                            probe_gateway="$wg_target"
                        fi
                    fi
                    if [ "$wg_split" != "1" ]; then
                        # run_via_device stages an ephemeral default route out $device,
                        # so full-tunnel P2P links probe the external target directly.
                        probe_gateway="$probe_target"
                    fi
                elif [ -z "$gateway" ]; then
                    error="gateway unavailable"
                fi
                ;;
        esac
        if [ -z "$error" ]; then
            if [ "$wg_split" = "1" ] && [ -z "$probe_gateway" ]; then
                if health_wg_handshake_fresh "$device"; then
                    status="online"
                else
                    probe_failed=1
                    error="no recent wireguard handshake"
                fi
            else
                expanded=$(health_expand_command "$check_cmd" "$network" "$device" \
                    "$probe_gateway" "$probe_target")
                if run_via_device "$device" "$gateway" "$link_info" "$((slot_hint * 10))" \
                    health_run_check "$expanded"; then
                    status="online"
                elif [ "$wg_split" = "1" ] && health_wg_handshake_fresh "$device"; then
                    status="online"
                elif [ "$prev_status" = "online" ]; then
                    # Anti-flap: verify with spaced retries (1s, 2s) before counting
                    # a previously online Egress as failed for this cycle.
                    if { sleep 1; run_via_device "$device" "$gateway" "$link_info" \
                           "$((slot_hint * 10))" health_run_check "$expanded"; } || \
                       { sleep 2; run_via_device "$device" "$gateway" "$link_info" \
                           "$((slot_hint * 10))" health_run_check "$expanded"; }; then
                        status="online"
                    elif [ "$wg_split" = "1" ] && health_wg_handshake_fresh "$device"; then
                        status="online"
                    else
                        probe_failed=1
                        error="check command failed"
                    fi
                else
                    probe_failed=1
                    error="check command failed"
                fi
            fi
        fi
    fi

    if [ "$status" = "online" ]; then
        fail_count=0
        ok_count=$((prev_ok_count + 1))
    else
        ok_count=0
        fail_count=$((prev_fail_count + 1))
        if [ "$probe_failed" = "1" ] && [ "$prev_status" = "online" ] && \
           [ "$fail_count" -lt "$fail_threshold" ]; then
            status="online"
            error="check command failed ($fail_count/$fail_threshold)"
        fi
    fi

    printf '%s|%s|%s|%s|%s|%s|%s|%s|\n' \
        "$egress" "$network" "$device" "$status" "$error" "$gateway" \
        "$fail_count" "$ok_count"
}

health_build_egress_state() {
    local model_dir="$1"
    local output_file="$2"
    local results_dir="${output_file}.parts"
    local assigned_file="$results_dir/assigned"
    local idx=0
    local i=1
    local egress
    local network
    local check_cmd
    local delay
    local enabled
    local externally_managed
    local prev_status
    local prev_fail_count
    local prev_ok_count
    local assigned
    local default_fail_threshold=1
    local fail_threshold
    local probe_target
    local egress_probe_target
    local effective_probe_target
    local has_egress_probe_target
    local list_id
    local _group
    local _fallback
    local _source_type
    local _content_type
    local list_enabled
    local dl_egress

    rm -rf "$results_dir"
    mkdir -p "$results_dir" || return 1
    : > "$output_file"
    : > "$assigned_file"

    if [ -f "$model_dir/members" ]; then
        awk -F '|' '$2 != "" { print $2 }' "$model_dir/members" >> "$assigned_file"
    fi
    if [ -f "$model_dir/lists" ]; then
        while IFS='|' read -r list_id _group _fallback _source_type _content_type list_enabled; do
            [ "$list_enabled" = "1" ] || continue
            dl_egress=$(uci_get "$list_id" "download_egress" "")
            [ -n "$dl_egress" ] && printf '%s\n' "$dl_egress" >> "$assigned_file"
        done < "$model_dir/lists"
    fi

    [ "$HEALTH_MODE" != "daemon" ] || default_fail_threshold=2
    fail_threshold=$(health_resolve_threshold "${EGRESS_MANAGER_FAIL_THRESHOLD:-}" \
        "fail_threshold" "$default_fail_threshold")
    probe_target=$(health_resolve_probe_target)

    while IFS='|' read -r egress network delay enabled externally_managed check_cmd; do
        [ "$enabled" = "1" ] || continue
        [ -n "$check_cmd" ] || check_cmd="$HEALTH_DEFAULT_CHECK"
        idx=$((idx + 1))
        prev_status=$(health_prev_egress_field "$egress" "status")
        prev_fail_count=$(health_prev_egress_field "$egress" "fail_count")
        prev_ok_count=$(health_prev_egress_field "$egress" "ok_count")
        if grep -qxF "$egress" "$assigned_file" 2>/dev/null; then
            assigned=1
        else
            assigned=0
        fi
        egress_probe_target=$(uci_get "$egress" "probe_target" "")
        if [ -n "$egress_probe_target" ] && is_valid_cidr "$egress_probe_target/32"; then
            effective_probe_target="$egress_probe_target"
            has_egress_probe_target=1
        else
            effective_probe_target="$probe_target"
            has_egress_probe_target=0
        fi
        # Close lock fd 9 inside background probes so child checks never hold the health lock.
        health_check_egress "$egress" "$network" "$check_cmd" "$delay" \
            "$externally_managed" "$idx" "$prev_status" "$assigned" \
            "$prev_fail_count" "$prev_ok_count" "$fail_threshold" \
            "$effective_probe_target" "$has_egress_probe_target" \
            9>&- > "$results_dir/$idx" &
    done < "$model_dir/egresses"
    wait
    while [ "$i" -le "$idx" ]; do
        [ -f "$results_dir/$i" ] && cat "$results_dir/$i" >> "$output_file"
        i=$((i + 1))
    done
    rm -rf "$results_dir"
}

health_annotate_competing_routes() {
    local model_dir="$1"
    local egress_state="$2"
    local group_state="$3"
    local default_group
    local default_device=""
    local competing_devs
    local tmp_state
    local egress
    local network
    local device
    local status
    local error
    local gateway
    local fail_count
    local ok_count
    local warning
    local prev_warning

    default_group=$(cut -d '|' -f1 "$model_dir/global")
    default_device=$(awk -F '|' -v id="$default_group" '$1 == id { print $5; exit }' "$group_state")
    competing_devs=$("$IP_BIN" -4 route show table main 2>/dev/null | awk '
        function is_wide_prefix(dest,    parts) {
            if (split(dest, parts, "/") == 2 && parts[2] ~ /^[0-9]+$/ && (parts[2] + 0) <= 3)
                return 1
            return 0
        }
        $1 == "default" || is_wide_prefix($1) {
            dev = ""
            dead = 0
            for (i = 2; i <= NF; i++) {
                if ($i == "linkdown" || $i == "dead") dead = 1
                if ($i == "dev" && i < NF) dev = $(i + 1)
            }
            if (!dead && dev != "" && !seen[dev]++) print dev
        }
    ')
    [ -n "$competing_devs" ] || return 0

    tmp_state="${egress_state}.warn"
    : > "$tmp_state"
    while IFS='|' read -r egress network device status error gateway fail_count ok_count warning; do
        [ -n "$egress" ] || continue
        if [ -n "$device" ] && [ "$device" != "$default_device" ] && \
           printf '%s\n' "$competing_devs" | grep -qxF "$device"; then
            warning="competing default/split-default route in table main on $device"
            prev_warning=$(health_prev_egress_field "$egress" "warning")
            if [ "$prev_warning" != "$warning" ]; then
                log_msg warn "health.sh: Egress $egress ($device) has a competing default/split-default route in table main"
            fi
        fi
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
            "$egress" "$network" "$device" "$status" "$error" "$gateway" \
            "$fail_count" "$ok_count" "$warning" >> "$tmp_state"
    done < "$egress_state"
    mv -f "$tmp_state" "$egress_state"
}

health_build_group_state() {
    local model_dir="$1"
    local egress_state="$2"
    local output_file="$3"
    local order_file="$4"
    local group
    local routing_id
    local mark
    local table
    local rule_priority
    local enabled
    local egress
    local _priority
    local status
    local network
    local device
    local selected_egress
    local selected_network
    local selected_device
    local group_status
    local error
    local default_group
    local previous_egress
    local previous_network
    local previous_device
    local forced_egress
    local active_forced
    local retained=0
    local default_recover_threshold=1
    local recover_threshold
    local keep_current_online=0
    local ok_count

    default_group=$(cut -d '|' -f1 "$model_dir/global")
    [ "$HEALTH_MODE" != "daemon" ] || default_recover_threshold=2
    recover_threshold=$(health_resolve_threshold "${EGRESS_MANAGER_RECOVER_THRESHOLD:-}" \
        "recover_threshold" "$default_recover_threshold")

    : > "$output_file"
    while IFS='|' read -r group routing_id mark table rule_priority enabled; do
        [ "$enabled" = "1" ] || continue
        : > "$order_file"
        awk -F '|' -v id="$group" '$1 == id { printf "%010d|%s|%s\n", $3 + 0, $2, $0 }' "$model_dir/members" | \
            sort | cut -d '|' -f3- > "$order_file"
        # A forced Egress jumps the priority order while it is online. The pin
        # ends when that Egress fails or leaves the Group, so priority order resumes.
        forced_egress=$(cat "$FORCED_DIR/$group" 2>/dev/null)
        active_forced=""
        if [ -n "$forced_egress" ] && \
           awk -F '|' -v id="$forced_egress" '$2 == id { found=1 } END { exit(found ? 0 : 1) }' \
               "$order_file" && \
           [ "$(health_state_field "$egress_state" "$forced_egress" 4)" = "online" ]; then
            active_forced="$forced_egress"
            {
                awk -F '|' -v id="$forced_egress" '$2 == id' "$order_file"
                awk -F '|' -v id="$forced_egress" '$2 != id' "$order_file"
            } > "$order_file.forced" && mv -f "$order_file.forced" "$order_file"
        elif [ -n "$forced_egress" ]; then
            rm -f "$FORCED_DIR/$group"
        fi
        previous_egress=$(health_group_field "$GROUP_STATE_FILE" "$group" "egress")
        keep_current_online=0
        if [ -z "$active_forced" ] && [ -n "$previous_egress" ] && \
           awk -F '|' -v id="$previous_egress" '$2 == id { found=1 } END { exit(found ? 0 : 1) }' \
               "$order_file" && \
           [ "$(health_state_field "$egress_state" "$previous_egress" 4)" = "online" ]; then
            keep_current_online=1
        fi
        selected_egress=""
        selected_network=""
        selected_device=""
        retained=0
        while IFS='|' read -r _group egress _priority; do
            [ -n "$egress" ] || continue
            status=$(health_state_field "$egress_state" "$egress" 4)
            [ "$status" = "online" ] || continue
            # Failback hysteresis: require recover_threshold consecutive passing
            # checks before preempting a currently online active Egress.
            if [ "$keep_current_online" = "1" ] && [ "$egress" != "$previous_egress" ]; then
                ok_count=$(health_state_field "$egress_state" "$egress" 8)
                case "$ok_count" in ''|*[!0-9]*) ok_count=0 ;; esac
                [ "$ok_count" -ge "$recover_threshold" ] || continue
            fi
            network=$(health_state_field "$egress_state" "$egress" 2)
            device=$(health_state_field "$egress_state" "$egress" 3)
            selected_egress="$egress"
            selected_network="$network"
            selected_device="$device"
            break
        done < "$order_file"
        if [ -z "$selected_egress" ] && [ "$group" = "$default_group" ]; then
            if [ -n "$previous_egress" ] && \
               awk -F '|' -v id="$previous_egress" '$2 == id { found=1 } END { exit(found ? 0 : 1) }' \
                   "$order_file"; then
                network=$(health_state_field "$egress_state" "$previous_egress" 2)
                device=$(health_state_field "$egress_state" "$previous_egress" 3)
                previous_network=$(health_group_field "$GROUP_STATE_FILE" "$group" "network")
                previous_device=$(health_group_field "$GROUP_STATE_FILE" "$group" "device")
                [ -n "$network" ] || network="$previous_network"
                if [ -z "$device" ] && [ -n "$previous_device" ] && \
                   validate_safe_name "$previous_device" && \
                   "$IP_BIN" link show dev "$previous_device" >/dev/null 2>&1; then
                    device="$previous_device"
                fi
                if [ -n "$network" ] && [ -n "$device" ]; then
                    selected_egress="$previous_egress"
                    selected_network="$network"
                    selected_device="$device"
                    retained=1
                fi
            fi
            if [ -z "$selected_egress" ]; then
                while IFS='|' read -r _group egress _priority; do
                    [ -n "$egress" ] || continue
                    network=$(health_state_field "$egress_state" "$egress" 2)
                    device=$(health_state_field "$egress_state" "$egress" 3)
                    if [ -z "$network" ] || [ -z "$device" ]; then
                        continue
                    fi
                    selected_egress="$egress"
                    selected_network="$network"
                    selected_device="$device"
                    break
                done < "$order_file"
            fi
        fi
        if [ -n "$selected_egress" ]; then
            if [ "$(health_state_field "$egress_state" "$selected_egress" 4)" = "online" ]; then
                group_status="online"
                error=""
            else
                group_status="degraded"
                if [ "$retained" = "1" ]; then
                    error="no online egress; retaining last Egress $selected_egress"
                else
                    error="no online egress; using highest-priority Egress $selected_egress"
                fi
            fi
        else
            group_status="offline"
            error="no online egress"
        fi
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
            "$group" "$group_status" "$selected_egress" "$selected_network" \
            "$selected_device" "$routing_id" "$mark" "$table" "$rule_priority" \
            "$active_forced" "$error" \
            >> "$output_file"
    done < "$model_dir/groups"
}

health_json_egresses() {
    local state_file="$1"
    local json_file="$2"
    local first=1
    local egress
    local network
    local device
    local status
    local error
    local gateway
    local fail_count
    local ok_count
    local warning
    local checked_at

    checked_at=$(utc_now)
    printf '{"updated_at":"%s","egresses":{' \
        "$(json_escape "$checked_at")" > "$json_file"
    while IFS='|' read -r egress network device status error gateway fail_count ok_count warning; do
        [ -n "$egress" ] || continue
        case "$fail_count" in ''|*[!0-9]*) fail_count=0 ;; esac
        case "$ok_count" in ''|*[!0-9]*) ok_count=0 ;; esac
        [ "$first" = "1" ] || printf ',' >> "$json_file"
        first=0
        printf '"%s":{"status":"%s","network":"%s","device":"%s","gateway":"%s",' \
            "$(json_escape "$egress")" "$(json_escape "$status")" \
            "$(json_escape "$network")" "$(json_escape "$device")" \
            "$(json_escape "$gateway")" >> "$json_file"
        printf '"last_check":"%s","error":"%s","fail_count":%s,"ok_count":%s' \
            "$(json_escape "$checked_at")" "$(json_escape "$error")" \
            "$fail_count" "$ok_count" >> "$json_file"
        if [ -n "$warning" ]; then
            printf ',"warning":"%s"' "$(json_escape "$warning")" >> "$json_file"
        fi
        printf '}' >> "$json_file"
    done < "$state_file"
    printf '}}\n' >> "$json_file"
}

health_json_groups() {
    local state_file="$1"
    local json_file="$2"
    local wan_reply_device="${3:-}"
    local egress_state="${4:-}"
    local wan_reply_signature=""
    local first=1
    local group
    local status
    local egress
    local network
    local device
    local routing_id
    local mark
    local table
    local rule_priority
    local forced
    local error
    local route_signature=""

    printf '{"groups":{' > "$json_file"
    while IFS='|' read -r group status egress network device routing_id mark table rule_priority forced error; do
        [ -n "$group" ] || continue
        [ "$first" = "1" ] || printf ',' >> "$json_file"
        first=0
        printf '"%s":{"status":"%s","egress":"%s","network":"%s","device":"%s",' \
            "$(json_escape "$group")" "$(json_escape "$status")" \
            "$(json_escape "$egress")" "$(json_escape "$network")" \
            "$(json_escape "$device")" >> "$json_file"
        printf '"routing_id":%s,"mark":%s,"table":%s,"rule_priority":%s,"forced":"%s","error":"%s"}' \
            "$routing_id" "$mark" "$table" "$rule_priority" \
            "$(json_escape "$forced")" "$(json_escape "$error")" \
            >> "$json_file"
    done < "$state_file"
    if [ -n "$wan_reply_device" ]; then
        wan_reply_signature=$(
            {
                "$IP_BIN" -4 route show default dev "$wan_reply_device"
                "$IP_BIN" -4 -o addr show dev "$wan_reply_device" scope global
            } 2>/dev/null | sort | sha256sum | awk '{print $1}'
        )
    fi
    route_signature=$(
        {
            normalize_main_routes "$IP_BIN" 2>/dev/null || true
        } | awk -v es="$egress_state" '
            BEGIN {
                if (es != "") {
                    while ((getline line < es) > 0) {
                        n = split(line, cols, "|")
                        if (n >= 4 && cols[3] != "") {
                            if (cols[4] == "online") on[cols[3]] = 1
                            else if (cols[4] == "offline") off[cols[3]] = 1
                        }
                    }
                    close(es)
                }
            }
            {
                print
                for (i = 1; i < NF; i++) {
                    if ($i == "dev") {
                        d = $(i + 1)
                        if ((d in off) && !(d in on))
                            affected[d] = 1
                    }
                }
            }
            END {
                for (d in affected) print "offline_dev:" d
            }
        ' | sort | sha256sum | awk '{print $1}'
    )
    printf '},"route_signature":"%s","wan_reply_signature":"%s"}\n' \
        "$route_signature" "$wan_reply_signature" >> "$json_file"
}

health_replace_state() {
    local new_egresses="$1"
    local new_groups="$2"
    local state_dir
    local staged_egresses
    local staged_groups
    local backup_egresses
    local had_egresses=0

    state_dir="${EGRESS_STATE_FILE%/*}"
    [ "$state_dir" = "${GROUP_STATE_FILE%/*}" ] || return 1
    mkdir -p "$state_dir" || return 1
    [ "${EGRESS_MANAGER_HEALTH_FAIL_WRITE:-0}" != "1" ] || return 1

    staged_egresses=$(mktemp "$state_dir/.egresses.XXXXXX") || return 1
    staged_groups=$(mktemp "$state_dir/.groups.XXXXXX") || {
        rm -f "$staged_egresses"
        return 1
    }
    backup_egresses=$(mktemp "$state_dir/.egresses-backup.XXXXXX") || {
        rm -f "$staged_egresses" "$staged_groups"
        return 1
    }
    if ! cp "$new_egresses" "$staged_egresses" || ! cp "$new_groups" "$staged_groups"; then
        rm -f "$staged_egresses" "$staged_groups" "$backup_egresses"
        return 1
    fi
    if [ -f "$EGRESS_STATE_FILE" ]; then
        cp "$EGRESS_STATE_FILE" "$backup_egresses" || {
            rm -f "$staged_egresses" "$staged_groups" "$backup_egresses"
            return 1
        }
        had_egresses=1
    fi
    mv -f "$staged_egresses" "$EGRESS_STATE_FILE" || {
        rm -f "$staged_groups" "$backup_egresses"
        return 1
    }
    if [ "${EGRESS_MANAGER_HEALTH_FAIL_GROUP_WRITE:-0}" = "1" ] || \
       ! mv -f "$staged_groups" "$GROUP_STATE_FILE"; then
        log_msg err "health.sh: failed to replace Group state"
        if [ "$had_egresses" = "1" ]; then
            mv -f "$backup_egresses" "$EGRESS_STATE_FILE" || true
        else
            rm -f "$EGRESS_STATE_FILE" "$backup_egresses"
        fi
        rm -f "$staged_groups"
        return 1
    fi
    rm -f "$backup_egresses"
}

health_state_has_groups() {
    local file="$1"
    local value=""

    [ -f "$file" ] || return 1
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$file" -e '@.groups' 2>/dev/null)
        [ -n "$value" ] && [ "$value" != "null" ]
    elif command -v jq >/dev/null 2>&1; then
        jq -e 'has("groups") and .groups != null' "$file" >/dev/null 2>&1
    else
        return 1
    fi
}

health_state_active_profiles() {
    local file="$1"
    local idx=0
    local entry
    local mark
    local table
    local priority

    [ -f "$file" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        while :; do
            entry=$(jsonfilter -i "$file" -e "@.groups[$idx]" 2>/dev/null)
            if [ -z "$entry" ] || [ "$entry" = "null" ]; then break; fi
            mark=$(printf '%s' "$entry" | jsonfilter -e '@.mark' 2>/dev/null)
            table=$(printf '%s' "$entry" | jsonfilter -e '@.table' 2>/dev/null)
            priority=$(printf '%s' "$entry" | jsonfilter -e '@.rule_priority' 2>/dev/null)
            if [ -n "$mark" ] && [ "$mark" != "null" ] && \
               [ -n "$table" ] && [ "$table" != "null" ] && \
               [ -n "$priority" ] && [ "$priority" != "null" ]; then
                printf '%s|%s|%s\n' "$mark" "$table" "$priority"
            fi
            idx=$((idx + 1))
        done
        mark=$(jsonfilter -i "$file" -e '@.block.mark' 2>/dev/null)
        table=$(jsonfilter -i "$file" -e '@.block.table' 2>/dev/null)
        priority=$(jsonfilter -i "$file" -e '@.block.rule_priority' 2>/dev/null)
        if [ -n "$mark" ] && [ "$mark" != "null" ] && \
           [ -n "$table" ] && [ "$table" != "null" ] && \
           [ -n "$priority" ] && [ "$priority" != "null" ]; then
            printf '%s|%s|%s\n' "$mark" "$table" "$priority"
        fi
    elif command -v jq >/dev/null 2>&1; then
        jq -r '
            (.groups[]? | select(.mark != null and .table != null and .rule_priority != null) | "\(.mark)|\(.table)|\(.rule_priority)"),
            (if (.block | type) == "object" and .block.mark != null and .block.table != null and .block.rule_priority != null then "\(.block.mark)|\(.block.table)|\(.block.rule_priority)" else empty end)
        ' "$file" 2>/dev/null
    fi
}

health_state_list() {
    local file="$1"
    local field="$2"

    [ -f "$file" ] || return 0
    validate_safe_name "$field" || return 1
    if command -v jsonfilter >/dev/null 2>&1; then
        jsonfilter -i "$file" -e "@.${field}[*]" 2>/dev/null
    elif command -v jq >/dev/null 2>&1; then
        jq -r --arg field "$field" '.[$field][]? // empty' "$file" 2>/dev/null
    fi
}

health_source_reply_rule_present() {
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

# Detect when kernel routing or nftables state has been cleared (e.g. after a
# firewall reload, interface recreate, or manual stop) even though Group
# selections are unchanged.
health_routing_missing() {
    local state_enabled
    local nft_family
    local nft_table
    local state_mask
    local rows
    local _id
    local mark_spec
    local mark
    local mask
    local table
    local priority
    local source
    local _specific
    local reply_priority
    local _device
    local _gateway
    local _src_ip

    [ -f "$STATE_FILE" ] || return 1
    state_enabled=$(json_file_get "$STATE_FILE" "enabled")
    [ "$state_enabled" != "false" ] || return 0
    nft_family=$(json_file_get "$STATE_FILE" "nft_family")
    nft_table=$(json_file_get "$STATE_FILE" "nft_table")
    if validate_safe_name "$nft_family" && validate_safe_name "$nft_table" && \
       command -v "$NFT_BIN" >/dev/null 2>&1; then
        "$NFT_BIN" list table "$nft_family" "$nft_table" >/dev/null 2>&1 || return 0
    fi

    if command -v "$IP_BIN" >/dev/null 2>&1; then
        state_mask=$(json_file_get "$STATE_FILE" "mark_mask")
        [ -n "$state_mask" ] || state_mask=4294967295
        if health_state_has_groups "$STATE_FILE"; then
            rows=$(health_state_active_profiles "$STATE_FILE" | sort -u)
            if [ -n "$rows" ]; then
                while IFS='|' read -r mark table priority; do
                    if [ -z "$mark" ] || [ -z "$table" ] || [ -z "$priority" ]; then continue; fi
                    profile_kernel_intact "$mark" "$state_mask" "$table" "$priority" "$IP_BIN" || return 0
                done <<EOF
$rows
EOF
            fi
        else
            rows=$(health_state_list "$STATE_FILE" "owned_rows")
            if [ -n "$rows" ]; then
                while IFS='|' read -r _id mark_spec table priority; do
                    if [ -z "$mark_spec" ] || [ -z "$table" ] || [ -z "$priority" ]; then continue; fi
                    case "$mark_spec" in
                        */*)
                            mark="${mark_spec%/*}"
                            mask="${mark_spec#*/}"
                            ;;
                        *)
                            mark="$mark_spec"
                            mask="$state_mask"
                            ;;
                    esac
                    profile_kernel_intact "$mark" "$mask" "$table" "$priority" "$IP_BIN" || return 0
                done <<EOF
$rows
EOF
            fi
        fi

        rows=$(health_state_list "$STATE_FILE" "source_reply_rows")
        if [ -n "$rows" ]; then
            while IFS='|' read -r _id source table _specific reply_priority; do
                if [ -z "$source" ] || [ -z "$table" ] || [ -z "$reply_priority" ]; then continue; fi
                health_source_reply_rule_present "$source" "$table" "$reply_priority" || return 0
            done <<EOF
$rows
EOF
        fi

        rows=$(health_state_list "$STATE_FILE" "source_reply_tables")
        if [ -n "$rows" ]; then
            while IFS='|' read -r _id _device _gateway _src_ip table; do
                if [ "$_id" = "manual" ]; then
                    [ -n "$table" ] || continue
                    profile_routes_present "$table" "$IP_BIN" || return 0
                fi
            done <<EOF
$rows
EOF
        fi
    fi

    return 1
}

health_cycle() {
    local reconcile="${1:-1}"
    local work_dir
    local model_dir
    local groups_changed=1
    local wan_reply_device=""

    work_dir=$(mktemp -d) || return 1
    model_dir="$work_dir/model"
    if ! validate_model "$model_dir"; then
        rm -rf "$work_dir"
        return 1
    fi

    health_build_egress_state "$model_dir" "$work_dir/egress-state"
    health_build_group_state "$model_dir" "$work_dir/egress-state" \
        "$work_dir/group-state" "$work_dir/order"
    health_annotate_competing_routes "$model_dir" "$work_dir/egress-state" \
        "$work_dir/group-state"
    health_json_egresses "$work_dir/egress-state" "$work_dir/egresses.json"
    if [ -s "$model_dir/wan_reply" ]; then
        wan_reply_device=$(cut -d '|' -f1 "$model_dir/wan_reply")
    fi
    health_json_groups "$work_dir/group-state" "$work_dir/groups.json" \
        "$wan_reply_device" "$work_dir/egress-state"

    if [ -f "$GROUP_STATE_FILE" ] && cmp -s "$work_dir/groups.json" "$GROUP_STATE_FILE" && \
       ! health_routing_missing; then
        groups_changed=0
    fi
    if ! health_replace_state "$work_dir/egresses.json" "$work_dir/groups.json"; then
        rm -rf "$work_dir"
        return 1
    fi

    [ "$groups_changed" != 1 ] || touch "$GROUP_STATE_FILE.apply-needed"
    if [ "$reconcile" = "1" ] && [ -f "$GROUP_STATE_FILE.apply-needed" ]; then
        if ! "$APPLY_SH"; then
            rm -rf "$work_dir"
            return 1
        fi
        rm -f "$GROUP_STATE_FILE.apply-needed"
    fi
    rm -rf "$work_dir"
    return 0
}

health_deactivate() {
    local work_dir
    local model_dir
    local egress
    local network
    local _check_cmd
    local _delay
    local enabled
    local externally_managed
    local seen

    work_dir=$(mktemp -d) || return 1
    model_dir="$work_dir/model"
    if validate_model "$model_dir" >/dev/null 2>&1; then
        seen="$work_dir/seen"
        : > "$seen"
        while IFS='|' read -r egress network _delay enabled externally_managed _check_cmd; do
            [ "$enabled" = "1" ] || continue
            [ "$externally_managed" = "1" ] && continue
            grep -qxF "$network" "$seen" 2>/dev/null && continue
            printf '%s\n' "$network" >> "$seen"
            ifdown "$network" >/dev/null 2>&1 || true
        done < "$model_dir/egresses"
    fi
    "$CLEANUP_SH" >/dev/null 2>&1 || true
    rm -f "$EGRESS_STATE_FILE" "$GROUP_STATE_FILE" "$GROUP_STATE_FILE.apply-needed"
    rm -rf "$work_dir" "$FORCED_DIR"
}

health_once_locked() (
    mkdir -p "${HEALTH_LOCK_FILE%/*}" || return 1
    exec 9>"$HEALTH_LOCK_FILE"
    flock -n 9 || return 2
    if ! health_cycle 1; then
        log_msg err "health.sh: health cycle failed"
        return 1
    fi
)

health_refresh_locked() (
    mkdir -p "${HEALTH_LOCK_FILE%/*}" || return 1
    exec 9>"$HEALTH_LOCK_FILE"
    # Manual Apply waits for any active cycle, then publishes fresh state
    # without recursively applying while the health lock is held.
    flock 9 || return 1
    if ! health_cycle 0; then
        log_msg err "health.sh: health refresh failed"
        return 1
    fi
)

health_apply() {
    health_refresh_locked || return 1
    "$APPLY_SH" || return 1
    rm -f "$GROUP_STATE_FILE.apply-needed"
}

health_deactivate_locked() (
    mkdir -p "${HEALTH_LOCK_FILE%/*}" || return 1
    exec 9>"$HEALTH_LOCK_FILE"
    flock 9 || return 1
    health_deactivate
)

health_daemon_on_signal() {
    HEALTH_DAEMON_STOP=1
    if [ -n "$HEALTH_DAEMON_SLEEP_PID" ]; then
        kill "$HEALTH_DAEMON_SLEEP_PID" 2>/dev/null || true
    fi
}

health_daemon_sleep() {
    local duration="$1"

    [ "$HEALTH_DAEMON_STOP" -eq 0 ] || return 0
    sleep "$duration" &
    HEALTH_DAEMON_SLEEP_PID=$!
    wait "$HEALTH_DAEMON_SLEEP_PID" 2>/dev/null || true
    HEALTH_DAEMON_SLEEP_PID=""
}

health_daemon() {
    local interval
    local rc

    HEALTH_MODE="daemon"
    HEALTH_DAEMON_STOP=0
    HEALTH_DAEMON_SLEEP_PID=""
    trap 'health_daemon_on_signal' TERM INT

    while [ "$HEALTH_DAEMON_STOP" -eq 0 ]; do
        # Re-read every cycle so a configuration reload takes effect in place.
        interval=$(uci_get_global "health_interval" "60")
        case "$interval" in ''|*[!0-9]*) interval=60 ;; esac
        [ "$interval" -gt 0 ] || interval=60
        rc=0
        if [ "$(uci_get_global "enabled" "1")" = "1" ]; then
            health_once_locked || rc=$?
        else
            health_deactivate_locked || rc=$?
        fi
        [ "$HEALTH_DAEMON_STOP" -eq 0 ] || break
        # Retry quickly on lock contention or while initial/pending apply awaits an online default Egress.
        if [ "$rc" -eq 2 ]; then
            health_daemon_sleep 2
        elif [ "$(uci_get_global "enabled" "1")" = "1" ] && \
             [ -f "$GROUP_STATE_FILE.apply-needed" ] && [ "$interval" -gt 5 ]; then
            health_daemon_sleep 5
        else
            health_daemon_sleep "$interval"
        fi
    done
    return 0
}

case "${1:-once}" in
    once) health_once_locked ;;
    refresh) health_refresh_locked ;;
    apply) health_apply ;;
    daemon) health_daemon ;;
    deactivate) health_deactivate_locked ;;
    *)
        printf 'Usage: %s [once|refresh|apply|daemon|deactivate]\n' "$0" >&2
        exit 1
        ;;
esac
