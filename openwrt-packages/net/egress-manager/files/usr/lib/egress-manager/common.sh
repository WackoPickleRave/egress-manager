#!/bin/sh
# SPDX-License-Identifier: MIT
# shellcheck disable=SC2034 # STATE_FILE is consumed by scripts sourcing this library.
# common.sh - Shared functions for Egress Manager

CONFIG_NAME="${EGRESS_MANAGER_CONFIG_NAME:-egress-manager}"
LISTS_DIR="${EGRESS_MANAGER_LISTS_DIR:-/etc/egress-manager/lists}"
# Runtime ownership lives on tmpfs: it never outlives the kernel state it
# describes and does not wear flash on every apply.
STATE_FILE="${EGRESS_MANAGER_STATE_FILE:-/var/run/egress-manager/state.json}"

# Logging helper
log_msg() {
    local level="$1"
    shift
    logger -t "egress-manager[$$]" -p "daemon.$level" "$@"
    if [ "${EGRESS_MANAGER_DEBUG:-0}" = "1" ]; then
        echo "[$level] $*" >&2
    fi
}

# Safe uci get with default
uci_get() {
    local section="$1"
    local option="$2"
    local default="${3:-}"
    local value

    value=$(uci -q get "${CONFIG_NAME}.${section}.${option}" 2>/dev/null)
    if [ -z "$value" ]; then
        printf '%s' "$default"
    else
        printf '%s' "$value"
    fi
}

# Get global option
uci_get_global() {
    local option="$1"
    local default="${2:-}"
    uci_get "global" "$option" "$default"
}

# Get list option
uci_get_list() {
    local section="$1"
    local option="$2"

    uci -q export "$CONFIG_NAME" 2>/dev/null | awk \
        -v wanted_section="$section" -v wanted_option="$option" '
        function unquote(value) {
            gsub(/^[\047"]|[\047"]$/, "", value)
            return value
        }
        $1 == "config" {
            name = unquote($3)
            in_section = (name == wanted_section)
            next
        }
        in_section && $1 == "list" && unquote($2) == wanted_option {
            $1 = ""
            $2 = ""
            sub(/^[[:space:]]+/, "")
            print unquote($0)
        }
    '
}

# Get all section names of one UCI type into a file.
get_sections_file() {
    local type="$1"
    local out="$2"

    validate_safe_name "$type" || return 1
    uci -q show "$CONFIG_NAME" 2>/dev/null | \
        sed -n "s/^${CONFIG_NAME}\.\([^.=]*\)=${type}$/\1/p" > "$out"
}

# Parse an unsigned decimal or hexadecimal integer and print decimal output.
# Uses awk for hex and >9-digit integers to avoid 32-bit BusyBox strtol overflow.
parse_uint() {
    local value="$1"
    local normalized

    case "$value" in
        0[xX]*)
            normalized="${value#??}"
            case "$normalized" in
                ''|*[!0-9a-fA-F]*) return 1 ;;
            esac
            awk -v hex="$normalized" '
                BEGIN {
                    hex = tolower(hex)
                    v = 0
                    for (i = 1; i <= length(hex); i++) {
                        c = index("0123456789abcdef", substr(hex, i, 1)) - 1
                        v = v * 16 + c
                        if (v > 9007199254740991) exit 1
                    }
                    printf "%.0f\n", v
                }
            '
            return $?
            ;;
        ''|*[!0-9]*)
            return 1
            ;;
        *)
            normalized="$value"
            while [ "${normalized#0}" != "$normalized" ]; do
                normalized="${normalized#0}"
            done
            [ -n "$normalized" ] || normalized=0
            if [ "${#normalized}" -le 9 ]; then
                printf '%s\n' "$normalized"
                return 0
            fi
            awk -v s="$normalized" '
                BEGIN {
                    v = s + 0
                    if (v < 0 || v > 9007199254740991) exit 1
                    printf "%.0f\n", v
                }
            '
            return $?
            ;;
    esac
}

# Compare an unsigned integer against [min, max] without 32-bit test overflow.
uint_in_range() {
    awk -v v="$1" -v lo="$2" -v hi="$3" '
        BEGIN {
            if (v !~ /^[0-9]+$/ || lo !~ /^[0-9]+$/ || hi !~ /^[0-9]+$/) exit 1
            exit(((v + 0) >= (lo + 0) && (v + 0) <= (hi + 0)) ? 0 : 1)
        }
    '
}

# Validate a contiguous 32-bit mark bitmask and print "keep|step|width".
egm_parse_mark_mask() {
    awk -v mask="$1" '
        BEGIN {
            if (mask !~ /^[0-9]+$/) exit 1
            m = mask + 0
            if (m < 1 || m > 4294967295) exit 1
            keep = 4294967295 - m
            step = 1
            tmp = m
            while ((tmp % 2) == 0) {
                tmp = int(tmp / 2)
                step *= 2
            }
            width = tmp
            w1 = width + 1
            while ((w1 % 2) == 0) w1 = int(w1 / 2)
            if (w1 != 1) exit 1
            printf "%.0f|%.0f|%.0f\n", keep, step, width
        }
    '
}

# Return success when value is a nonzero 32-bit unsigned mark fitting inside
# the contiguous bitmask described by (step, width).
egm_mark_fits_mask() {
    awk -v val="$1" -v step="$2" -v width="$3" '
        BEGIN {
            if (val !~ /^[0-9]+$/ || step !~ /^[0-9]+$/ || width !~ /^[0-9]+$/) exit 1
            v = val + 0
            s = step + 0
            w = width + 0
            if (v < 1 || v > 4294967295 || s < 1) exit 1
            if ((v % s) != 0) exit 1
            exit((int(v / s) <= w) ? 0 : 1)
        }
    '
}

# Compute base + count * step with overflow check against maximum using awk.
egm_safe_add() {
    awk -v base="$1" -v count="$2" -v step="$3" -v maximum="$4" '
        BEGIN {
            if (base !~ /^[0-9]+$/ || count !~ /^[0-9]+$/ ||
                step !~ /^[0-9]+$/ || maximum !~ /^[0-9]+$/) exit 1
            r = (base + 0) + (count + 0) * (step + 0)
            if (r < (base + 0) || r > (maximum + 0)) exit 1
            printf "%.0f\n", r
        }
    '
}

# Wait up to $timeout seconds to acquire an exclusive flock on $fd.
# Falls back to polling flock -n when BusyBox flock lacks -w.
egm_flock_wait() {
    local timeout="$1"
    local fd="$2"
    local waited=0

    case "$timeout" in ''|*[!0-9]*) timeout=300 ;; esac
    if flock --help 2>&1 | grep -qE '(^|[[:space:],])-w([[:space:],]|$)'; then
        flock -w "$timeout" "$fd"
        return $?
    fi
    while ! flock -n "$fd" 2>/dev/null; do
        [ "$waited" -lt "$timeout" ] || return 1
        sleep 1
        waited=$((waited + 1))
    done
    return 0
}

# Validate IPv4 CIDR
is_valid_cidr() {
    local cidr="$1"
    # Basic regex check
    case "$cidr" in
        *.*.*.*/*)
            ;;
        *)
            return 1
            ;;
    esac

    local ip mask
    ip="${cidr%/*}"
    mask="${cidr#*/}"

    # Check mask is numeric and 0-32
    case "$mask" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$mask" -ge 0 ] && [ "$mask" -le 32 ] || return 1

    # Validate IP octets
    local old_ifs="$IFS"
    IFS='.'
    # shellcheck disable=SC2086 # Intentional IFS splitting into four IPv4 octets.
    set -- $ip
    IFS="$old_ifs"
    [ "$#" -eq 4 ] || return 1
    for octet; do
        case "$octet" in
            ''|*[!0-9]*) return 1 ;;
        esac
        [ "$octet" -ge 0 ] && [ "$octet" -le 255 ] || return 1
    done

    return 0
}

# Normalize an IPv4 address or CIDR. Bare addresses represent one host,
# host bits are zeroed, and /0 is rejected for List entries.
normalize_ipv4_entry() {
    local entry="$1"
    local normalized

    case "$entry" in
        ''|*[!0-9./]*) return 1 ;;
    esac
    normalized=$(awk -v token="$entry" "$EGM_AWK_IPV4"'
        BEGIN {
            value = egm_ipv4(token)
            if (value == "") exit 1
            print value
        }
    ') || return 1
    printf '%s\n' "$normalized"
}

# awk helpers shared by every IPv4 source parser. egm_ipv4 prints the
# canonical network CIDR (host bits masked to zero, /1../32) for an address or
# CIDR token, or "" when it is invalid.
EGM_AWK_IPV4='
function egm_ipv4(token,    parts, octets, count, i, mask, ip_int, two_pow, masked, o1, o2, o3, o4) {
    count = split(token, parts, "/")
    if (count > 2) return ""
    mask = 32
    if (count == 2) {
        if (parts[2] !~ /^[0-9]+$/ || parts[2] + 0 < 1 || parts[2] + 0 > 32) return ""
        mask = parts[2] + 0
    }
    if (split(parts[1], octets, ".") != 4) return ""
    for (i = 1; i <= 4; i++)
        if (octets[i] !~ /^[0-9]+$/ || octets[i] + 0 > 255) return ""
    ip_int = (((octets[1] + 0) * 256 + (octets[2] + 0)) * 256 + (octets[3] + 0)) * 256 + (octets[4] + 0)
    two_pow = 1
    for (i = mask; i < 32; i++) two_pow *= 2
    masked = int(ip_int / two_pow) * two_pow
    o4 = masked % 256; masked = int(masked / 256)
    o3 = masked % 256; masked = int(masked / 256)
    o2 = masked % 256; o1 = int(masked / 256)
    return o1 "." o2 "." o3 "." o4 "/" mask
}
function egm_strip(line) {
    gsub(/\r/, "", line)
    sub(/#.*/, "", line)
    sub(/\/\/.*/, "", line)
    return line
}
'

# Count valid IPv4 addresses and CIDRs, ignoring comments and empty lines.
count_valid_cidrs() {
    local file="$1"

    if [ ! -f "$file" ]; then
        printf '0\n'
        return
    fi
    awk "$EGM_AWK_IPV4"'
        {
            count_fields = split(egm_strip($0), tokens, /[[:space:]]+/)
            for (i = 1; i <= count_fields; i++)
                if (tokens[i] != "" && egm_ipv4(tokens[i]) != "") count++
        }
        END { print count + 0 }
    ' "$file"
}

# Output valid IPv4 entries as CIDRs, one per line.
normalize_cidrs() {
    local file="$1"

    [ -f "$file" ] || return 0
    awk "$EGM_AWK_IPV4"'
        {
            count_fields = split(egm_strip($0), tokens, /[[:space:]]+/)
            for (i = 1; i <= count_fields; i++) {
                if (tokens[i] == "") continue
                value = egm_ipv4(tokens[i])
                if (value != "") print value
            }
        }
    ' "$file"
}

# Detect WAN gateway for device, falling back to ubus for interfaces without a
# main-table default route (e.g. defaultroute '0').
detect_wan_gw() {
    local dev="$1"
    local network="${2:-}"
    local ip_bin="${IP_BIN:-ip}"
    local gw
    local status

    gw=$("$ip_bin" -4 route show default dev "$dev" 2>/dev/null | awk '
        {
            for (i = 1; i <= NF; i++) {
                if ($i == "via") {
                    print $(i + 1)
                    exit
                }
            }
        }')
    if [ -z "$gw" ]; then
        gw=$("$ip_bin" -4 route show default 2>/dev/null | awk -v dev="$dev" '
            {
                route_dev = ""
                route_gw = ""
                for (i = 1; i <= NF; i++) {
                    if ($i == "dev")
                        route_dev = $(i + 1)
                    else if ($i == "via")
                        route_gw = $(i + 1)
                }
                if (route_dev == dev && route_gw != "") {
                    print route_gw
                    exit
                }
            }')
    fi
    if [ -z "$gw" ] && [ -n "$network" ] && validate_safe_name "$network"; then
        status=$(ubus -S call "network.interface.$network" status 2>/dev/null) || status=""
        if [ -n "$status" ]; then
            if command -v jsonfilter >/dev/null 2>&1; then
                gw=$(printf '%s' "$status" | jsonfilter \
                    -e '@.route[@.target="0.0.0.0" && @.mask=0].nexthop' 2>/dev/null | head -1)
                [ -n "$gw" ] || gw=$(printf '%s' "$status" | jsonfilter \
                    -e '@.inactive.route[@.target="0.0.0.0" && @.mask=0].nexthop' 2>/dev/null | head -1)
            elif command -v jq >/dev/null 2>&1; then
                gw=$(printf '%s' "$status" | jq -r '
                    ((.route // []) + (.inactive.route // []))
                    | map(select(.target == "0.0.0.0" and .mask == 0 and (.nexthop // "") != ""))
                    | .[0].nexthop // empty
                ' 2>/dev/null)
            fi
            [ "$gw" != "0.0.0.0" ] || gw=""
        fi
    fi
    printf '%s' "$gw"
}

# Normalize specific IPv4 routes from table main: drop dead/linkdown routes,
# exclude defaults and wide split-tunnel prefixes (<= /3), and strip transient
# kernel flags and route expiry counters so signatures and profile tables
# remain deterministic.
normalize_main_routes() {
    local ip_bin="${1:-ip}"
    local raw

    raw=$("$ip_bin" -4 route show table main) || return 1
    printf '%s\n' "$raw" | awk '
        BEGIN {
            split("default 0.0.0.0/0 0.0.0.0/1 128.0.0.0/1 unreachable blackhole prohibit throw", list, " ")
            for (i in list) skip[list[i]] = 1
            split("linkdown dead", list, " ")
            for (i in list) drop_flag[list[i]] = 1
            split("offload trap rt_offload rt_trap rt_offload_failed pervasive notify", list, " ")
            for (i in list) flag[list[i]] = 1
        }
        function is_wide_prefix(dest,    parts) {
            if (split(dest, parts, "/") == 2 && parts[2] ~ /^[0-9]+$/ && (parts[2] + 0) <= 3)
                return 1
            return 0
        }
        function append(first,    i) {
            for (i = first; i <= NF; i++) {
                if ($i == "expires") { i++; continue }
                if ($i in drop_flag) { keep = 0; route = ""; return }
                if (!($i in flag)) route = route (route == "" ? "" : " ") $i
            }
        }
        NF == 0 { next }
        /^[[:space:]]/ { if (keep) append(1); next }
        {
            if (keep && route != "") print route
            route = ""
            keep = !($1 in skip) && !is_wide_prefix($1)
            if (keep) append(1)
        }
        END { if (keep && route != "") print route }
    ' | sort
}

# Verify whether a profile policy rule is installed in the kernel.
profile_rule_present() {
    local mark="$1"
    local mask="$2"
    local table="$3"
    local priority="$4"
    local ip_bin="${5:-${IP_BIN:-ip}}"
    local mark_dec
    local mask_dec
    local rules

    mark_dec=$(parse_uint "$mark") || return 1
    mask_dec=$(parse_uint "$mask") || return 1
    [ -n "$table" ] && [ -n "$priority" ] || return 1
    rules=$("$ip_bin" -4 rule list priority "$priority" 2>/dev/null) || \
        rules=$("$ip_bin" -4 rule show 2>/dev/null) || return 1
    printf '%s\n' "$rules" | awk \
        -v expected_priority="${priority}:" \
        -v expected_mark="$mark_dec" \
        -v expected_mask="$mask_dec" \
        -v expected_table="$table" '
        function parse_num(s,    i, c, v, hex) {
            if (s ~ /^0[xX][0-9a-fA-F]+$/) {
                hex = tolower(substr(s, 3))
                v = 0
                for (i = 1; i <= length(hex); i++) {
                    c = index("0123456789abcdef", substr(hex, i, 1)) - 1
                    v = v * 16 + c
                }
                return v
            }
            if (s ~ /^[0-9]+$/) return s + 0
            return -1
        }
        $1 == expected_priority {
            mark_ok = 0
            table_ok = 0
            for (i = 2; i < NF; i++) {
                if ($i == "fwmark") {
                    n = split($(i + 1), parts, "/")
                    m = parse_num(parts[1])
                    k = (n == 2 ? parse_num(parts[2]) : 4294967295)
                    if (n <= 2 && m == expected_mark && k == expected_mask)
                        mark_ok = 1
                }
                if (($i == "lookup" || $i == "table") && $(i + 1) == expected_table)
                    table_ok = 1
            }
            if (mark_ok && table_ok) found = 1
        }
        END { exit(found ? 0 : 1) }
    '
}

# Verify whether a profile routing table is non-empty and contains a default
# (or unreachable default) route.
profile_routes_present() {
    local table="$1"
    local ip_bin="${2:-${IP_BIN:-ip}}"
    local routes

    [ -n "$table" ] || return 1
    routes=$("$ip_bin" -4 route show table "$table" 2>/dev/null) || return 1
    [ -n "$routes" ] || return 1
    printf '%s\n' "$routes" | awk '
        $1 == "default" || ($1 == "unreachable" && ($2 == "default" || $2 == "0.0.0.0/0")) {
            found = 1
        }
        END { exit(found ? 0 : 1) }
    '
}

# Verify that both the policy rule and default route of a routing profile are
# currently present in the kernel.
profile_kernel_intact() {
    local mark="$1"
    local mask="$2"
    local table="$3"
    local priority="$4"
    local ip_bin="${5:-${IP_BIN:-ip}}"

    profile_rule_present "$mark" "$mask" "$table" "$priority" "$ip_bin" && \
        profile_routes_present "$table" "$ip_bin"
}

# Get current UTC timestamp ISO8601
utc_now() {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
}

uci_commit() {
    uci -q commit "$CONFIG_NAME" 2>/dev/null
}

# Validate safe name for nftables/iproute2/Linux interfaces (alphanumeric, underscore, hyphen, dot)
validate_safe_name() {
    local name="$1"
    case "$name" in
        *[!a-zA-Z0-9_.-]*) return 1 ;;
        '') return 1 ;;
        *) return 0 ;;
    esac
}

# Validate strict UCI section identifier (matches rpcd egress-manager.uc valid_id)
validate_uci_id() {
    local name="$1"
    case "$name" in
        *[!a-zA-Z0-9_-]*) return 1 ;;
        '') return 1 ;;
        *) return 0 ;;
    esac
}

EGM_CR=$(printf '\r')

# Escape string for JSON. Fast-path pure shell when no special or control bytes exist.
json_escape() {
    case "$1" in
        *\\*|*\"*|*'	'*|*'
'*|*"$EGM_CR"*|*[[:cntrl:]]*)
            printf '%sx' "$1" | LC_ALL=C awk '
                BEGIN {
                    esc["\\"] = "\\\\"
                    esc["\""] = "\\\""
                    esc["\b"] = "\\b"
                    esc["\f"] = "\\f"
                    esc["\n"] = "\\n"
                    esc["\r"] = "\\r"
                    esc["\t"] = "\\t"
                }
                { buf = (NR > 1 ? buf "\n" : "") $0 }
                END {
                    n = length(buf) - 1
                    for (i = 1; i <= n; i++) {
                        c = substr(buf, i, 1)
                        if (c in esc) printf "%s", esc[c]
                        else if (c !~ /[[:cntrl:]]/) printf "%s", c
                    }
                }
            '
            ;;
        *)
            printf '%s' "$1"
            ;;
    esac
}

# Read a top-level string field from a JSON file.
json_file_get() {
    local file="$1"
    local key="$2"
    local value=""

    [ -f "$file" ] || return 0
    validate_safe_name "$key" || return 1

    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$file" -e "@.$key" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg key "$key" '.[$key] // empty' "$file" 2>/dev/null)
    else
        value=$(sed -n "s/^[[:space:]]*\"$key\":[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$file" | head -1)
    fi

    [ "$value" != "null" ] && printf '%s' "$value"
}

# Resolve an OpenWrt logical network name to its current L3 device.
resolve_network_device() {
    local network="$1"
    local status
    local up=""
    local device=""

    validate_safe_name "$network" || return 1
    status=$(ubus -S call "network.interface.$network" status 2>/dev/null) || return 1

    if command -v jsonfilter >/dev/null 2>&1; then
        up=$(printf '%s' "$status" | jsonfilter -e '@.up' 2>/dev/null)
        [ "$up" != "false" ] || return 1
        device=$(printf '%s' "$status" | jsonfilter -e '@.l3_device' 2>/dev/null)
        [ -n "$device" ] || device=$(printf '%s' "$status" | jsonfilter -e '@.device' 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        up=$(printf '%s' "$status" | jq -r 'if has("up") then (.up | tostring) else "" end' 2>/dev/null)
        [ "$up" != "false" ] || return 1
        device=$(printf '%s' "$status" | jq -r '.l3_device // .device // empty' 2>/dev/null)
    else
        case "$status" in
            *'"up":false'*|*'"up": false'*) return 1 ;;
        esac
        device=$(printf '%s' "$status" | sed -n 's/.*"l3_device"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
        [ -n "$device" ] || device=$(printf '%s' "$status" | sed -n 's/.*"device"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    fi

    validate_safe_name "$device" || return 1
    printf '%s' "$device"
}

# Execute a command bound to $device (SO_BINDTODEVICE) even when $device has no
# default route in table main (e.g. WireGuard route_allowed_ips=0, TUN, or a
# secondary WAN with defaultroute=0). Stages an ephemeral oif rule above
# WAN_REPLY_PRIORITY and main with an explicit device source IP, and tears it
# down unconditionally when the subshell exits.
run_via_device() {
    local device="$1"
    local gateway="$2"
    local link_info="$3"
    local slot_hint="${4:-0}"
    local ip_bin="${IP_BIN:-ip}"
    shift 4

    if [ -z "$device" ] || [ -n "$("$ip_bin" -4 route show default dev "$device" 2>/dev/null)" ]; then
        "$@"
        return $?
    fi
    if [ -z "$gateway" ] && ! printf '%s\n' "$link_info" | grep -q 'POINTOPOINT'; then
        "$@"
        return $?
    fi

    case "$slot_hint" in ''|*[!0-9]*) slot_hint=0 ;; esac
    (
        probe_lock_prefix="${EGRESS_MANAGER_PROBE_LOCK_PREFIX:-/var/lock/egress-manager.probe}"
        mkdir -p "${probe_lock_prefix%/*}" 2>/dev/null || exit 1
        probe_prio=19900
        prio_base=$(parse_uint "$(uci_get_global "mark_rule_priority_base" "20000")" 2>/dev/null || true)
        case "$prio_base" in
            ''|*[!0-9]*) ;;
            *)
                if [ "${#prio_base}" -le 6 ] && [ "$prio_base" -gt 100 ] && \
                   [ "$((prio_base - 100))" -lt "$probe_prio" ]; then
                    probe_prio=$((prio_base - 100))
                elif [ "${#prio_base}" -le 6 ] && [ "$prio_base" -gt 2 ] && \
                     [ "$prio_base" -le 100 ]; then
                    probe_prio=$((prio_base - 2))
                fi
                ;;
        esac
        dev_ip=$("$ip_bin" -4 -o addr show dev "$device" scope global 2>/dev/null | \
            awk '$3 == "inet" { split($4, a, "/"); if (a[1] !~ /^127\./) { print a[1]; exit } }')
        if [ -z "$dev_ip" ]; then
            dev_ip=$("$ip_bin" -4 -o addr show dev "$device" scope link 2>/dev/null | \
                awk '$3 == "inet" { split($4, a, "/"); if (a[1] !~ /^127\./) { print a[1]; exit } }')
        fi
        if [ -n "$dev_ip" ] && ! is_valid_cidr "$dev_ip/32"; then
            dev_ip=""
        fi
        probe_start=$((slot_hint % 1000))
        tried=0
        probe_table=""
        while [ "$tried" -lt 1000 ]; do
            cand=$((52000 + ((probe_start + tried) % 1000)))
            probe_lock="${probe_lock_prefix}.${cand}"
            exec 6>"$probe_lock" || exit 1
            if flock -n 6 2>/dev/null && \
               [ -z "$("$ip_bin" -4 route show table "$cand" 2>/dev/null)" ]; then
                probe_table="$cand"
                break
            fi
            exec 6>&-
            tried=$((tried + 1))
        done
        [ -n "$probe_table" ] || exit 1
        # shellcheck disable=SC2317
        cleanup_probe_route() {
            "$ip_bin" -4 rule del priority "$probe_prio" oif "$device" table "$probe_table" >/dev/null 2>&1 || true
            "$ip_bin" -4 route flush table "$probe_table" >/dev/null 2>&1 || true
            exec 6>&- 2>/dev/null || true
        }
        trap cleanup_probe_route EXIT
        trap 'exit 1' HUP INT TERM
        if [ -n "$gateway" ]; then
            if [ -n "$dev_ip" ]; then
                "$ip_bin" -4 route replace table "$probe_table" default via "$gateway" dev "$device" onlink src "$dev_ip" >/dev/null 2>&1 || \
                    "$ip_bin" -4 route replace table "$probe_table" default via "$gateway" dev "$device" onlink >/dev/null 2>&1 || exit 1
            else
                "$ip_bin" -4 route replace table "$probe_table" default via "$gateway" dev "$device" onlink >/dev/null 2>&1 || exit 1
            fi
        else
            if [ -n "$dev_ip" ]; then
                "$ip_bin" -4 route replace table "$probe_table" default dev "$device" src "$dev_ip" >/dev/null 2>&1 || \
                    "$ip_bin" -4 route replace table "$probe_table" default dev "$device" >/dev/null 2>&1 || exit 1
            else
                "$ip_bin" -4 route replace table "$probe_table" default dev "$device" >/dev/null 2>&1 || exit 1
            fi
        fi
        "$ip_bin" -4 rule add priority "$probe_prio" oif "$device" table "$probe_table" >/dev/null 2>&1 || exit 1
        "$@" 6>&-
    )
}
