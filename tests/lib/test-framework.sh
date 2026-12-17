#!/bin/bash
# test-framework.sh - Shared test framework for egress-manager app tests
# Provides: PASS/FAIL output, assertions, setup/teardown, summary

# Colors (disabled if not a terminal)
if [ -t 1 ]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[0;33m'
    CYAN='\033[0;36m'
    BOLD='\033[1m'
    NC='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    CYAN=''
    BOLD=''
    NC=''
fi

# Global counters
if [ -z "${TEST_FRAMEWORK_INITIALIZED:-}" ]; then
    TESTS_RUN=0
    TESTS_PASSED=0
    TESTS_FAILED=0
    TESTS_SKIPPED=0
    _CURRENT_SUITE=""
    _FAILED_TESTS=()
    TEST_FRAMEWORK_INITIALIZED=1
fi

# Start a test suite
suite_start() {
    local name="$1"
    _CURRENT_SUITE="$name"
    echo ""
    echo -e "${CYAN}${BOLD}═══ Suite: $name ═══${NC}"
}

# Record a passing test
pass() {
    local name="$1"
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${GREEN}✓ PASS${NC} $name"
}

# Record a failing test with details
fail() {
    local name="$1"
    local detail="${2:-}"
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    _FAILED_TESTS+=("$_CURRENT_SUITE :: $name${detail:+ — $detail}")
    echo -e "  ${RED}✗ FAIL${NC} $name"
    if [ -n "$detail" ]; then
        echo -e "         ${RED}Detail: $detail${NC}"
    fi
}

# Skip a test
skip() {
    local name="$1"
    local reason="${2:-}"
    TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
    echo -e "  ${YELLOW}⊘ SKIP${NC} $name${reason:+ ($reason)}"
}

# Assert that a command exits with 0
assert_success() {
    local name="$1"
    shift
    local output
    output=$("$@" 2>&1)
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        pass "$name"
    else
        fail "$name" "exit code=$rc, output=$output"
    fi
}

# Assert that a command exits non-zero
assert_failure() {
    local name="$1"
    shift
    local output
    output=$("$@" 2>&1)
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        pass "$name"
    else
        fail "$name" "expected non-zero exit, got rc=$rc, output=$output"
    fi
}

# Assert that a command outputs an expected value
assert_output() {
    local name="$1"
    local expected="$2"
    shift 2
    local actual
    actual=$("$@" 2>&1)
    if [ "$actual" = "$expected" ]; then
        pass "$name"
    else
        fail "$name" "expected='$expected', actual='$actual'"
    fi
}

# Assert that output contains a string
assert_output_contains() {
    local name="$1"
    local needle="$2"
    shift 2
    local actual
    actual=$("$@" 2>&1)
    if echo "$actual" | grep -qF "$needle"; then
        pass "$name"
    else
        fail "$name" "expected output to contain '$needle', got: '$actual'"
    fi
}

# Assert that output does NOT contain a string
assert_output_not_contains() {
    local name="$1"
    local needle="$2"
    shift 2
    local actual
    actual=$("$@" 2>&1)
    if echo "$actual" | grep -qF "$needle"; then
        fail "$name" "expected output NOT to contain '$needle', got: '$actual'"
    else
        pass "$name"
    fi
}

# Assert that a file exists
assert_file_exists() {
    local name="$1"
    local file="$2"
    if [ -f "$file" ]; then
        pass "$name"
    else
        fail "$name" "file not found: $file"
    fi
}

# Assert that a file does NOT exist
assert_file_not_exists() {
    local name="$1"
    local file="$2"
    if [ ! -f "$file" ]; then
        pass "$name"
    else
        fail "$name" "file unexpectedly exists: $file"
    fi
}

# Assert that a file contains a string
assert_file_contains() {
    local name="$1"
    local file="$2"
    local needle="$3"
    if [ ! -f "$file" ]; then
        fail "$name" "file not found: $file"
        return
    fi
    if grep -qF -- "$needle" "$file"; then
        pass "$name"
    else
        fail "$name" "expected '$needle' in $file"
    fi
}

# Assert that a file does NOT contain a string
assert_file_not_contains() {
    local name="$1"
    local file="$2"
    local needle="$3"
    if [ ! -f "$file" ]; then
        fail "$name" "file not found: $file"
        return
    fi
    if grep -qF -- "$needle" "$file"; then
        fail "$name" "unexpected '$needle' in $file"
    else
        pass "$name"
    fi
}

# Assert numeric equality
assert_equals() {
    local name="$1"
    local expected="$2"
    local actual="$3"
    if [ "$expected" = "$actual" ]; then
        pass "$name"
    else
        fail "$name" "expected='$expected', actual='$actual'"
    fi
}

# Assert string equality
assert_str_equals() {
    local name="$1"
    local expected="$2"
    local actual="$3"
    if [ "$expected" = "$actual" ]; then
        pass "$name"
    else
        fail "$name" "expected='$expected', actual='$actual'"
    fi
}

# Assert true
assert_true() {
    local name="$1"
    local actual="$2"
    if [ "$actual" = "0" ] || [ "$actual" = "true" ] || [ "$actual" = "1" ]; then
        pass "$name"
    else
        fail "$name" "expected true, got '$actual'"
    fi
}

# Assert false
assert_false() {
    local name="$1"
    local actual="$2"
    if [ "$actual" != "0" ] && [ "$actual" != "true" ] && [ "$actual" != "1" ]; then
        pass "$name"
    else
        fail "$name" "expected false, got '$actual'"
    fi
}

# Print final summary
print_summary() {
    echo ""
    echo -e "${BOLD}════════════════════════════════════════${NC}"
    echo -e "${BOLD}  TEST SUMMARY${NC}"
    echo -e "${BOLD}════════════════════════════════════════${NC}"
    echo -e "  Total:   $TESTS_RUN"
    echo -e "  ${GREEN}Passed:  $TESTS_PASSED${NC}"
    echo -e "  ${RED}Failed:  $TESTS_FAILED${NC}"
    echo -e "  ${YELLOW}Skipped: $TESTS_SKIPPED${NC}"

    if [ ${#_FAILED_TESTS[@]} -gt 0 ]; then
        echo ""
        echo -e "${RED}${BOLD}Failed tests:${NC}"
        for t in "${_FAILED_TESTS[@]}"; do
            echo -e "  ${RED}• $t${NC}"
        done
    fi

    echo -e "${BOLD}════════════════════════════════════════${NC}"

    if [ "$TESTS_FAILED" -gt 0 ]; then
        return 1
    fi
    return 0
}

# Setup: write a UCI config file
setup_uci_config() {
    cat > /etc/config/egress-manager << 'UCIEOF'
config global 'global'
    option enabled '1'
    option mark '0x1'
    option rt_table '100'
    option mark_rule_priority '10000'
    option reply_rule_priority '10001'
    option nft_table 'inet egress_manager'
    option set_name 'egress_manager_v4'
    list incoming_interface 'br-lan'
    option auto_update '1'
    option update_hour '4'
    option log_level 'info'

config list 'ru'
    option name 'Russian IPs'
    option type 'local'
    option path '/etc/egress-manager/fixtures/ru.zone'
    option enabled '1'
    list wan 'dummy0'

config list 'steam'
    option name 'Steam'
    option type 'inline'
    option enabled '1'
    list wan 'dummy0'
UCIEOF
}

# Setup: create a minimal UCI config with a remote list
setup_uci_config_with_remote() {
    cat > /etc/config/egress-manager << 'UCIEOF'
config global 'global'
    option enabled '1'
    option mark '0x1'
    option rt_table '100'
    option mark_rule_priority '10000'
    option reply_rule_priority '10001'
    option nft_table 'inet egress_manager'
    option set_name 'egress_manager_v4'
    list incoming_interface 'br-lan'
    option auto_update '1'
    option update_hour '4'
    option log_level 'info'

config list 'remote_list'
    option name 'Remote Test'
    option type 'remote'
    option url 'https://example.com/remote.zone'
    option enabled '1'
    list wan 'dummy0'
UCIEOF
}

# Setup: create a disabled UCI config
setup_uci_config_disabled() {
    cat > /etc/config/egress-manager << 'UCIEOF'
config global 'global'
    option enabled '0'
    option mark '0x1'
    option rt_table '100'
    option mark_rule_priority '10000'
    option reply_rule_priority '10001'
    option nft_table 'inet egress_manager'
    option set_name 'egress_manager_v4'
    list incoming_interface 'br-lan'
    option auto_update '1'
    option update_hour '4'
    option log_level 'info'

config list 'ru'
    option name 'Russian IPs'
    option type 'local'
    option path '/etc/egress-manager/fixtures/ru.zone'
    option enabled '1'
    list wan 'dummy0'
UCIEOF
}

# Setup: create network interfaces for apply/cleanup tests
setup_network_interfaces() {
    ip link add dummy0 type dummy 2>/dev/null || true
    ip link set dummy0 up 2>/dev/null || true
    ip addr add 192.168.1.2/24 dev dummy0 2>/dev/null || true
    ip route add default via 192.168.1.1 dev dummy0 metric 4242 2>/dev/null || true
    ip link add br-lan type dummy 2>/dev/null || true
    ip link set br-lan up 2>/dev/null || true
}

# Teardown: remove network interfaces
teardown_network_interfaces() {
    ip link del dummy0 2>/dev/null || true
    ip link del br-lan 2>/dev/null || true
    ip link del wg0 2>/dev/null || true
}

# Setup: copy steam zone to lists dir
setup_steam_list() {
    mkdir -p /etc/egress-manager/lists
    cp /etc/egress-manager/fixtures/steam.zone /etc/egress-manager/lists/steam.zone
}

# Teardown: clean up lists dir
teardown_lists() {
    rm -rf /etc/egress-manager/lists/*
}

# Teardown: clean up state file
teardown_state() {
    rm -f /etc/egress-manager/state.json
}

# Teardown: clean up nft rules
teardown_nft() {
    nft delete table inet egress_manager 2>/dev/null || true
}

# Teardown: clean up ip rules
teardown_ip_rules() {
    local rules
    local previous_rules=""

    while rules=$(ip rule list priority 10000 2>/dev/null) && [ -n "$rules" ]; do
        [ "$rules" != "$previous_rules" ] || break
        previous_rules="$rules"
        ip rule del priority 10000 fwmark 0x1 table 100 2>/dev/null || break
    done

    previous_rules=""
    while rules=$(ip rule list 2>/dev/null); do
        printf '%s\n' "$rules" | awk '
            {
                mark_ok = 0
                table_ok = 0
                for (i = 1; i <= NF; i++) {
                    if ($i == "fwmark") {
                        split($(i + 1), parts, "/")
                        mark_ok = (parts[1] == "0x1")
                    }
                    if (($i == "lookup" || $i == "table") && $(i + 1) == "100")
                        table_ok = 1
                }
                if (mark_ok && table_ok)
                    found = 1
            }
            END { exit(found ? 0 : 1) }
        ' || break
        [ "$rules" != "$previous_rules" ] || break
        previous_rules="$rules"
        ip rule del fwmark 0x1 table 100 2>/dev/null || break
    done

    previous_rules=""
    while rules=$(ip rule list priority 10001 2>/dev/null) && [ -n "$rules" ]; do
        [ "$rules" != "$previous_rules" ] || break
        previous_rules="$rules"
        ip rule del priority 10001 2>/dev/null || break
    done
    ip route flush table 100 2>/dev/null || true
}
