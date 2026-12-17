#!/bin/sh
# SPDX-License-Identifier: MIT
# update.sh - Acquire, materialize, and atomically publish List runtime data.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
SOURCE_SH="${EGRESS_MANAGER_SOURCE_SH:-/usr/lib/egress-manager/source.sh}"
RESOLVE_SH="${EGRESS_MANAGER_RESOLVE_SH:-/usr/lib/egress-manager/resolve.sh}"
# shellcheck disable=SC1090
. "$COMMON_SH"
# shellcheck disable=SC1090
. "$SOURCE_SH"
# shellcheck disable=SC1090
. "$RESOLVE_SH"

MATERIALIZED_DIR="${EGRESS_MANAGER_MATERIALIZED_DIR:-/etc/egress-manager/materialized}"
DOMAIN_CACHE_DIR="${EGRESS_MANAGER_DOMAIN_CACHE_DIR:-/etc/egress-manager/domain-cache}"
LIST_STATUS_DIR="${EGRESS_MANAGER_LIST_STATUS_DIR:-/etc/egress-manager/list-status}"
EGRESS_STATE_FILE="${EGRESS_MANAGER_EGRESS_STATE_FILE:-/var/run/egress-manager/egresses.json}"
GROUP_STATE_FILE="${EGRESS_MANAGER_GROUP_STATE_FILE:-/var/run/egress-manager/groups.json}"
UPDATE_LOCK_FILE="${EGRESS_MANAGER_UPDATE_LOCK_FILE:-/var/lock/egress-manager.update}"
UPDATE_LOCK_WAIT="${EGRESS_MANAGER_UPDATE_LOCK_WAIT:-${EGRESS_MANAGER_LOCK_WAIT:-300}}"
IP_BIN="${EGRESS_MANAGER_IP_BIN:-ip}"

atomic_copy() {
    local source="$1"
    local destination="$2"
    local directory
    local temporary

    directory="${destination%/*}"
    mkdir -p "$directory" || return 1
    temporary=$(mktemp "$directory/.publish.XXXXXX") || return 1
    if cp "$source" "$temporary" && mv -f "$temporary" "$destination"; then
        return 0
    fi
    rm -f "$temporary"
    return 1
}

status_last_success() {
    local list_id="$1"
    json_file_get "$LIST_STATUS_DIR/${list_id}.json" "last_success"
}

write_list_status() {
    local list_id="$1"
    local status="$2"
    local source_error="$3"
    local errors_file="$4"
    local count="$5"
    local successful="$6"
    local attempt
    local last_success
    local work_file
    local first=1
    local domain
    local error
    local rc

    attempt=$(utc_now)
    last_success=$(status_last_success "$list_id")
    [ "$successful" = "1" ] && last_success="$attempt"
    work_file=$(mktemp) || return 1
    {
        printf '{"status":"%s","last_attempt":"%s","last_success":"%s",' \
            "$(json_escape "$status")" "$(json_escape "$attempt")" \
            "$(json_escape "$last_success")"
        printf '"count":%s,"source_error":"%s","domain_errors":[' \
            "$count" "$(json_escape "$source_error")"
        if [ -f "$errors_file" ]; then
            while IFS="$(printf '\t')" read -r domain error; do
                [ -n "$domain" ] || continue
                [ "$first" = "1" ] || printf ','
                first=0
                printf '{"domain":"%s","error":"%s","attempt":"%s"}' \
                    "$(json_escape "$domain")" "$(json_escape "$error")" \
                    "$(json_escape "$attempt")"
            done < "$errors_file"
        fi
        printf ']}\n'
    } > "$work_file"
    atomic_copy "$work_file" "$LIST_STATUS_DIR/${list_id}.json"
    rc=$?
    rm -f "$work_file"
    return "$rc"
}

update_error() {
    local list_id="$1"
    local message="$2"
    local errors_file="${3:-/dev/null}"
    local previous_count=0

    if [ -f "$MATERIALIZED_DIR/${list_id}.zone" ]; then
        previous_count=$(wc -l < "$MATERIALIZED_DIR/${list_id}.zone" | tr -d ' ')
    fi
    write_list_status "$list_id" "error" "$message" "$errors_file" \
        "$previous_count" "0" || true
    log_msg warn "update.sh: $list_id: $message"
    printf 'ERROR: %s: %s\n' "$list_id" "$message" >&2
    return 1
}

sanitize_error_detail() {
    local file="$1"

    [ -s "$file" ] || return 0
    tr '\r\n\t' '   ' < "$file" | \
        sed 's/[^[:print:]]/?/g; s/  */ /g; s/^ //; s/ $//' | \
        cut -c 1-200
}

egress_runtime_status() {
    local egress="$1"
    local value=""

    validate_safe_name "$egress" || return 0
    [ -f "$EGRESS_STATE_FILE" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$EGRESS_STATE_FILE" -e "@.egresses[\"$egress\"].status" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg e "$egress" '.egresses[$e].status // empty' "$EGRESS_STATE_FILE" 2>/dev/null)
    fi
    [ "$value" != "null" ] && printf '%s' "$value"
}

group_runtime_field() {
    local group="$1"
    local field="$2"
    local value=""

    validate_safe_name "$group" || return 1
    validate_safe_name "$field" || return 1
    [ -f "$GROUP_STATE_FILE" ] || return 1
    if command -v jsonfilter >/dev/null 2>&1; then
        value=$(jsonfilter -i "$GROUP_STATE_FILE" -e "@.groups[\"$group\"].$field" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        value=$(jq -r --arg g "$group" --arg f "$field" '.groups[$g][$f] // empty' "$GROUP_STATE_FILE" 2>/dev/null)
    else
        return 1
    fi
    [ "$value" != "null" ] && printf '%s' "$value"
}

device_link_up() {
    local device="$1"
    local link_info

    link_info=$("$IP_BIN" -o link show dev "$device" 2>/dev/null || true)
    [ -n "$link_info" ] || return 0
    case "$link_info" in
        *NO-CARRIER*|*'state DOWN'*) return 1 ;;
    esac
    return 0
}

normalize_json_path() {
    local path="$1"

    path=$(printf '%s' "$path" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -n "$path" ] || return 1
    case "$path" in
        *[[:cntrl:]]*|@) return 1 ;;
        @.*|@\[*) printf '%s\n' "$path" ;;
        .*|\[*) printf '@%s\n' "$path" ;;
        *) printf '@.%s\n' "$path" ;;
    esac
}

extract_json_path() {
    local raw_path="$1"
    local input="$2"
    local output="$3"
    local expression

    expression=$(normalize_json_path "$raw_path") || return 1
    jsonfilter -i "$input" -e "$expression" > "$output" 2>/dev/null &&
        [ -s "$output" ]
}

extract_json_array() {
    local keys="$1"
    local input="$2"
    local output="$3"
    local expression="@"
    local key

    while IFS= read -r key; do
        case "$key" in ''|*[!a-zA-Z0-9_]*) return 1 ;; esac
        expression="${expression}.${key}"
    done <<EOF
$keys
EOF

    jsonfilter -i "$input" -e "${expression}[*]" > "$output" 2>/dev/null &&
        [ -s "$output" ]
}

# Settings plus local source content. Reload skips Lists whose fingerprint
# matches the one recorded at their last successful update.
list_fingerprint() {
    local list_id="$1"
    local source_type

    source_type=$(uci_get "$list_id" "source_type" "")
    {
        uci -q show "${CONFIG_NAME}.${list_id}" 2>/dev/null | \
            grep -v "^${CONFIG_NAME}\.${list_id}\.name="
        [ "$source_type" = "remote" ] || \
            cat "$(source_path "$list_id" "$source_type")" 2>/dev/null
    } | sha256sum | awk '{print $1}'
}

# Remove runtime files of Lists that no longer exist, so a new List that
# reuses the id never inherits another List's addresses or status.
prune_removed_lists() {
    local sections="$1"
    local file
    local id

    # An unreadable config would look like "no Lists" and delete everything.
    uci -q get "${CONFIG_NAME}.global" >/dev/null 2>&1 || return 0
    for file in "$MATERIALIZED_DIR"/*.zone "$MATERIALIZED_DIR"/*.fingerprint \
        "$LIST_STATUS_DIR"/*.json "$DOMAIN_CACHE_DIR"/*.json \
        "$DOWNLOADS_DIR"/*.source "$SOURCES_DIR"/*.source; do
        [ -f "$file" ] || continue
        id="${file##*/}"
        id="${id%.*}"
        grep -qxF "$id" "$sections" || rm -f "$file"
    done
}

# Device of the Egress a remote List is downloaded through; empty uses default routing.
download_device() {
    local egress="$1"
    local network
    local device
    local runtime_status

    validate_safe_name "$egress" || {
        printf 'download Egress unavailable: %s\n' "$egress" >&2
        return 1
    }
    [ "$(uci -q get "${CONFIG_NAME}.${egress}" 2>/dev/null)" = "egress" ] || {
        printf 'download Egress unavailable: %s\n' "$egress" >&2
        return 1
    }
    [ "$(uci_get "$egress" "enabled" "1")" = "1" ] || {
        printf 'download Egress is disabled: %s\n' "$egress" >&2
        return 1
    }
    runtime_status=$(egress_runtime_status "$egress")
    if [ "$runtime_status" = "offline" ]; then
        printf 'download Egress is offline: %s\n' "$egress" >&2
        return 1
    fi
    network=$(uci_get "$egress" "network" "")
    device=$(resolve_network_device "$network") || {
        printf 'download Egress unavailable: %s\n' "$egress" >&2
        return 1
    }
    if ! device_link_up "$device"; then
        printf 'download Egress link is down: %s (%s)\n' "$egress" "$device" >&2
        return 1
    fi
    printf '%s' "$device"
}

update_curl_fetch() {
    local url="$1"
    local output="$2"
    local err_file="$3"
    local device="${4:-}"

    if [ -n "$device" ]; then
        curl --fail --location --silent --show-error -4 \
            --interface "$device" \
            --connect-timeout 10 --speed-time 20 --speed-limit 1024 \
            --max-time 180 --retry 2 --retry-delay 2 \
            --output "$output" "$url" 2>"$err_file" 8>&-
    else
        curl --fail --location --silent --show-error -4 \
            --connect-timeout 10 --speed-time 20 --speed-limit 1024 \
            --max-time 180 --retry 2 --retry-delay 2 \
            --output "$output" "$url" 2>"$err_file" 8>&-
    fi
}

update_one() {
    local list_id="$1"
    local reuse_download="${2:-0}"
    local fingerprint
    local source_type
    local content_type
    local input_path
    local url
    local download_egress
    local device=""
    local dl_net=""
    local dl_gw=""
    local dl_link=""
    local dl_err=""
    local curl_detail=""
    local default_group=""
    local dg_status=""
    local dg_device=""
    local dg_network=""
    local dg_egress=""
    local downloaded=0
    local work_dir
    local status="ok"
    local count
    local changed=1
    local canonical_inline
    local json_path
    local json_keys
    local normalization_input

    validate_safe_name "$list_id" || return 1
    [ "$(uci -q get "${CONFIG_NAME}.${list_id}" 2>/dev/null)" = "list" ] || return 1
    source_type=$(uci_get "$list_id" "source_type" "")
    content_type=$(uci_get "$list_id" "content_type" "ip")
    case "$source_type" in inline|local|remote) ;; *)
        update_error "$list_id" "invalid source type"
        return 1
        ;;
    esac
    case "$content_type" in ip|domain) ;; *)
        update_error "$list_id" "invalid content type"
        return 1
        ;;
    esac

    # Taken before reading the source, so a concurrent edit forces another update.
    fingerprint=$(list_fingerprint "$list_id")
    work_dir=$(mktemp -d) || return 1
    : > "$work_dir/errors"
    if [ "$source_type" = "remote" ] && [ "$reuse_download" = "1" ] && \
       [ -f "$DOWNLOADS_DIR/${list_id}.source" ]; then
        # Hourly domain re-resolution; the source itself refreshes daily.
        cp "$DOWNLOADS_DIR/${list_id}.source" "$work_dir/input" || {
            rm -rf "$work_dir"
            update_error "$list_id" "cannot read downloaded source"
            return 1
        }
    elif [ "$source_type" = "remote" ]; then
        url=$(uci_get "$list_id" "url" "")
        case "$url" in http://*|https://*) ;; *)
            rm -rf "$work_dir"
            update_error "$list_id" "invalid remote URL"
            return 1
            ;;
        esac
        download_egress=$(uci_get "$list_id" "download_egress" "")
        if [ -n "$download_egress" ]; then
            device=$(download_device "$download_egress" 2>"$work_dir/dl-dev.err") || {
                dl_err=$(sanitize_error_detail "$work_dir/dl-dev.err")
                rm -rf "$work_dir"
                update_error "$list_id" "${dl_err:-download Egress unavailable: $download_egress}"
                return 1
            }
            dl_net=$(uci_get "$download_egress" "network" "")
            dl_gw=$(detect_wan_gw "$device" "$dl_net")
            dl_link=$("$IP_BIN" -o link show dev "$device" 2>/dev/null || true)
            if ! run_via_device "$device" "$dl_gw" "$dl_link" 900 \
                update_curl_fetch "$url" "$work_dir/input" "$work_dir/curl.err" "$device"; then
                curl_detail=$(sanitize_error_detail "$work_dir/curl.err")
                rm -rf "$work_dir"
                if [ -n "$curl_detail" ]; then
                    update_error "$list_id" "remote download failed: $curl_detail"
                else
                    update_error "$list_id" "remote download failed"
                fi
                return 1
            fi
        else
            if update_curl_fetch "$url" "$work_dir/input" "$work_dir/curl.err"; then
                downloaded=1
            else
                # Retry once via the active default Group device when table main
                # cannot reach the remote host directly.
                default_group=$(uci_get_global "default_group" "")
                if [ -n "$default_group" ] && [ -f "$GROUP_STATE_FILE" ]; then
                    dg_status=$(group_runtime_field "$default_group" "status" 2>/dev/null || true)
                    dg_device=$(group_runtime_field "$default_group" "device" 2>/dev/null || true)
                    dg_network=$(group_runtime_field "$default_group" "network" 2>/dev/null || true)
                    dg_egress=$(group_runtime_field "$default_group" "egress" 2>/dev/null || true)
                    if [ "$dg_status" = "online" ] && validate_safe_name "$dg_device" && \
                       device_link_up "$dg_device" && \
                       [ "$(egress_runtime_status "$dg_egress")" != "offline" ]; then
                        dl_gw=$(detect_wan_gw "$dg_device" "$dg_network")
                        dl_link=$("$IP_BIN" -o link show dev "$dg_device" 2>/dev/null || true)
                        log_msg info "update.sh: $list_id: retrying remote download via default Group device $dg_device"
                        if run_via_device "$dg_device" "$dl_gw" "$dl_link" 900 \
                            update_curl_fetch "$url" "$work_dir/input" "$work_dir/curl.err" "$dg_device"; then
                            downloaded=1
                        fi
                    fi
                fi
            fi
            if [ "$downloaded" != "1" ]; then
                curl_detail=$(sanitize_error_detail "$work_dir/curl.err")
                rm -rf "$work_dir"
                if [ -n "$curl_detail" ]; then
                    update_error "$list_id" "remote download failed: $curl_detail"
                else
                    update_error "$list_id" "remote download failed"
                fi
                return 1
            fi
        fi
    else
        input_path=$(source_path "$list_id" "$source_type")
        if [ -z "$input_path" ] || [ ! -f "$input_path" ]; then
            rm -rf "$work_dir"
            update_error "$list_id" "source file unavailable"
            return 1
        fi
        cp "$input_path" "$work_dir/input" || {
            rm -rf "$work_dir"
            update_error "$list_id" "cannot read source file"
            return 1
        }
    fi

    normalization_input="$work_dir/input"
    json_path=$(uci_get "$list_id" "json_path" "")
    json_keys=$(uci_get_list "$list_id" "json_key")
    if [ -n "$json_path" ]; then
        if ! extract_json_path "$json_path" "$work_dir/input" "$work_dir/selected"; then
            rm -rf "$work_dir"
            update_error "$list_id" "invalid JSON source or path"
            return 1
        fi
        normalization_input="$work_dir/selected"
    elif [ -n "$json_keys" ]; then
        if ! extract_json_array "$json_keys" "$work_dir/input" "$work_dir/selected"; then
            rm -rf "$work_dir"
            update_error "$list_id" "invalid JSON source or key path"
            return 1
        fi
        normalization_input="$work_dir/selected"
    fi

    if [ "$content_type" = "domain" ]; then
        if ! normalize_domain_source "$normalization_input" "$work_dir/normalized" \
            "$work_dir/source-errors"; then
            update_error "$list_id" "no valid domains in source" "$work_dir/source-errors"
            rm -rf "$work_dir"
            return 1
        fi
        if ! resolve_domains "$work_dir/normalized" "$DOMAIN_CACHE_DIR/${list_id}.json" \
            "$work_dir/cache" "$work_dir/materialized" "$work_dir/errors"; then
            update_error "$list_id" "no usable IPv4 addresses" "$work_dir/errors"
            rm -rf "$work_dir"
            return 1
        fi
        [ ! -f "$work_dir/source-errors" ] || \
            cat "$work_dir/source-errors" >> "$work_dir/errors"
    else
        if ! normalize_ip_source "$normalization_input" "$work_dir/materialized" \
            "$work_dir/errors"; then
            update_error "$list_id" "no valid IPv4 entries in source" "$work_dir/errors"
            rm -rf "$work_dir"
            return 1
        fi
    fi
    [ -s "$work_dir/errors" ] && status="degraded"

    count=$(wc -l < "$work_dir/materialized" | tr -d ' ')
    [ "$count" -gt 0 ] || {
        rm -rf "$work_dir"
        update_error "$list_id" "no usable IPv4 addresses"
        return 1
    }
    if [ -f "$MATERIALIZED_DIR/${list_id}.zone" ] && \
       cmp -s "$work_dir/materialized" "$MATERIALIZED_DIR/${list_id}.zone"; then
        changed=0
    fi

    if [ "$content_type" = "domain" ] && \
       ! cmp -s "$work_dir/cache" "$DOMAIN_CACHE_DIR/${list_id}.json"; then
        atomic_copy "$work_dir/cache" "$DOMAIN_CACHE_DIR/${list_id}.json" || {
            rm -rf "$work_dir"
            update_error "$list_id" "cache publication failed"
            return 1
        }
    fi
    if [ "$changed" = "1" ]; then
        atomic_copy "$work_dir/materialized" "$MATERIALIZED_DIR/${list_id}.zone" || {
            rm -rf "$work_dir"
            update_error "$list_id" "materialization publication failed"
            return 1
        }
    fi
    if [ "$source_type" = "remote" ] && \
       ! cmp -s "$work_dir/input" "$DOWNLOADS_DIR/${list_id}.source"; then
        atomic_copy "$work_dir/input" "$DOWNLOADS_DIR/${list_id}.source" || {
            rm -rf "$work_dir"
            update_error "$list_id" "download publication failed"
            return 1
        }
    elif [ "$source_type" = "inline" ]; then
        canonical_inline="$SOURCES_DIR/${list_id}.source"
        if [ ! -f "$canonical_inline" ]; then
            atomic_copy "$work_dir/input" "$canonical_inline" || {
                rm -rf "$work_dir"
                update_error "$list_id" "inline source migration failed"
                return 1
            }
        fi
    fi
    write_list_status "$list_id" "$status" "" "$work_dir/errors" "$count" "1" || {
        rm -rf "$work_dir"
        return 1
    }
    if [ -n "$fingerprint" ]; then
        printf '%s\n' "$fingerprint" > "$work_dir/fingerprint"
        atomic_copy "$work_dir/fingerprint" "$MATERIALIZED_DIR/${list_id}.fingerprint" || true
    fi
    rm -rf "$work_dir"
    printf 'changed=%s status=%s\n' "$changed" "$status"
}

update_all() {
    local scope="${1:-all}"
    local sections
    local list_id
    local source_type
    local content_type
    local enabled
    local result
    local reuse_download=0
    local changed=0
    local failures=0
    local saved_fp
    local cur_fp

    [ "$scope" != "domains" ] || reuse_download=1
    sections=$(mktemp) || return 1
    get_sections_file "list" "$sections" || {
        rm -f "$sections"
        return 1
    }
    prune_removed_lists "$sections"
    while IFS= read -r list_id; do
        [ -n "$list_id" ] || continue
        enabled=$(uci_get "$list_id" "enabled" "1")
        [ "$enabled" = "1" ] || continue
        source_type=$(uci_get "$list_id" "source_type" "")
        content_type=$(uci_get "$list_id" "content_type" "ip")
        if [ "$scope" = "scheduled" ] && \
           [ "$source_type" != "remote" ] && [ "$content_type" != "domain" ]; then
            continue
        fi
        [ "$scope" != "domains" ] || [ "$content_type" = "domain" ] || continue
        if [ "$scope" = "changed-local" ] && \
           { [ "$source_type" = "remote" ] || [ "$content_type" = "domain" ]; }; then
            continue
        fi
        if { [ "$scope" = "changed" ] || [ "$scope" = "changed-local" ]; } && \
           [ -f "$MATERIALIZED_DIR/${list_id}.zone" ]; then
            saved_fp=$(cat "$MATERIALIZED_DIR/${list_id}.fingerprint" 2>/dev/null || true)
            cur_fp=$(list_fingerprint "$list_id")
            if [ -n "$cur_fp" ] && [ -n "$saved_fp" ] && [ "$saved_fp" = "$cur_fp" ]; then
                continue
            fi
        fi
        if result=$(update_one "$list_id" "$reuse_download"); then
            printf '%s\n' "$result" | grep -q 'changed=1' && changed=1
        else
            failures=$((failures + 1))
        fi
    done < "$sections"
    rm -f "$sections"
    printf 'changed=%s failures=%s\n' "$changed" "$failures"
    return 0
}

update_has_pending_async() {
    local sections
    local list_id
    local enabled
    local source_type
    local content_type
    local pending=0
    local saved_fp
    local cur_fp

    sections=$(mktemp) || return 1
    get_sections_file "list" "$sections" || {
        rm -f "$sections"
        return 1
    }
    while IFS= read -r list_id; do
        [ -n "$list_id" ] || continue
        enabled=$(uci_get "$list_id" "enabled" "1")
        [ "$enabled" = "1" ] || continue
        source_type=$(uci_get "$list_id" "source_type" "")
        content_type=$(uci_get "$list_id" "content_type" "ip")
        if [ "$source_type" != "remote" ] && [ "$content_type" != "domain" ]; then
            continue
        fi
        if [ ! -f "$MATERIALIZED_DIR/${list_id}.zone" ]; then
            pending=1
            break
        fi
        saved_fp=$(cat "$MATERIALIZED_DIR/${list_id}.fingerprint" 2>/dev/null || true)
        cur_fp=$(list_fingerprint "$list_id")
        if [ -z "$cur_fp" ] || [ -z "$saved_fp" ] || [ "$saved_fp" != "$cur_fp" ]; then
            pending=1
            break
        fi
    done < "$sections"
    rm -f "$sections"
    [ "$pending" = "1" ]
}

update_with_lock() (
    mkdir -p "${UPDATE_LOCK_FILE%/*}" || return 1
    exec 8>"$UPDATE_LOCK_FILE"
    if ! egm_flock_wait "$UPDATE_LOCK_WAIT" 8; then
        log_msg err "update.sh: timed out waiting for another update"
        return 1
    fi
    "$@"
)

case "${1:-}" in
    one) [ "$#" -eq 2 ] || exit 2; update_with_lock update_one "$2" ;;
    all) update_with_lock update_all all ;;
    changed) update_with_lock update_all changed ;;
    changed-local) update_with_lock update_all changed-local ;;
    scheduled) update_with_lock update_all scheduled ;;
    domains) update_with_lock update_all domains ;;
    has-pending-async) update_has_pending_async ;;
    *) printf 'Usage: %s one LIST_ID | all | changed | changed-local | scheduled | domains | has-pending-async\n' "$0" >&2; exit 2 ;;
esac
