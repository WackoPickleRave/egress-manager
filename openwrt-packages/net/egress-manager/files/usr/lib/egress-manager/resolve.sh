#!/bin/sh
# SPDX-License-Identifier: MIT
# resolve.sh - Resolve every domain independently with per-domain LKG cache.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
SOURCE_SH="${EGRESS_MANAGER_SOURCE_SH:-/usr/lib/egress-manager/source.sh}"
if ! command -v normalize_ipv4_entry >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$COMMON_SH"
fi
if ! command -v validate_domain >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$SOURCE_SH"
fi

# Parse the previous per-domain cache JSON once into a flat "domain\taddress"
# lookup table so failed lookups avoid per-domain shell/grep/sed pipelines.
resolve_parse_previous_cache() {
    local cache_file="$1"
    local flat_output="$2"

    : > "$flat_output"
    [ -f "$cache_file" ] || return 0
    LC_ALL=C awk "$EGM_AWK_IPV4"'
        { buf = (NR > 1 ? buf "\n" : "") $0 }
        END {
            while (match(buf, /"name"[[:space:]]*:[[:space:]]*"[^"]*"[[:space:]]*,[[:space:]]*"addresses"[[:space:]]*:[[:space:]]*\[[^]]*\]/)) {
                rec = substr(buf, RSTART, RLENGTH)
                buf = substr(buf, RSTART + RLENGTH)
                sub(/^"name"[[:space:]]*:[[:space:]]*"/, "", rec)
                name = rec
                sub(/".*/, "", name)
                addrs = rec
                sub(/^[^[]*\[/, "", addrs)
                sub(/\].*/, "", addrs)
                n = split(addrs, arr, ",")
                for (i = 1; i <= n; i++) {
                    val = arr[i]
                    gsub(/^[[:space:]]*"|"[[:space:]]*$/, "", val)
                    if (val != "" && egm_ipv4(val) != "") {
                        key = name "\t" val
                        if (!(key in seen)) {
                            seen[key] = 1
                            print key
                        }
                    }
                }
            }
        }
    ' "$cache_file" | LC_ALL=C sort -u > "$flat_output"
}

resolve_dns_reachable() {
    local probe_domain="${EGRESS_MANAGER_RESOLVE_PROBE_DOMAIN:-}"

    if [ -n "$probe_domain" ]; then
        resolveip -4 -t 2 "$probe_domain" >/dev/null 2>&1
        return $?
    fi
    resolveip -4 -t 2 a.root-servers.net >/dev/null 2>&1 || \
        resolveip -4 -t 2 b.root-servers.net >/dev/null 2>&1
}

resolve_worker() {
    local input_file="$1"
    local flat_cache="$2"
    local prefix="$3"
    local domain
    local error
    local escaped_domain
    local consec_fail=0
    local dns_down=0
    local fail_limit="${EGRESS_MANAGER_RESOLVE_CIRCUIT_THRESHOLD:-5}"

    case "$fail_limit" in ''|*[!0-9]*) fail_limit=5 ;; esac
    [ "$fail_limit" -gt 0 ] || fail_limit=5

    : > "${prefix}.obj"
    : > "${prefix}.mat"
    : > "${prefix}.err"

    while IFS= read -r domain || [ -n "$domain" ]; do
        [ -n "$domain" ] || continue
        if ! validate_domain "$domain"; then
            printf '%s\tinvalid domain\n' "$domain" >> "${prefix}.err"
            continue
        fi
        error=""
        : > "${prefix}.cur"
        if [ "$dns_down" -eq 1 ]; then
            error="DNS lookup failed"
        elif resolveip -4 -t 5 "$domain" > "${prefix}.raw" 2>/dev/null; then
            consec_fail=0
            LC_ALL=C awk "$EGM_AWK_IPV4"'
                {
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "")
                    if ($0 != "" && egm_ipv4($0) != "") print $0
                }
            ' "${prefix}.raw" | LC_ALL=C sort -u > "${prefix}.cur"
            if [ ! -s "${prefix}.cur" ]; then
                error="no IPv4 A records"
            fi
        else
            error="DNS lookup failed"
            consec_fail=$((consec_fail + 1))
            if [ "$consec_fail" -ge "$fail_limit" ]; then
                if resolve_dns_reachable; then
                    consec_fail=0
                else
                    dns_down=1
                    log_msg warn "resolve.sh: local DNS unreachable after $consec_fail consecutive failures; falling back to cache"
                fi
            fi
        fi

        if [ -n "$error" ]; then
            if [ -s "$flat_cache" ]; then
                awk -F '\t' -v d="$domain" '$1 == d { print $2 }' \
                    "$flat_cache" > "${prefix}.cur"
            else
                : > "${prefix}.cur"
            fi
            printf '%s\t%s\n' "$domain" "$error" >> "${prefix}.err"
        fi

        escaped_domain=$(json_escape "$domain")
        LC_ALL=C awk -v dom="$escaped_domain" -v mat="${prefix}.mat" "$EGM_AWK_IPV4"'
            BEGIN { printf "{\"name\":\"%s\",\"addresses\":[", dom; first = 1 }
            NF {
                addr = $1
                norm = egm_ipv4(addr)
                if (norm == "") next
                if (!first) printf ","
                first = 0
                printf "\"%s\"", addr
                print norm >> mat
            }
            END { printf "]}\n" }
        ' "${prefix}.cur" >> "${prefix}.obj"
    done < "$input_file"
}

resolve_domains() {
    local domains_file="$1"
    local previous_cache="$2"
    local cache_output="$3"
    local materialized_output="$4"
    local errors_output="$5"
    local work_dir
    local flat_cache
    local first
    local object
    local rc
    local usable=1
    local max_jobs="${EGRESS_MANAGER_RESOLVE_JOBS:-4}"
    local total=0
    local workers=0
    local w=1

    case "$max_jobs" in ''|*[!0-9]*) max_jobs=4 ;; esac
    [ "$max_jobs" -gt 0 ] || max_jobs=4

    [ -f "$domains_file" ] || return 1
    work_dir=$(mktemp -d) || return 1
    flat_cache="$work_dir/cache.flat"
    : > "$work_dir/objects"
    : > "$work_dir/materialized"
    : > "$work_dir/errors"

    resolve_parse_previous_cache "$previous_cache" "$flat_cache"

    total=$(awk 'NF { n++ } END { print n + 0 }' "$domains_file")
    if [ "$total" -gt 0 ]; then
        workers="$max_jobs"
        [ "$total" -ge "$workers" ] || workers="$total"
        awk -v total="$total" -v workers="$workers" -v dir="$work_dir" '
            BEGIN { chunk = int((total + workers - 1) / workers); prev_w = 0 }
            NF {
                idx++
                w = int((idx - 1) / chunk) + 1
                if (w > workers) w = workers
                if (prev_w > 0 && w != prev_w) close(dir "/worker." prev_w ".in")
                prev_w = w
                print $0 >> (dir "/worker." w ".in")
            }
            END {
                if (prev_w > 0) close(dir "/worker." prev_w ".in")
            }
        ' "$domains_file"

        w=1
        while [ "$w" -le "$workers" ]; do
            if [ -f "$work_dir/worker.$w.in" ]; then
                # Close inherited update lock fd 8 so resolveip children never hold it.
                resolve_worker "$work_dir/worker.$w.in" "$flat_cache" \
                    "$work_dir/worker.$w" 8>&- &
            fi
            w=$((w + 1))
        done
        wait

        w=1
        while [ "$w" -le "$workers" ]; do
            [ -s "$work_dir/worker.$w.obj" ] && cat "$work_dir/worker.$w.obj" >> "$work_dir/objects"
            [ -s "$work_dir/worker.$w.mat" ] && cat "$work_dir/worker.$w.mat" >> "$work_dir/materialized"
            [ -s "$work_dir/worker.$w.err" ] && cat "$work_dir/worker.$w.err" >> "$work_dir/errors"
            w=$((w + 1))
        done
    fi

    # One sort instead of a grep per address keeps big Lists linear.
    sort -u "$work_dir/materialized" > "$work_dir/materialized.tmp" && \
        mv -f "$work_dir/materialized.tmp" "$work_dir/materialized"

    {
        printf '{"domains":[\n'
        first=1
        while IFS= read -r object; do
            [ -n "$object" ] || continue
            [ "$first" = "1" ] || printf ',\n'
            first=0
            printf '%s' "$object"
        done < "$work_dir/objects"
        printf '\n]}\n'
    } > "$work_dir/cache"

    [ -s "$work_dir/materialized" ] || usable=0
    mkdir -p "${cache_output%/*}" "${materialized_output%/*}" "${errors_output%/*}" || {
        rm -rf "$work_dir"
        return 1
    }
    mv -f "$work_dir/cache" "$cache_output" && \
        mv -f "$work_dir/materialized" "$materialized_output" && \
        mv -f "$work_dir/errors" "$errors_output"
    rc=$?
    rm -rf "$work_dir"
    [ "$rc" -eq 0 ] && [ "$usable" -eq 1 ] || return 1
    return "$rc"
}

if [ "${0##*/}" = "resolve.sh" ] && [ "$#" -gt 0 ]; then
    printf 'resolve.sh is a library\n' >&2
    exit 2
fi
