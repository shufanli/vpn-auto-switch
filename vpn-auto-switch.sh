#!/bin/bash
# VPN Auto-Switch for Claude Code (Clash Verge / mihomo)
# Monitors api.anthropic.com connectivity and switches mihomo nodes on timeout.
# Also supports switching between Clash Verge profiles.
#
# Requirements: curl, python3, Clash Verge Rev (mihomo core)
#
# Usage:
#   vpn-auto-switch.sh              # run in foreground
#   vpn-auto-switch.sh --daemon     # run as background daemon
#   vpn-auto-switch.sh --stop       # stop the daemon
#   vpn-auto-switch.sh --status     # show current status
#
# Environment variables (all optional, auto-detected if not set):
#   MIHOMO_API          — mihomo RESTful API address (default: auto-detect)
#   MIHOMO_SECRET       — mihomo API secret if configured
#   TEST_URL            — URL to test connectivity (default: https://api.anthropic.com)
#   TEST_TIMEOUT        — seconds per connectivity check (default: 8)
#   CHECK_INTERVAL      — seconds between checks (default: 15)
#   MAX_CONSECUTIVE_FAILS — failures before switching node (default: 2)
#   MAX_NODE_FAILS      — bad nodes before switching profile (default: 3)

set -uo pipefail

# ── Auto-detect Clash Verge data dir ────────────────────────────────────
detect_clash_verge_dir() {
    local candidates=(
        "$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"  # macOS
        "$HOME/.local/share/io.github.clash-verge-rev.clash-verge-rev"                 # Linux
        "${APPDATA:-/nonexistent}/io.github.clash-verge-rev.clash-verge-rev"           # Windows (Git Bash)
    )
    for d in "${candidates[@]}"; do
        if [[ -d "$d" ]]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

# ── Auto-detect mihomo API address ──────────────────────────────────────
detect_mihomo_api() {
    local dir="${CLASH_VERGE_DIR:-}"
    if [[ -z "$dir" ]]; then
        dir=$(detect_clash_verge_dir 2>/dev/null || true)
    fi

    if [[ -n "$dir" ]]; then
        # Grep external-controller from config files
        local port
        for f in "$dir/clash-verge.yaml" "$dir/verge.yaml" "$dir/config.yaml"; do
            if [[ -f "$f" ]]; then
                port=$(grep -m1 '^external-controller:' "$f" 2>/dev/null | sed 's/^external-controller:[[:space:]]*//' | tr -d "'" '"' || true)
                if [[ -n "$port" ]]; then
                    [[ "$port" != http* ]] && port="http://$port"
                    echo "$port"
                    return 0
                fi
            fi
        done
    fi

    # Fallback: try common ports
    for p in 9097 9090 7890; do
        if curl -sf -o /dev/null --max-time 1 "http://127.0.0.1:$p/version" 2>/dev/null; then
            echo "http://127.0.0.1:$p"
            return 0
        fi
    done

    echo "http://127.0.0.1:9090"
}

# ── Auto-detect profiles from profiles.yaml ─────────────────────────────
detect_profiles() {
    local pfile="${CLASH_VERGE_DIR}/profiles.yaml"
    [[ -f "$pfile" ]] || return 1

    # Parse profiles.yaml without pyyaml — extract remote profile uid/name pairs
    python3 -c "
import json, re, sys

text = open('${CLASH_VERGE_DIR}/profiles.yaml').read()

# Extract current uid
m = re.search(r'^current:\s*(\S+)', text, re.M)
current = m.group(1) if m else ''

# Split into item blocks (each starts with '- ')
blocks = re.split(r'\n(?=\s*- )', text)
uids, names = [], []
for block in blocks:
    uid_m = re.search(r'uid:\s*(\S+)', block)
    type_m = re.search(r'type:\s*(\S+)', block)
    name_m = re.search(r'name:\s*(.+)', block)
    if not uid_m or not type_m:
        continue
    if type_m.group(1) != 'remote':
        continue
    uid = uid_m.group(1)
    name = name_m.group(1).strip() if name_m else uid
    if uid == current:
        uids.insert(0, uid)
        names.insert(0, name)
    else:
        uids.append(uid)
        names.append(name)

if uids:
    print('UIDS=' + '|'.join(uids))
    print('NAMES=' + '|'.join(names))
" 2>/dev/null || true
}

# ── Config ──────────────────────────────────────────────────────────────
CLASH_VERGE_DIR="${CLASH_VERGE_DIR:-$(detect_clash_verge_dir 2>/dev/null || echo "")}"
MIHOMO_API="${MIHOMO_API:-$(detect_mihomo_api 2>/dev/null)}"
MIHOMO_SECRET="${MIHOMO_SECRET:-}"
TEST_URL="${TEST_URL:-https://api.anthropic.com}"
TEST_TIMEOUT="${TEST_TIMEOUT:-8}"
CHECK_INTERVAL="${CHECK_INTERVAL:-15}"
MAX_CONSECUTIVE_FAILS="${MAX_CONSECUTIVE_FAILS:-2}"
MAX_NODE_FAILS="${MAX_NODE_FAILS:-3}"

# Auto-detect profiles
PROFILES=()
PROFILE_NAMES=()
if [[ -n "$CLASH_VERGE_DIR" ]]; then
    _profile_info=$(detect_profiles)
    if [[ -n "$_profile_info" ]]; then
        IFS='|' read -ra PROFILES <<< "$(echo "$_profile_info" | grep '^UIDS=' | cut -d= -f2)"
        IFS='|' read -ra PROFILE_NAMES <<< "$(echo "$_profile_info" | grep '^NAMES=' | cut -d= -f2)"
    fi
fi

PIDFILE="/tmp/vpn-auto-switch.pid"
LOGFILE="/tmp/vpn-auto-switch.log"

# Build auth header if secret is set
AUTH_HEADER=""
if [[ -n "$MIHOMO_SECRET" ]]; then
    AUTH_HEADER="-H \"Authorization: Bearer $MIHOMO_SECRET\""
fi

# ── Helpers ─────────────────────────────────────────────────────────────
log() { echo "[$(date '+%H:%M:%S')] $*" >> "$LOGFILE"; }

api_get() {
    if [[ -n "$MIHOMO_SECRET" ]]; then
        curl -sf -H "Authorization: Bearer $MIHOMO_SECRET" "$1" 2>/dev/null
    else
        curl -sf "$1" 2>/dev/null
    fi
}

api_put() {
    if [[ -n "$MIHOMO_SECRET" ]]; then
        curl -sf -X PUT -H "Authorization: Bearer $MIHOMO_SECRET" -H 'Content-Type: application/json' "$@" 2>/dev/null
    else
        curl -sf -X PUT -H 'Content-Type: application/json' "$@" 2>/dev/null
    fi
}

urlencode() {
    python3 -c "import urllib.parse; print(urllib.parse.quote('$1', safe=''))"
}

get_current_group() {
    local groups
    groups=$(api_get "$MIHOMO_API/proxies" 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin)['proxies']
    for n,i in d.items():
        if i.get('type')=='Selector' and n not in ('GLOBAL',):
            print(n)
except: pass
" 2>/dev/null) || true
    echo "${groups:-GLOBAL}" | head -1
}

get_current_node() {
    local group="$1"
    local result
    result=$(api_get "$MIHOMO_API/proxies/$(urlencode "$group")" 2>/dev/null | python3 -c "
import json,sys
try: print(json.load(sys.stdin).get('now',''))
except: print('')
" 2>/dev/null) || true
    echo "${result:-unknown}"
}

get_usable_nodes() {
    local group="$1"
    api_get "$MIHOMO_API/proxies/$(urlencode "$group")" 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin)
    skip_keywords=['续费','剩余流量','重置流量','到期','账号','官网','套餐','过期',
                   '购买','群','频道','客服','DIRECT','REJECT','traffic','expire']
    for n in d.get('all',[]):
        if any(k.lower() in n.lower() for k in skip_keywords):
            continue
        print(n)
except: pass
" 2>/dev/null || true
}

switch_node() {
    local group="$1" node="$2"
    api_put "$MIHOMO_API/proxies/$(urlencode "$group")" \
        -d "{\"name\": \"$node\"}" >/dev/null 2>&1
}

test_node_delay() {
    local node="$1"
    local result
    result=$(api_get "$MIHOMO_API/proxies/$(urlencode "$node")/delay?timeout=5000&url=https://www.gstatic.com/generate_204" 2>/dev/null || echo '{}')
    python3 -c "
import json
try: print(json.loads('''$result''').get('delay', 0))
except: print(0)
" 2>/dev/null || echo 0
}

test_anthropic() {
    local http_code
    http_code=$(curl -o /dev/null -s -w '%{http_code}' --max-time "$TEST_TIMEOUT" "$TEST_URL" 2>/dev/null) || true
    # 000 = network timeout/error, 403 = IP blocked by Anthropic
    [[ "$http_code" != "000" && "$http_code" != "403" && -n "$http_code" ]]
}

switch_profile() {
    local target_uid="$1"
    log "Switching Clash Verge profile to $target_uid ..."
    local pfile="${CLASH_VERGE_DIR}/profiles.yaml"
    if [[ "$(uname)" == "Darwin" ]]; then
        sed -i '' "s/^current: .*/current: $target_uid/" "$pfile"
    else
        sed -i "s/^current: .*/current: $target_uid/" "$pfile"
    fi
    api_put "$MIHOMO_API/restart" >/dev/null 2>&1 || true
    sleep 3
}

find_next_working_node() {
    local group="$1" current="$2" tried_str="$3"
    local nodes
    nodes=$(get_usable_nodes "$group")

    while IFS= read -r node; do
        [[ -z "$node" || "$node" == "$current" ]] && continue
        if echo "$tried_str" | grep -qF "|||$node|||"; then
            continue
        fi
        local delay
        delay=$(test_node_delay "$node")
        if [[ "$delay" -gt 0 ]]; then
            echo "$node"
            return 0
        fi
    done <<< "$nodes"
    return 1
}

# ── Daemon management ───────────────────────────────────────────────────
case "${1:-}" in
    --daemon)
        if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
            echo "Already running (PID $(cat "$PIDFILE"))"
            exit 1
        fi
        nohup "$0" >> "$LOGFILE" 2>&1 &
        echo $! > "$PIDFILE"
        echo "Started vpn-auto-switch daemon (PID $!), log: $LOGFILE"
        exit 0
        ;;
    --stop)
        if [[ -f "$PIDFILE" ]]; then
            kill "$(cat "$PIDFILE")" 2>/dev/null && echo "Stopped." || echo "Not running."
            rm -f "$PIDFILE"
        else
            echo "Not running."
        fi
        exit 0
        ;;
    --status)
        if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
            echo "Running (PID $(cat "$PIDFILE"))"
        else
            echo "Not running"
        fi
        echo "API: $MIHOMO_API"
        echo "Profiles: ${PROFILE_NAMES[*]:-none detected}"
        group=$(get_current_group)
        node=$(get_current_node "$group")
        echo "Group: $group -> $node"
        tail -5 "$LOGFILE" 2>/dev/null || true
        exit 0
        ;;
    --help|-h)
        echo "VPN Auto-Switch for Claude Code (Clash Verge / mihomo)"
        echo ""
        echo "Usage: $(basename "$0") [--daemon|--stop|--status|--help]"
        echo ""
        echo "  (no args)   Run in foreground"
        echo "  --daemon    Run as background daemon"
        echo "  --stop      Stop the daemon"
        echo "  --status    Show current status"
        echo ""
        echo "Environment variables:"
        echo "  MIHOMO_API            mihomo API address (auto-detected)"
        echo "  MIHOMO_SECRET         mihomo API secret if configured"
        echo "  TEST_URL              URL to test (default: https://api.anthropic.com)"
        echo "  TEST_TIMEOUT          Timeout per check in seconds (default: 8)"
        echo "  CHECK_INTERVAL        Seconds between checks (default: 15)"
        echo "  MAX_CONSECUTIVE_FAILS Failures before switching (default: 2)"
        echo "  MAX_NODE_FAILS        Node failures before profile switch (default: 3)"
        exit 0
        ;;
esac

# ── Preflight checks ───────────────────────────────────────────────────
if ! api_get "$MIHOMO_API/version" >/dev/null 2>&1; then
    echo "Error: Cannot connect to mihomo API at $MIHOMO_API"
    echo "Make sure Clash Verge is running. Set MIHOMO_API if using a custom port."
    exit 1
fi

version=$(api_get "$MIHOMO_API/version" | python3 -c "import json,sys; print(json.load(sys.stdin).get('version','?'))" 2>/dev/null || echo "?")
log "=== VPN Auto-Switch started ==="
log "mihomo $version at $MIHOMO_API"
log "Profiles: ${PROFILE_NAMES[*]:-none}"
group=$(get_current_group)
node=$(get_current_node "$group")
log "Current: $group -> $node"

# ── Main loop ───────────────────────────────────────────────────────────
consecutive_fails=0
node_switch_count=0
tried_nodes=""
current_profile_idx=0

trap 'log "=== Stopped ==="; rm -f "$PIDFILE"; exit 0' INT TERM

while true; do
    if test_anthropic; then
        if [[ $consecutive_fails -gt 0 ]]; then
            group=$(get_current_group)
            node=$(get_current_node "$group")
            log "✓ Connection restored via $node"
        fi
        consecutive_fails=0
        node_switch_count=0
        tried_nodes=""
        sleep "$CHECK_INTERVAL"
        continue
    fi

    consecutive_fails=$((consecutive_fails + 1))
    group=$(get_current_group)
    current_node=$(get_current_node "$group")
    log "✗ Anthropic API unreachable (fail $consecutive_fails/$MAX_CONSECUTIVE_FAILS), current: $current_node"

    if [[ $consecutive_fails -lt $MAX_CONSECUTIVE_FAILS ]]; then
        sleep 3
        continue
    fi

    # Time to switch node
    tried_nodes="${tried_nodes}|||${current_node}|||"
    node_switch_count=$((node_switch_count + 1))

    if [[ $node_switch_count -ge $MAX_NODE_FAILS && ${#PROFILES[@]} -gt 1 ]]; then
        log "⚠ $node_switch_count nodes failed, attempting profile switch..."
        current_profile_idx=$(( (current_profile_idx + 1) % ${#PROFILES[@]} ))
        target_uid="${PROFILES[$current_profile_idx]}"
        target_name="${PROFILE_NAMES[$current_profile_idx]}"
        log "Switching to profile: $target_name ($target_uid)"
        switch_profile "$target_uid"
        node_switch_count=0
        tried_nodes=""
        consecutive_fails=0
        sleep 5
        continue
    fi

    next_node=$(find_next_working_node "$group" "$current_node" "$tried_nodes" 2>/dev/null || true)

    if [[ -n "$next_node" ]]; then
        log "→ Switching to: $next_node"
        switch_node "$group" "$next_node"
        consecutive_fails=0
        sleep 3

        if test_anthropic; then
            log "✓ Switch successful: $next_node"
        else
            log "✗ New node also failing, will retry..."
        fi
    else
        log "⚠ No responsive nodes found in $group"
        if [[ ${#PROFILES[@]} -gt 1 ]]; then
            log "Will try profile switch next round"
            node_switch_count=$MAX_NODE_FAILS
        fi
        sleep 5
    fi

    sleep "$CHECK_INTERVAL"
done
