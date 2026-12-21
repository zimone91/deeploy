#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/region.sh
# Closest-region recommendation by ICMP latency scoring of Jito's mainnet BAM
# and block-engine hosts. Tables and parsing are lifted from the operator's BAM
# notes; hosts + shred-receiver IPs are PUBLIC Jito infrastructure
# (bam.dev/validators, docs.jito.wtf/lowlatencytxnsend) — not secrets.
#
# Requires: common.sh (and constants.sh for DZ_MULTICAST_SHRED) already sourced.
# Used by preflight (recommendation) and later by config (defaults).
# ============================================================================

[[ -n "${_DEEPLOY_REGION_SOURCED:-}" ]] && return 0
_DEEPLOY_REGION_SOURCED=1

# BAM hosts — "region host"  (mainnet only; testnet omitted by design).
REGION_BAM_HOSTS=(
    "amsterdam  amsterdam.mainnet.bam.jito.wtf"
    "frankfurt  frankfurt.mainnet.bam.jito.wtf"
    "london     london.mainnet.bam.jito.wtf"
    "dublin     dublin.mainnet.bam.jito.wtf"
    "siauliai   siauliai.mainnet.bam.jito.wtf"
    "lax        lax.mainnet.bam.jito.wtf"
    "ny         ny.mainnet.bam.jito.wtf"
    "pittsburgh pittsburgh.mainnet.bam.jito.wtf"
    "slc        slc.mainnet.bam.jito.wtf"
    "dallas     dallas.mainnet.bam.jito.wtf"
    "tokyo      tokyo.mainnet.bam.jito.wtf"
    "singapore  singapore.mainnet.bam.jito.wtf"
)

# Block-engine hosts — "region host shred_receiver"  (shred IPs from docs.jito.wtf).
REGION_BLOCK_ENGINE_HOSTS=(
    "amsterdam amsterdam.mainnet.block-engine.jito.wtf 74.118.140.240:1002"
    "dublin    dublin.mainnet.block-engine.jito.wtf    64.130.61.8:1002"
    "frankfurt frankfurt.mainnet.block-engine.jito.wtf 64.130.50.14:1002"
    "london    london.mainnet.block-engine.jito.wtf    142.91.127.175:1002"
    "ny        ny.mainnet.block-engine.jito.wtf        141.98.216.96:1002"
    "slc       slc.mainnet.block-engine.jito.wtf       64.130.53.8:1002"
    "singapore singapore.mainnet.block-engine.jito.wtf 202.8.11.224:1002"
    "tokyo     tokyo.mainnet.block-engine.jito.wtf     202.8.9.160:1002"
)

REGION_PING_COUNT="${REGION_PING_COUNT:-5}"
REGION_PING_TIMEOUT="${REGION_PING_TIMEOUT:-2}"
REGION_TIMEOUT_SENTINEL=999999          # avg value standing in for unreachable

# region_ping <host> -> "loss|avg|jitter"
# Faithful to the BAM-notes pipeline: parse "N% packet loss", then rebuild the
# rtt line on "/" and cut avg (field 2) and mdev/jitter (field 4). The
# /rtt|round-trip/ match covers both Linux (rtt ...) and BSD (round-trip ...).
region_ping() {
    local host=$1 out loss rtt_line avg jitter
    out=$(ping -n -q -c "$REGION_PING_COUNT" -W "$REGION_PING_TIMEOUT" "$host" 2>&1) || true
    loss=$(printf '%s\n' "$out" | grep -oE '[0-9]+% packet loss' | cut -d' ' -f1 || true)
    rtt_line=$(printf '%s\n' "$out" | awk -F'/' '/rtt|round-trip/{print $4"/"$5"/"$6"/"$7}')
    avg=$(printf '%s' "$rtt_line" | cut -d'/' -f2)
    jitter=$(printf '%s' "$rtt_line" | cut -d'/' -f4 | cut -d' ' -f1)
    [ -z "$loss" ]   && loss="100%"
    [ -z "$avg" ]    && avg="$REGION_TIMEOUT_SENTINEL"
    [ -z "$jitter" ] && jitter="0"
    printf '%s|%s|%s' "$loss" "$avg" "$jitter"
}

# _region_probe_one <region> <host> [shred] -> "region|loss|avg|jitter|host|shred"
_region_probe_one() {
    local region=$1 host=$2 shred=${3:-} triplet
    triplet=$(region_ping "$host")               # loss|avg|jitter
    printf '%s|%s|%s|%s\n' "$region" "$triplet" "$host" "$shred"
}

# Score a table; echo rows sorted by avg ascending (best first).
region_score_bam() {
    local entry region host out=""
    for entry in "${REGION_BAM_HOSTS[@]}"; do
        read -r region host <<<"$entry"
        out+="$(_region_probe_one "$region" "$host")"$'\n'
    done
    printf '%s' "$out" | sort -t'|' -k3,3n
}
region_score_block_engine() {
    local entry region host shred out=""
    for entry in "${REGION_BLOCK_ENGINE_HOSTS[@]}"; do
        read -r region host shred <<<"$entry"
        out+="$(_region_probe_one "$region" "$host" "$shred")"$'\n'
    done
    printf '%s' "$out" | sort -t'|' -k3,3n
}

# First reachable row (avg != sentinel), or empty if all unreachable.
_region_best() {
    printf '%s\n' "$1" | awk -F'|' -v sent="$REGION_TIMEOUT_SENTINEL" '/\|/ && $3!=sent {print; exit}'
}

# Pretty-print a scored table with the BAM-notes color thresholds.
_region_print() {
    local title=$1 data=$2 show_shred=${3:-0}
    echo ""
    info "$title:"
    printf '%s\n' "$data" | awk -F'|' \
        -v g="${C_GREEN:-}" -v y="${C_YELLOW:-}" -v r="${C_RED:-}" -v n="${C_NC:-}" -v ss="$show_shred" -v sent="$REGION_TIMEOUT_SENTINEL" '
        function lat(v){ if(v==sent) return r "TIMEOUT" n; x=v+0; if(x<80) return g v n; if(x<180) return y v n; return r v n }
        function los(v){ if(v=="0%") return g v n; return r v n }
        /\|/ {
            if (ss=="1") printf "    %-11s loss=%-10s avg=%-12s ms  jit=%-6s  %-44s shred=%s\n", $1, los($2), lat($3), $4, $5, $6
            else         printf "    %-11s loss=%-10s avg=%-12s ms  jit=%-6s  %s\n", $1, los($2), lat($3), $4, $5
        }'
}

# region_recommend — score the block-engine table (and, for FireBAM, the BAM one),
# print them, recommend the closest, and persist suggestions for the config
# phase. Network reads only (no mutation); state writes are suppressed under
# --dry-run like all DeePloy state.
region_recommend() {
    if ! have ping; then
        warn "ping unavailable — skipping region recommendation (choose a region from bam.dev/validators)"
        return 0
    fi
    # Only FireBAM takes a BAM host from this scan. jito-solana's BAM node is picked
    # by Jito's node registry (validatorcfg.sh), so for it no BAM host is pinged and
    # none is suggested. A tree without the FireBAM path has no client_is_fd.
    local bam_too=0
    if declare -F client_is_fd >/dev/null && client_is_fd; then bam_too=1; fi
    if (( bam_too )); then
        info "Region scan: pinging ${#REGION_BAM_HOSTS[@]} BAM + ${#REGION_BLOCK_ENGINE_HOSTS[@]} block-engine hosts via ICMP (${REGION_PING_COUNT}x)"
        info "  endpoints: *.mainnet.bam.jito.wtf, *.mainnet.block-engine.jito.wtf"
    else
        info "Region scan: pinging ${#REGION_BLOCK_ENGINE_HOSTS[@]} block-engine hosts via ICMP (${REGION_PING_COUNT}x)"
        info "  endpoints: *.mainnet.block-engine.jito.wtf"
        info "  BAM: Jito's node registry picks the BAM node; that needs jito-solana v4.5.1-jito or later"
    fi

    local bam="" be best_bam="" best_be
    if (( bam_too )); then
        bam=$(region_score_bam)
        _region_print "BAM hosts (by latency)" "$bam" 0
    fi
    be=$(region_score_block_engine)
    _region_print "Block-engine + shred receivers (by latency)" "$be" 1

    # Each table stands alone: a block engine that answers is recorded when no BAM
    # host does, and a BAM host when no block engine does.
    if (( bam_too )); then best_bam=$(_region_best "$bam"); fi
    best_be=$(_region_best "$be")
    local bam_region bam_host be_region be_host be_shred
    if [[ -n "$best_bam" ]]; then
        IFS='|' read -r bam_region _ _ _ bam_host _      <<<"$best_bam"
        state_set suggested_bam_url          "http://${bam_host}"
    fi
    if [[ -z "$best_be" ]]; then
        warn "No block engine answered a ping (ICMP filtered?): set BLOCK_ENGINE_URL and SHRED_RECEIVER_ADDRESS in deeploy.conf, from docs.jito.wtf/lowlatencytxnsend"
        return 0
    fi
    IFS='|' read -r be_region  _ _ _ be_host be_shred <<<"$best_be"
    state_set suggested_block_engine_url "https://${be_host}"
    state_set suggested_shred_receiver   "${be_shred}"

    echo ""
    ok "Recommended (closest by latency):"
    if (( bam_too )); then
        if [[ -n "$best_bam" ]]; then info "  BAM URL:          http://${bam_host}   (${bam_region})"
        else info "  BAM URL:          no BAM host answered a ping"; fi
    fi
    info "  Block-engine URL: https://${be_host}   (${be_region})"
    info "  Shred receiver:   ${be_shred}"
    info "  With DZ multicast, ${DZ_MULTICAST_SHRED:-233.84.178.1:7733} is appended as a 2nd shred address."
    info "  These are defaults for the config phase — override per host if you prefer."
}

# --- BAM through Jito's node registry ---------------------------------------
# region_bam_registry_probe [<list url>] — the way from this box to BAM through
# Jito's node registry, as jito-solana goes it: the list over HTTPS, then a TCP
# connect to the gRPC port of each node in it. The connect time stands in for the
# round trip Jito's probes measure, and the registry takes a node within 30 ms.
# Reads only. Prints lines whose first word is ok / warn / info.
REGION_BAM_RTT_WARN_MS="${REGION_BAM_RTT_WARN_MS:-28}"
REGION_BAM_MAX_NODES="${REGION_BAM_MAX_NODES:-32}"     # Jito's probe round takes up to 32
region_bam_registry_probe() {
    local url=${1:-$DEEPLOY_BAM_REGISTRY_URL} list rc=0 pairs ip port t ms tried=0 up=0 best="" bestms=""
    if ! have curl; then echo "info BAM: curl absent, so Jito's node registry is not probed"; return 0; fi
    list=$(curl -s -f -m 10 "$url" 2>/dev/null) || rc=$?
    if (( rc != 0 )); then
        echo "warn BAM: Jito's node registry ${url} did not answer over HTTPS (curl exit ${rc}), and jito-solana takes its BAM node from that list"
        return 0
    fi
    # {"generated_at":"…","nodes":[{"ip":"…","grpc_port":50056,"region":"…"},…]}: one
    # "ip port" per node. An entry that is not an IPv4 address and a port is left out.
    pairs=$(printf '%s' "$list" | tr -d '\n' | awk 'BEGIN { RS = "}" } {
        ip = ""; port = ""
        if (match($0, /"ip"[[:space:]]*:[[:space:]]*"[^"]*"/)) { ip = substr($0, RSTART, RLENGTH); sub(/^"ip"[[:space:]]*:[[:space:]]*"/, "", ip); sub(/"$/, "", ip) }
        if (match($0, /"grpc_port"[[:space:]]*:[[:space:]]*[0-9]+/)) { port = substr($0, RSTART, RLENGTH); sub(/^"grpc_port"[[:space:]]*:[[:space:]]*/, "", port) }
        if (ip ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && port ~ /^[0-9]+$/ && port + 0 > 0 && port + 0 < 65536) print ip, port
    }' | head -n "$REGION_BAM_MAX_NODES")
    if [[ -z "$pairs" ]]; then
        echo "warn BAM: Jito's node registry ${url} answered, but with no node in it"
        return 0
    fi
    while read -r ip port; do
        tried=$((tried + 1))
        t=$(curl -s -o /dev/null --connect-timeout 2 -m 4 -w '%{time_connect}' "https://${ip}:${port}/" 2>/dev/null) || true
        ms=$(awk -v t="${t:-0}" 'BEGIN { if (t + 0 > 0) printf "%.1f", t * 1000 }')
        [[ -n "$ms" ]] || continue
        up=$((up + 1))
        if [[ -z "$bestms" ]] || awk -v a="$ms" -v b="$bestms" 'BEGIN { exit !(a + 0 < b + 0) }'; then best="${ip}:${port}"; bestms=$ms; fi
    done <<<"$pairs"
    if (( up == 0 )); then
        echo "warn BAM: none of the ${tried} nodes of Jito's registry took a TCP connection on its gRPC port (outbound TCP blocked?)"
    elif awk -v m="$bestms" -v w="$REGION_BAM_RTT_WARN_MS" 'BEGIN { exit !(m + 0 >= w + 0) }'; then
        echo "warn BAM: the closest of ${up} answering nodes of Jito's registry, ${best}, connects in ${bestms} ms, and the registry takes a node within 30 ms"
    else
        echo "ok BAM: ${up} of ${tried} nodes of Jito's registry answer on their gRPC port; the closest, ${best}, connects in ${bestms} ms"
    fi
}
