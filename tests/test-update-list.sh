#!/bin/bash
# Acquisition/materialization contract for all List source/content combinations.

TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"

suite_start "atomic List updates"

PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
LIB_DIR="$PROJECT_DIR/openwrt-packages/net/egress-manager/files/usr/lib/egress-manager"
UPDATE_SH="$LIB_DIR/update.sh"
APPLY_SH="$LIB_DIR/apply.sh"
assert_file_exists "List update coordinator exists" "$UPDATE_SH"
if [ ! -f "$UPDATE_SH" ]; then
    [ "$TESTS_FAILED" -eq 0 ]
    exit $?
fi
assert_file_contains "routing apply reconciles missing materializations through updater" \
    "$APPLY_SH" 'EGRESS_MANAGER_UPDATE_SH'
assert_file_contains "routing apply consumes materialized zones" "$APPLY_SH" \
    'MATERIALIZED_DIR/${list_id}.zone'

UPDATE_TEST_DIR=$(mktemp -d)
ORIGINAL_PATH="$PATH"
ORIGINAL_UCI_CONFIG_DIR="${UCI_CONFIG_DIR:-}"
export PATH="$UPDATE_TEST_DIR/bin:$PROJECT_DIR/tests/mocks:$PATH"
export UCI_CONFIG_DIR="$UPDATE_TEST_DIR/config"
export EGRESS_MANAGER_COMMON_SH="$LIB_DIR/common.sh"
export EGRESS_MANAGER_SOURCE_SH="$LIB_DIR/source.sh"
export EGRESS_MANAGER_RESOLVE_SH="$LIB_DIR/resolve.sh"
export EGRESS_MANAGER_SOURCES_DIR="$UPDATE_TEST_DIR/sources"
export EGRESS_MANAGER_DOWNLOADS_DIR="$UPDATE_TEST_DIR/downloads"
export EGRESS_MANAGER_MATERIALIZED_DIR="$UPDATE_TEST_DIR/materialized"
export EGRESS_MANAGER_DOMAIN_CACHE_DIR="$UPDATE_TEST_DIR/cache"
export EGRESS_MANAGER_LIST_STATUS_DIR="$UPDATE_TEST_DIR/status"
export EGRESS_MANAGER_LISTS_DIR="$UPDATE_TEST_DIR/legacy"
export EGRESS_MANAGER_UPDATE_LOCK_FILE="$UPDATE_TEST_DIR/update.lock"
export EGRESS_MANAGER_EGRESS_STATE_FILE="$UPDATE_TEST_DIR/egresses.json"
export EGRESS_MANAGER_GROUP_STATE_FILE="$UPDATE_TEST_DIR/groups.json"
export EGRESS_MANAGER_PROBE_LOCK_PREFIX="$UPDATE_TEST_DIR/probe"
export EGRESS_MANAGER_IP_BIN="$UPDATE_TEST_DIR/bin/ip"
export EGRESS_MANAGER_TEST_CURL_LOG="$UPDATE_TEST_DIR/curl.log"
mkdir -p "$UPDATE_TEST_DIR/bin" "$UCI_CONFIG_DIR" "$UPDATE_TEST_DIR/external" \
    "$UPDATE_TEST_DIR/remote" "$EGRESS_MANAGER_SOURCES_DIR" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR" "$EGRESS_MANAGER_MATERIALIZED_DIR" \
    "$EGRESS_MANAGER_DOMAIN_CACHE_DIR" "$EGRESS_MANAGER_LIST_STATUS_DIR" \
    "$EGRESS_MANAGER_LISTS_DIR"

cleanup_update_test() {
    rm -rf "$UPDATE_TEST_DIR"
    PATH="$ORIGINAL_PATH"
    export PATH
    if [ -n "$ORIGINAL_UCI_CONFIG_DIR" ]; then
        UCI_CONFIG_DIR="$ORIGINAL_UCI_CONFIG_DIR"
        export UCI_CONFIG_DIR
    else
        unset UCI_CONFIG_DIR
    fi
    unset EGRESS_MANAGER_UPDATE_LOCK_FILE EGRESS_MANAGER_EGRESS_STATE_FILE \
        EGRESS_MANAGER_GROUP_STATE_FILE EGRESS_MANAGER_PROBE_LOCK_PREFIX \
        EGRESS_MANAGER_IP_BIN EGRESS_MANAGER_TEST_CURL_LOG
}
trap cleanup_update_test EXIT

cat > "$UPDATE_TEST_DIR/bin/ip" <<'EOF'
#!/bin/sh
case "$*" in
    "-o link show dev dev_default")
        echo '2: dev_default: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 state UP'
        exit 0
        ;;
    "-4 route show default dev dev_default")
        echo 'default via 192.0.2.1 dev dev_default'
        exit 0
        ;;
    *) exit 0 ;;
esac
EOF
cat > "$UPDATE_TEST_DIR/bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$EGRESS_MANAGER_TEST_CURL_LOG"
output=""
url=""
iface=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --output|-o) output="$2"; shift 2 ;;
        --interface) iface="$2"; shift 2 ;;
        http://*|https://*) url="$1"; shift ;;
        *) shift ;;
    esac
done
case "$url" in
    https://lists.test/ip) cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/ip.source" "$output" ;;
    https://lists.test/domain) cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/domain.source" "$output" ;;
    https://lists.test/json) cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/json.source" "$output" ;;
    https://lists.test/json-missing) cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/json-missing.source" "$output" ;;
    https://lists.test/steam-json) cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/steam-json.source" "$output" ;;
    https://lists.test/fallback-only)
        if [ "$iface" = "dev_default" ]; then
            cp "$EGRESS_MANAGER_TEST_REMOTE_DIR/ip.source" "$output"
        else
            printf 'curl: (7) Failed to connect via main table\n' >&2
            exit 7
        fi
        ;;
    https://lists.test/fail)
        printf 'curl: (22) HTTP 503 Service Unavailable\n' >&2
        exit 22
        ;;
    *) exit 22 ;;
esac
EOF
chmod +x "$UPDATE_TEST_DIR/bin/ip" "$UPDATE_TEST_DIR/bin/curl"

cat > "$UPDATE_TEST_DIR/bin/jsonfilter" <<'EOF'
#!/bin/sh
input=""
expression=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -i) input="$2"; shift 2 ;;
        -e) expression="$2"; shift 2 ;;
        *) shift ;;
    esac
done
case "$expression" in
    '@.ru.msk[*]')
        sed -n 's/.*"msk"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p' "$input" |
            tr ',' '\n' | sed 's/^[[:space:]" ]*//; s/[[:space:]" ]*$//'
        ;;
    '@.response.servers[*].host')
        sed -n 's/.*"host"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$input"
        ;;
    '@.response.servers[@.type="SteamCache"].host')
        sed -n '/"type"[[:space:]]*:[[:space:]]*"SteamCache"/s/.*"host"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$input"
        ;;
    '@.response.missing[*].host')
        :
        ;;
    '@.egresses["'*'"].'*|'@.groups["'*'"].'*)
        if command -v jq >/dev/null 2>&1; then
            jq -r "${expression#@} // empty" "$input"
        else
            rest="${expression#*\"}"
            id="${rest%%\"*}"
            field="${expression##*.}"
            sed -n "s/.*\"$id\"[[:space:]]*:[[:space:]]*{[^}]*\"$field\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$input" |
                head -1
        fi
        ;;
    '@.egresses.'*'.'*|'@.groups.'*'.'*)
        if command -v jq >/dev/null 2>&1; then
            jq -r "${expression#@} // empty" "$input"
        else
            rest="${expression#@.}"
            section="${rest#*.}"
            id="${section%%.*}"
            field="${section#*.}"
            sed -n "s/.*\"$id\"[[:space:]]*:[[:space:]]*{[^}]*\"$field\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$input" |
                head -1
        fi
        ;;
    @.*)
        key=${expression#@.}
        sed -n "s/.*\"$key\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$input" |
            head -1
        ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$UPDATE_TEST_DIR/bin/jsonfilter"
export EGRESS_MANAGER_TEST_REMOTE_DIR="$UPDATE_TEST_DIR/remote"

cat > "$EGRESS_MANAGER_SOURCES_DIR/inline_ip.source" <<'EOF'
192.0.2.1
198.51.100.0/24
EOF
cat > "$UPDATE_TEST_DIR/external/local-ip.source" <<'EOF'
203.0.113.5
EOF
cat > "$UPDATE_TEST_DIR/remote/ip.source" <<'EOF'
100.64.0.0/10
EOF
cat > "$EGRESS_MANAGER_SOURCES_DIR/inline_domain.source" <<'EOF'
multi.example
failed.example
EOF
cat > "$UPDATE_TEST_DIR/external/local-domain.source" <<'EOF'
changed.example
EOF
cat > "$UPDATE_TEST_DIR/remote/domain.source" <<'EOF'
multi.example
EOF
cat > "$EGRESS_MANAGER_SOURCES_DIR/inline_json.source" <<'EOF'
{"ru":{"msk":["192.0.2.10","198.51.100.0/24"]}}
EOF
cat > "$UPDATE_TEST_DIR/external/local-json.source" <<'EOF'
{"ru":{"msk":["203.0.113.10"]}}
EOF
cat > "$UPDATE_TEST_DIR/remote/json.source" <<'EOF'
{"ru":{"msk":["100.64.1.0/24"]}}
EOF
cat > "$UPDATE_TEST_DIR/remote/json-missing.source" <<'EOF'
{"ru":{"spb":["192.0.2.99"]}}
EOF
cat > "$UPDATE_TEST_DIR/remote/steam-json.source" <<'EOF'
{"response":{"servers":[
{"type":"SteamCache","host":"multi.example"},
{"type":"CDN","host":"changed.example"}
]}}
EOF
cat > "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/inline_domain.json" <<'EOF'
{"domains":[
{"name":"failed.example","addresses":["203.0.113.30","203.0.113.31"]}
]}
EOF

cat > "$UCI_CONFIG_DIR/egress-manager" <<UCIEOF
config global 'global'
    option default_group 'default'
config egress 'dl_offline'
    option enabled '1'
    option network 'net_dl_offline'
config egress 'dl_default'
    option enabled '1'
    option network 'net_default'
config list 'inline_ip'
    option enabled '1'
    option source_type 'inline'
    option content_type 'ip'
config list 'local_ip'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$UPDATE_TEST_DIR/external/local-ip.source'
config list 'remote_ip'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/ip'
config list 'inline_domain'
    option enabled '1'
    option source_type 'inline'
    option content_type 'domain'
config list 'local_domain'
    option enabled '1'
    option source_type 'local'
    option content_type 'domain'
    option path '$UPDATE_TEST_DIR/external/local-domain.source'
config list 'remote_domain'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/domain'
config list 'inline_json'
    option enabled '1'
    option source_type 'inline'
    option content_type 'ip'
    list json_key 'ru'
    list json_key 'msk'
config list 'local_json'
    option enabled '1'
    option source_type 'local'
    option content_type 'ip'
    option path '$UPDATE_TEST_DIR/external/local-json.source'
    list json_key 'ru'
    list json_key 'msk'
config list 'remote_json'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/json'
    list json_key 'ru'
    list json_key 'msk'
config list 'remote_json_missing'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/json-missing'
    list json_key 'ru'
    list json_key 'msk'
config list 'remote_json_path'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/steam-json'
    option json_path 'response.servers[*].host'
config list 'remote_json_path_filtered'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/steam-json'
    option json_path '@.response.servers[@.type="SteamCache"].host'
config list 'remote_json_path_missing'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/steam-json'
    option json_path 'response.missing[*].host'
config list 'remote_failure'
    option enabled '1'
    option source_type 'remote'
    option content_type 'domain'
    option url 'https://lists.test/fail'
config list 'no_usable_domain'
    option enabled '1'
    option source_type 'inline'
    option content_type 'domain'
config list 'remote_dl_offline'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/ip'
    option download_egress 'dl_offline'
config list 'remote_default_fallback'
    option enabled '1'
    option source_type 'remote'
    option content_type 'ip'
    option url 'https://lists.test/fallback-only'
UCIEOF

: > "$EGRESS_MANAGER_TEST_CURL_LOG"

for id in inline_ip local_ip remote_ip inline_domain local_domain remote_domain \
    inline_json local_json remote_json remote_json_path remote_json_path_filtered; do
    assert_success "$id materializes successfully" "$UPDATE_SH" one "$id"
    assert_file_exists "$id publishes materialized IPv4 output" \
        "$EGRESS_MANAGER_MATERIALIZED_DIR/$id.zone"
    assert_file_exists "$id publishes runtime status" \
        "$EGRESS_MANAGER_LIST_STATUS_DIR/$id.json"
done
assert_file_contains "inline IP normalizes bare address" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.zone" '192.0.2.1/32'
assert_file_exists "inline IP writes SHA-256 fingerprint" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.fingerprint"
assert_true "fingerprint is a 64-character SHA-256 hex digest" \
    "$(grep -Eq '^[0-9a-f]{64}$' "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.fingerprint" && echo 1 || echo 0)"
: > "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.fingerprint"
assert_success "empty saved fingerprint triggers update instead of false match" \
    "$UPDATE_SH" changed-local
assert_true "re-materialization restores non-empty SHA-256 fingerprint" \
    "$(grep -Eq '^[0-9a-f]{64}$' "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.fingerprint" && echo 1 || echo 0)"
assert_file_contains "local IP source materializes" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/local_ip.zone" '203.0.113.5/32'
assert_file_contains "remote IP download materializes" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_ip.zone" '100.64.0.0/10'
assert_file_contains "remote download forces IPv4 with -4" \
    "$EGRESS_MANAGER_TEST_CURL_LOG" ' -4 '
assert_file_contains "inline JSON path materializes its selected array" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_json.zone" '192.0.2.10/32'
assert_file_contains "local JSON path materializes its selected array" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/local_json.zone" '203.0.113.10/32'
assert_file_contains "remote JSON path materializes its selected array" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json.zone" '100.64.1.0/24'
assert_file_contains "remote JSON path extracts object array fields" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path.zone" '192.0.2.10/32'
assert_file_contains "remote JSON path extracts all matching array objects" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path.zone" '198.51.100.20/32'
assert_file_contains "filtered JSON path keeps matching objects" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path_filtered.zone" '192.0.2.10/32'
assert_file_not_contains "filtered JSON path excludes non-matching objects" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path_filtered.zone" '198.51.100.20/32'
assert_file_contains "remote JSON source remains available for inspection" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_json.source" '"msk"'
assert_file_contains "domain update retains every fresh A record" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_domain.zone" '192.0.2.11/32'
assert_file_contains "partial domain failure retains every cached A record" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_domain.zone" '203.0.113.31/32'
assert_file_contains "partial domain failure reports degraded status" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/inline_domain.json" '"status":"degraded"'
assert_file_contains "domain status identifies exact failed domain" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/inline_domain.json" '"domain":"failed.example"'
assert_file_contains "domain error records its attempt time" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/inline_domain.json" '"attempt":"'
assert_file_contains "fully resolved domain source reports ok" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/local_domain.json" '"status":"ok"'
assert_file_exists "remote download is retained only after validation" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_domain.source"

printf 'old remote source\n' > "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_failure.source"
printf '198.51.100.77/32\n' > "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_failure.zone"
printf '{"domains":[]}\n' > "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/remote_failure.json"
REMOTE_SOURCE_BEFORE=$(cat "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_failure.source")
REMOTE_ZONE_BEFORE=$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_failure.zone")
REMOTE_CACHE_BEFORE=$(cat "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/remote_failure.json")
assert_failure "remote acquisition failure is reported" "$UPDATE_SH" one remote_failure
assert_str_equals "remote failure preserves last-known-good source" "$REMOTE_SOURCE_BEFORE" \
    "$(cat "$EGRESS_MANAGER_DOWNLOADS_DIR/remote_failure.source")"
assert_str_equals "remote failure preserves materialized routing input" "$REMOTE_ZONE_BEFORE" \
    "$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_failure.zone")"
assert_str_equals "remote failure preserves per-domain cache" "$REMOTE_CACHE_BEFORE" \
    "$(cat "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/remote_failure.json")"
assert_file_contains "remote failure records source error separately" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/remote_failure.json" '"status":"error"'
assert_file_contains "remote failure captures sanitized curl stderr detail" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/remote_failure.json" \
    '"source_error":"remote download failed: curl: (22) HTTP 503 Service Unavailable"'

# CRIT-03: offline download_egress fails fast without invoking curl, and main-table
# download failures fall back to the active default Group device.
cat > "$EGRESS_MANAGER_EGRESS_STATE_FILE" <<'EOF'
{"egresses":{"dl_offline":{"status":"offline","device":"dev_offline"},"dl_default":{"status":"online","device":"dev_default"}}}
EOF
cat > "$EGRESS_MANAGER_GROUP_STATE_FILE" <<'EOF'
{"groups":{"default":{"status":"online","egress":"dl_default","network":"net_default","device":"dev_default"}}}
EOF
: > "$EGRESS_MANAGER_TEST_CURL_LOG"
assert_failure "offline download_egress fails fast" "$UPDATE_SH" one remote_dl_offline
assert_file_contains "offline download_egress reports offline error" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/remote_dl_offline.json" \
    '"source_error":"download Egress is offline: dl_offline"'
assert_file_not_contains "offline download_egress skips curl invocation" \
    "$EGRESS_MANAGER_TEST_CURL_LOG" 'https://lists.test/ip'

: > "$EGRESS_MANAGER_TEST_CURL_LOG"
assert_success "remote download falls back to active default Group device" \
    "$UPDATE_SH" one remote_default_fallback
assert_file_contains "default Group fallback retries curl via default device" \
    "$EGRESS_MANAGER_TEST_CURL_LOG" '--interface dev_default'
assert_file_contains "default Group fallback materializes downloaded addresses" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_default_fallback.zone" '100.64.0.0/10'

printf '198.51.100.88/32\n' > "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_missing.zone"
JSON_MISSING_BEFORE=$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_missing.zone")
assert_failure "missing JSON key path is reported" \
    "$UPDATE_SH" one remote_json_missing
assert_str_equals "missing JSON key path preserves materialized routing input" \
    "$JSON_MISSING_BEFORE" \
    "$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_missing.zone")"
assert_file_contains "missing JSON key path records source error" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/remote_json_missing.json" \
    '"source_error":"invalid JSON source or key path"'

printf '198.51.100.89/32\n' > "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path_missing.zone"
JSON_PATH_MISSING_BEFORE=$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path_missing.zone")
assert_failure "missing JSON path is reported" \
    "$UPDATE_SH" one remote_json_path_missing
assert_str_equals "missing JSON path preserves materialized routing input" \
    "$JSON_PATH_MISSING_BEFORE" \
    "$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/remote_json_path_missing.zone")"
assert_file_contains "missing JSON path records source error" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/remote_json_path_missing.json" \
    '"source_error":"invalid JSON source or path"'

printf 'never.example\n' > "$EGRESS_MANAGER_SOURCES_DIR/no_usable_domain.source"
printf '192.0.2.200/32\n' > "$EGRESS_MANAGER_MATERIALIZED_DIR/no_usable_domain.zone"
NO_USABLE_BEFORE=$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/no_usable_domain.zone")
assert_failure "domain update with no current or cached address reports error" \
    "$UPDATE_SH" one no_usable_domain
assert_str_equals "failed empty materialization keeps prior routing input" "$NO_USABLE_BEFORE" \
    "$(cat "$EGRESS_MANAGER_MATERIALIZED_DIR/no_usable_domain.zone")"
assert_file_contains "empty domain update records error status" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/no_usable_domain.json" '"status":"error"'

# A deleted List's runtime and inline source files must not survive for a new List reusing its id.
printf '198.51.100.99/32\n' > "$EGRESS_MANAGER_MATERIALIZED_DIR/deleted_list.zone"
printf '{}\n' > "$EGRESS_MANAGER_LIST_STATUS_DIR/deleted_list.json"
printf '{}\n' > "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/deleted_list.json"
printf 'x\n' > "$EGRESS_MANAGER_DOWNLOADS_DIR/deleted_list.source"
printf '198.51.100.99/32\n' > "$EGRESS_MANAGER_SOURCES_DIR/deleted_list.source"
"$UPDATE_SH" all >/dev/null 2>&1
for file in "$EGRESS_MANAGER_MATERIALIZED_DIR/deleted_list.zone" \
    "$EGRESS_MANAGER_LIST_STATUS_DIR/deleted_list.json" \
    "$EGRESS_MANAGER_DOMAIN_CACHE_DIR/deleted_list.json" \
    "$EGRESS_MANAGER_DOWNLOADS_DIR/deleted_list.source" \
    "$EGRESS_MANAGER_SOURCES_DIR/deleted_list.source"; do
    assert_failure "removed List file is pruned: ${file##*/}" test -e "$file"
done
assert_file_exists "configured List files survive pruning" \
    "$EGRESS_MANAGER_MATERIALIZED_DIR/inline_ip.zone"
assert_file_exists "configured inline source survives pruning" \
    "$EGRESS_MANAGER_SOURCES_DIR/inline_ip.source"

assert_file_not_contains "update coordinator never commits runtime state to UCI" \
    "$UPDATE_SH" 'uci_commit'
assert_file_not_contains "update coordinator never shells out to UCI commit" \
    "$UPDATE_SH" 'uci commit'

cleanup_update_test
trap - EXIT
[ "$TESTS_FAILED" -eq 0 ]
