#!/bin/sh
# SPDX-License-Identifier: MIT
# source.sh - Source storage and strict IP/domain normalization.

COMMON_SH="${EGRESS_MANAGER_COMMON_SH:-/usr/lib/egress-manager/common.sh}"
if ! command -v normalize_ipv4_entry >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$COMMON_SH"
fi

SOURCES_DIR="${EGRESS_MANAGER_SOURCES_DIR:-/etc/egress-manager/sources}"
DOWNLOADS_DIR="${EGRESS_MANAGER_DOWNLOADS_DIR:-/etc/egress-manager/downloads}"
LEGACY_LISTS_DIR="${EGRESS_MANAGER_LISTS_DIR:-${LISTS_DIR:-/etc/egress-manager/lists}}"

source_path() {
    local list_id="$1"
    local source_type="$2"
    local current
    local legacy

    validate_uci_id "$list_id" || return 1
    case "$source_type" in
        inline)
            current="$SOURCES_DIR/${list_id}.source"
            legacy="$LEGACY_LISTS_DIR/${list_id}.zone"
            if [ -f "$current" ] || [ ! -f "$legacy" ]; then
                printf '%s' "$current"
            else
                printf '%s' "$legacy"
            fi
            ;;
        remote)
            printf '%s/%s.source' "$DOWNLOADS_DIR" "$list_id"
            ;;
        local)
            uci_get "$list_id" "path" ""
            ;;
        *) return 1 ;;
    esac
}

canonical_domain() {
    local domain="$1"

    case "$domain" in *.) domain="${domain%.}" ;; esac
    LC_ALL=C printf '%s' "$domain" | tr '[:upper:]' '[:lower:]'
}

validate_domain() {
    local input="$1"
    local domain
    local length

    domain=$(canonical_domain "$input")
    [ -n "$domain" ] || return 1
    length=${#domain}
    [ "$length" -le 253 ] || return 1
    case "$domain" in
        *[!a-z0-9.-]*|.*|*.) return 1 ;;
    esac
    normalize_ipv4_entry "$domain" >/dev/null 2>&1 && return 1

    LC_ALL=C awk -v value="$domain" '
        BEGIN {
            count = split(value, labels, ".")
            if (count < 1) exit 1
            for (i = 1; i <= count; i++) {
                label = labels[i]
                if (length(label) < 1 || length(label) > 63) exit 1
                if (label !~ /^[a-z0-9-]+$/) exit 1
                if (substr(label, 1, 1) == "-" || substr(label, length(label), 1) == "-") exit 1
            }
            exit 0
        }
    '
}

source_publish_normalized() {
    local work_file="$1"
    local output_file="$2"

    [ -s "$work_file" ] || return 1
    mkdir -p "${output_file%/*}" || return 1
    mv -f "$work_file" "$output_file"
}

# Mirrors validate_domain for the single-pass source normalizer.
SOURCE_AWK_DOMAIN='
function egm_domain(token,    labels, count, i) {
    token = tolower(token)
    sub(/\.$/, "", token)
    if (token == "" || length(token) > 253 || token ~ /[^a-z0-9.-]/) return ""
    if (egm_ipv4(token) != "") return ""
    count = split(token, labels, ".")
    for (i = 1; i <= count; i++)
        if (length(labels[i]) < 1 || length(labels[i]) > 63 || labels[i] ~ /^-|-$/) return ""
    return token
}
'

# Canonicalize and deduplicate (first-seen order) every valid token. Invalid
# tokens are skipped; up to 20 are reported to the optional errors file.
source_normalize() {
    local kind="$1"
    local input_file="$2"
    local output_file="$3"
    local errors_file="${4:-}"
    local work_file

    [ -f "$input_file" ] || return 1
    work_file=$(mktemp) || return 1
    if ! LC_ALL=C awk -v kind="$kind" -v errors="$errors_file" \
        "$EGM_AWK_IPV4$SOURCE_AWK_DOMAIN"'
        {
            count_fields = split(egm_strip($0), tokens, /[[:space:]]+/)
            for (i = 1; i <= count_fields; i++) {
                if (tokens[i] == "") continue
                value = kind == "domain" ? egm_domain(tokens[i]) : egm_ipv4(tokens[i])
                if (value == "") {
                    invalid++
                    if (errors != "" && invalid <= 20) {
                        # Sanitize non-printable bytes before recording skipped tokens in status output.
                        gsub(/[^[:print:]]/, "?", tokens[i])
                        printf "%s\tinvalid %s entry skipped\n", tokens[i], kind > errors
                    }
                    continue
                }
                if (!(value in seen)) {
                    seen[value] = 1
                    print value
                }
            }
        }
        END {
            if (errors != "" && invalid > 20)
                printf "%d more\tinvalid %s entries skipped\n", invalid - 20, kind > errors
        }
    ' "$input_file" > "$work_file"; then
        rm -f "$work_file"
        return 1
    fi
    if ! source_publish_normalized "$work_file" "$output_file"; then
        rm -f "$work_file"
        return 1
    fi
}

normalize_domain_source() {
    source_normalize domain "$@"
}

normalize_ip_source() {
    source_normalize ip "$@"
}

if [ "${0##*/}" = "source.sh" ] && [ "$#" -gt 0 ]; then
    printf 'source.sh is a library\n' >&2
    exit 2
fi
