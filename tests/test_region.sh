#!/usr/bin/env bash
# Self-contained tests for lib/region.sh — no network. `ping` is mocked with
# canned Linux ping output so the loss/avg/jitter parsing and sorting are
# verified deterministically (this parsing must match the operator's table).
# Also Jito's BAM node registry as the BAM address: deeploy_bam_url
# (lib/common.sh) and phase 6 of the jito-solana path (lib/validatorcfg.sh).
#
# Mock functions shadow real commands and are invoked indirectly.
# shellcheck disable=SC2329
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state"
export DEEPLOY_BACKUP_DIR="$WORK/backups"
export DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1
export DEEPLOY_COLOR=never

# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
source "$ROOT/lib/common.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/constants.sh
source "$ROOT/lib/constants.sh"
# base.sh / keys.sh / config.sh give the typed validators phase 6 uses, as in
# test_validatorcfg.sh; validatorcfg.sh is phase 6 of the jito-solana path.
# shellcheck source-path=SCRIPTDIR source=../lib/base.sh
source "$ROOT/lib/base.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/keys.sh
source "$ROOT/lib/keys.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/config.sh
source "$ROOT/lib/config.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/validatorcfg.sh
source "$ROOT/lib/validatorcfg.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/region.sh
source "$ROOT/lib/region.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/preflight.sh
source "$ROOT/lib/preflight.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
check_false() { if eval "$2"; then FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; else PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; fi; }

DRY_RUN=0 common_init

# A ping mock that branches on the last arg (the host) so scoring is meaningful.
# frankfurt fastest, amsterdam next, london next, everything else times out.
ping() {
    local host=${!#}
    case "$host" in
        *frankfurt*) printf '%s\n' "5 packets transmitted, 5 received, 0% packet loss, time 4005ms" \
                                   "rtt min/avg/max/mdev = 7.111/8.000/9.222/0.300 ms"; return 0 ;;
        *amsterdam*) printf '%s\n' "5 packets transmitted, 5 received, 0% packet loss, time 4005ms" \
                                   "rtt min/avg/max/mdev = 11.000/12.500/14.000/0.654 ms"; return 0 ;;
        *london*)    printf '%s\n' "5 packets transmitted, 5 received, 0% packet loss, time 4005ms" \
                                   "rtt min/avg/max/mdev = 18.000/20.000/22.000/0.900 ms"; return 0 ;;
        *)           printf '%s\n' "5 packets transmitted, 0 received, 100% packet loss, time 4010ms"; return 1 ;;
    esac
}

echo "== region_ping parsing =="
ping() { printf '%s\n' "5 packets transmitted, 5 received, 0% packet loss, time 4005ms" \
                       "rtt min/avg/max/mdev = 10.123/12.500/15.789/0.654 ms"; }
check "0% loss, avg, mdev" "$(region_ping h)" "0%|12.500|0.654"
ping() { printf '%s\n' "5 packets transmitted, 3 received, 40% packet loss, time 4010ms" \
                       "rtt min/avg/max/mdev = 10.0/11.500/13.0/0.5 ms"; }
check "partial loss parsed" "$(region_ping h)" "40%|11.500|0.5"
ping() { printf '%s\n' "5 packets transmitted, 0 received, 100% packet loss, time 4010ms"; return 1; }
check "timeout -> sentinel" "$(region_ping h)" "100%|999999|0"

# Restore the branching mock for scoring tests.
ping() {
    local host=${!#}
    case "$host" in
        *frankfurt*) printf '%s\n' "0% packet loss" "rtt min/avg/max/mdev = 7.111/8.000/9.222/0.300 ms"; return 0 ;;
        *amsterdam*) printf '%s\n' "0% packet loss" "rtt min/avg/max/mdev = 11.0/12.500/14.0/0.654 ms"; return 0 ;;
        *london*)    printf '%s\n' "0% packet loss" "rtt min/avg/max/mdev = 18.0/20.000/22.0/0.900 ms"; return 0 ;;
        *)           printf '%s\n' "100% packet loss"; return 1 ;;
    esac
}

echo "== BAM scoring + best =="
BAM_BEST=$(_region_best "$(region_score_bam)")
IFS='|' read -r br _ ba _ bh _ <<<"$BAM_BEST"
check "best BAM region" "$br" "frankfurt"
check "best BAM avg"    "$ba" "8.000"
check "best BAM host"   "$bh" "frankfurt.mainnet.bam.jito.wtf"
check "BAM first row sorts lowest avg" "$(region_score_bam | head -1 | cut -d'|' -f1)" "frankfurt"

echo "== block-engine scoring + shred =="
BE_BEST=$(_region_best "$(region_score_block_engine)")
IFS='|' read -r er _ _ _ eh esh <<<"$BE_BEST"
check "best BE region" "$er" "frankfurt"
check "best BE host"   "$eh" "frankfurt.mainnet.block-engine.jito.wtf"
check "best BE shred"  "$esh" "64.130.50.14:1002"

echo "== region_recommend persists suggestions =="
region_recommend >/dev/null 2>&1
check "no suggested_bam_url: jito-solana takes Jito's node registry" "$(state_get suggested_bam_url "<none>")" "<none>"
check "suggested_block_engine_url" "$(state_get suggested_block_engine_url)" "https://frankfurt.mainnet.block-engine.jito.wtf"
check "suggested_shred_receiver"   "$(state_get suggested_shred_receiver)"   "64.130.50.14:1002"

echo "== all-timeout: no recommendation, no crash =="
state_clear suggested_bam_url; state_clear suggested_block_engine_url; state_clear suggested_shred_receiver
ping() { printf '%s\n' "100% packet loss"; return 1; }
check "best is empty on all-timeout" "$(_region_best "$(region_score_bam)")" ""
region_recommend >/dev/null 2>&1
check_false "no suggestion persisted on all-timeout" "state_has suggested_bam_url"

# ---- Jito's BAM node registry -----------------------------------------------
systemctl() { :; }; ln() { :; }

REG="https://mainnet.registry.bam.jito.wtf/v1/nodes"

echo "== the registry's address =="
check "DEEPLOY_BAM_REGISTRY_URL is Jito's mainnet registry, with its path" "${DEEPLOY_BAM_REGISTRY_URL:-}" "$REG"

echo "== deeploy_bam_url: one of Jito's BAM DNS names becomes the registry =="
for u in http://ab.mainnet.bam.jito.wtf http://ab.mainnet.bam.jito.wtf:50055 https://ab.mainnet.bam.jito.wtf/ \
         http://AB.Mainnet.BAM.jito.wtf https://mainnet.bam.jito.wtf http://x.y.mainnet.bam.jito.wtf:9090; do
    check "$u -> the registry" "$(deeploy_bam_url "$u" 2>&1)" "$REG"
done

echo "== deeploy_bam_url: any other address is written as it is =="
for u in "$REG" https://ab.mainnet.bam.jito.wtf/v1/nodes http://bam.example.invalid:50055 \
         http://notmainnet.bam.jito.wtf http://ab.testnet.bam.jito.wtf https://mainnet.bam.jito.wtf.example.invalid; do
    check "$u stays" "$(deeploy_bam_url "$u" 2>&1)" "$u"
done

seed() {
    state_set jito_tag "$DEEPLOY_PIN_JITO_TAG"
    state_set solana_home /root/solana
    state_set sync_identity /root/solana/unstaked-identity.json
    state_set vote_account_pubkey Vote1111111111111111111111111111111111111111
    state_set ledger_path /root/solana/ledger
    state_set accounts_path /mnt/accounts/solana/accounts
    state_set snapshots_path /root/solana/snapshots
    state_set disk_layout two-nvme
    state_set suggested_bam_url http://ab.mainnet.bam.jito.wtf
    state_set suggested_block_engine_url https://ab.mainnet.block-engine.jito.wtf
    state_set suggested_shred_receiver shred.example.invalid:1002
    state_set retransmit_supported 0; state_set retransmit_zero_copy 0; state_set xdp_cores ""; state_set dz_enabled false
}
seed
# resolve <MEV_MODE> [<BAM_URL>]: phase 6's resolve in this shell, as deeploy.conf or
# the environment would give BAM_URL; its warnings go to $WORK/err.
resolve() {
    unset BAM_URL; if [[ $# -ge 2 ]]; then BAM_URL=$2; fi
    MEV_MODE=$1; COMMISSION_BPS=0
    validatorcfg_resolve_config >/dev/null 2>"$WORK/err"
}

echo "== phase 6: the registry when nothing names BAM =="
resolve bam
check "BAM_URL is the registry, not the region scan's suggestion" "${BAM_URL:-}" "$REG"
check "no warning at all" "$(grep -c '\[WARN\]' "$WORK/err")" "0"
check "the registry is recorded, so export writes it" "$(state_get bam_url "")" "$REG"
V=$(_vcfg_render_validator_sh)
check "validator.sh: --bam-url is the registry" "$(grep -c -- "--bam-url \"$REG\"" <<<"$V")" "1"
check "validator.sh: no BAM DNS name of Jito's" "$(grep -c 'mainnet\.bam\.jito\.wtf' <<<"$V")" "0"

echo "== phase 6: one of Jito's BAM DNS names from deeploy.conf becomes the registry =="
resolve bam http://ab.mainnet.bam.jito.wtf
check "a regional name: BAM_URL is the registry" "${BAM_URL:-}" "$REG"
check "the warning names the name" "$(grep -cF "BAM_URL http://ab.mainnet.bam.jito.wtf is one of Jito's BAM DNS names" "$WORK/err")" "1"
check "the warning names the registry" "$(grep -cF "instead: $REG" "$WORK/err")" "1"
check "a regional name: no warning about one BAM node" "$(grep -c "names one BAM node" "$WORK/err")" "0"
resolve bam https://mainnet.bam.jito.wtf:50055
check "the cluster's own name: BAM_URL is the registry" "${BAM_URL:-}" "$REG"

echo "== phase 6: a regional name in deeploy.conf, read as a run reads it =="
printf '%s\n' 'MEV_MODE="bam"' 'BAM_URL="http://ab.mainnet.bam.jito.wtf"   # the region a scan once picked' >"$WORK/r.conf"
unset BAM_URL MEV_MODE
_config_parse_safe "$WORK/r.conf" >/dev/null 2>&1
check "the conf is read: BAM_URL is the regional name" "${BAM_URL:-}" "http://ab.mainnet.bam.jito.wtf"
COMMISSION_BPS=0; validatorcfg_resolve_config >/dev/null 2>"$WORK/err"
V=$(_vcfg_render_validator_sh)
check "validator.sh: --bam-url is the registry" "$(grep -c -- "--bam-url \"$REG\"" <<<"$V")" "1"
check "validator.sh: no BAM DNS name of Jito's" "$(grep -c 'mainnet\.bam\.jito\.wtf' <<<"$V")" "0"
check "one warning in all, and it is about the name" "$(grep -c '\[WARN\]' "$WORK/err")|$(grep -c "\[WARN\] BAM_URL http://ab.mainnet.bam.jito.wtf is one of Jito's BAM DNS names" "$WORK/err")" "1|1"

echo "== phase 6: another address is kept =="
resolve bam http://bam.example.invalid:50055
check "an address that is not Jito's: kept" "${BAM_URL:-}" "http://bam.example.invalid:50055"
check "a node: the warning says v4.5.1 replaces it" "$(grep -cF "BAM_URL http://bam.example.invalid:50055 names one BAM node. jito-solana v4.5.1-jito and later replace it with Jito's node registry unless --bam-direct is set, and DeePloy does not write --bam-direct." "$WORK/err")" "1"
check "a node: no warning about Jito's DNS names" "$(grep -c "is one of Jito's BAM DNS names" "$WORK/err")" "0"
V=$(_vcfg_render_validator_sh)
check "validator.sh: --bam-url as given" "$(grep -c -- '--bam-url "http://bam.example.invalid:50055"' <<<"$V")" "1"
resolve bam http://bam.example.invalid/
check "a node with an empty path: kept" "${BAM_URL:-}" "http://bam.example.invalid/"
check "a node with an empty path: the warning" "$(grep -cF 'BAM_URL http://bam.example.invalid/ names one BAM node.' "$WORK/err")" "1"
resolve bam https://bam.example.invalid/v1/nodes
check "a list of nodes: kept" "${BAM_URL:-}" "https://bam.example.invalid/v1/nodes"
check "a list of nodes: no warning about BAM_URL" "$(grep -c 'BAM_URL' "$WORK/err")" "0"

echo "== phase 6: relayer mode leaves BAM_URL alone =="
resolve relayer http://ab.mainnet.bam.jito.wtf
check "relayer: BAM_URL is not rewritten" "${BAM_URL:-}" "http://ab.mainnet.bam.jito.wtf"
check "relayer: no warning about BAM_URL" "$(grep -c 'BAM_URL' "$WORK/err")" "0"
V=$(_vcfg_render_validator_sh)
check "relayer: no --bam-url" "$(grep -c -- '--bam-url' <<<"$V")" "0"

echo "== region scan: the block engine is chosen without BAM's ping =="
# ping answers for the hosts in UP only, 8 ms; everything else times out. Every
# host it is asked about goes to $WORK/pings.
UP=()
ping() {
    local host=${!#} h
    printf '%s\n' "$host" >>"$WORK/pings"
    for h in "${UP[@]}"; do
        if [[ "$host" == "$h" ]]; then
            printf '%s\n' "5 packets transmitted, 5 received, 0% packet loss, time 4005ms" \
                          "rtt min/avg/max/mdev = 7.111/8.000/9.222/0.300 ms"; return 0
        fi
    done
    printf '%s\n' "5 packets transmitted, 0 received, 100% packet loss, time 4010ms"; return 1
}
# scan <host>...: the region scan with only these hosts answering, from an empty
# record; its output goes to $WORK/scan.
scan() {
    UP=("$@"); : >"$WORK/pings"
    state_clear suggested_bam_url; state_clear suggested_block_engine_url; state_clear suggested_shred_receiver
    region_recommend >"$WORK/scan" 2>&1
}
bam_pings() { grep -c '\.mainnet\.bam\.jito\.wtf$' "$WORK/pings"; }
read -r _ BE_FIRST SHRED_FIRST <<<"${REGION_BLOCK_ENGINE_HOSTS[0]}"
read -r _ BE_LAST SHRED_LAST <<<"${REGION_BLOCK_ENGINE_HOSTS[${#REGION_BLOCK_ENGINE_HOSTS[@]}-1]}"
read -r _ BAM_LAST <<<"${REGION_BAM_HOSTS[${#REGION_BAM_HOSTS[@]}-1]}"
JITO_LINE="BAM: Jito's node registry picks the BAM node; that needs jito-solana v4.5.1-jito or later"

echo "-- jito-solana, the client of a box with no CLIENT: no BAM host is asked"
unset CLIENT
scan "$BE_FIRST" "$BAM_LAST"          # the BAM host would answer, if it were asked
check "jito-solana: the block engine that answers is recorded" "$(state_get suggested_block_engine_url "<none>")" "https://$BE_FIRST"
check "jito-solana: its shred receiver is recorded" "$(state_get suggested_shred_receiver "<none>")" "$SHRED_FIRST"
check "jito-solana: every block engine is pinged" "$(grep -c '\.mainnet\.block-engine\.jito\.wtf$' "$WORK/pings")" "${#REGION_BLOCK_ENGINE_HOSTS[@]}"
check "jito-solana: no BAM host is pinged" "$(bam_pings)" "0"
check "jito-solana: no BAM host is suggested" "$(state_get suggested_bam_url "<none>")" "<none>"
check "jito-solana: no BAM URL line" "$(grep -c 'BAM URL:' "$WORK/scan")" "0"
check "jito-solana: one line says the registry picks the node, from v4.5.1-jito" "$(grep -cF "$JITO_LINE" "$WORK/scan")" "1"
scan "$BE_LAST"
check "another block engine answers: that one is recorded" "$(state_get suggested_block_engine_url "<none>")" "https://$BE_LAST"
check "another block engine answers: its shred receiver" "$(state_get suggested_shred_receiver "<none>")" "$SHRED_LAST"
scan "$BAM_LAST"
check "no block engine answers: nothing is recorded" "$(state_get suggested_bam_url "<none>")|$(state_get suggested_block_engine_url "<none>")|$(state_get suggested_shred_receiver "<none>")" "<none>|<none>|<none>"
check "no block engine answers: the scan says which keys to set" "$(grep -c 'No block engine answered a ping (ICMP filtered?): set BLOCK_ENGINE_URL and SHRED_RECEIVER_ADDRESS in deeploy.conf' "$WORK/scan")" "1"
check "no block engine answers: the line about the registry is there all the same" "$(grep -cF "$JITO_LINE" "$WORK/scan")" "1"

if declare -F client_is_fd >/dev/null; then
    echo "-- CLIENT=firebam: FireBAM before 26.12 takes the closest BAM host, so the BAM table is scored"
    export CLIENT=firebam
    scan "$BE_FIRST"
    check "firebam: every BAM host is pinged" "$(bam_pings)" "${#REGION_BAM_HOSTS[@]}"
    check "firebam, no BAM host answers: the block engine is recorded" "$(state_get suggested_block_engine_url "<none>")" "https://$BE_FIRST"
    check "firebam, no BAM host answers: no BAM host is recorded" "$(state_get suggested_bam_url "<none>")" "<none>"
    check "firebam, no BAM host answers: the scan says so" "$(grep -c 'BAM URL: *no BAM host answered a ping' "$WORK/scan")" "1"
    check "firebam: no line about jito-solana and the registry" "$(grep -cF "$JITO_LINE" "$WORK/scan")" "0"
    scan "$BAM_LAST"
    check "firebam, no block engine answers: the BAM host that answers is recorded" "$(state_get suggested_bam_url "<none>")" "http://$BAM_LAST"
    check "firebam, no block engine answers: no block engine is recorded" "$(state_get suggested_block_engine_url "<none>")" "<none>"
    scan "$BAM_LAST" "$BE_FIRST"
    check "firebam, both answer: the BAM host is recorded" "$(state_get suggested_bam_url "<none>")" "http://$BAM_LAST"
    check "firebam, both answer: the block engine is recorded" "$(state_get suggested_block_engine_url "<none>")" "https://$BE_FIRST"
    check "firebam, both answer: the scan names the closest BAM host" "$(grep -cE "BAM URL: +http://$BAM_LAST " "$WORK/scan")" "1"
    unset CLIENT
else
    echo "-- CLIENT=firebam: not in this tree"
    check "no FireBAM path in this tree (no lib/fd.sh)" "$([[ -e "$ROOT/lib/fd.sh" ]] && echo yes || echo no)" "no"
fi

scan
check "nothing answers: nothing is recorded" "$(state_get suggested_bam_url "<none>")|$(state_get suggested_block_engine_url "<none>")|$(state_get suggested_shred_receiver "<none>")" "<none>|<none>|<none>"

echo "== BAM through Jito's node registry: the way from the box =="
# curl gives the list from $WORK/list, or fails with the code in $WORK/list.rc; a
# node connects in the ms $WORK/ms has for its ip, and else not at all (exit 7).
# Every url it is asked for goes to $WORK/curls.
curl() {
    local a u="" hp ms
    for a; do case "$a" in http://*|https://*) u=$a ;; esac; done
    printf '%s\n' "$u" >>"$WORK/curls"
    case "$u" in
        https://*.*.*.*:*/)
            hp=${u#https://}; hp=${hp%/}
            ms=$(awk -v h="$hp" '$1 == h { print $2 }' "$WORK/ms")
            if [[ -n "$ms" ]]; then awk -v m="$ms" 'BEGIN { printf "%.6f", m / 1000 }'; return 0; fi
            printf '0.000000'; return 7 ;;
        *)
            if [[ -s "$WORK/list.rc" ]]; then return "$(cat "$WORK/list.rc")"; fi
            if [[ -s "$WORK/list.http" ]]; then case " $* " in *" -f "*) return 22 ;; esac; echo Forbidden; return 0; fi
            cat "$WORK/list" ;;
    esac
}
node() { printf '{"ip":"%s","grpc_port":%s,"region":"%s"}' "$1" "${2:-50056}" "${3:-ab}"; }
LIST3="{\"generated_at\":\"2026-12-21T10:00:00Z\",\"nodes\":[$(node 192.0.2.10),$(node 198.51.100.20),$(node 203.0.113.30)]}"
# probe <list> <ip:port ms>...: the probe of the default list, with these nodes connecting
probe() {
    printf '%s' "$1" >"$WORK/list"; shift; : >"$WORK/list.rc"; : >"$WORK/list.http"; : >"$WORK/curls"
    printf '%s\n' "$@" >"$WORK/ms"
    region_bam_registry_probe "${URL:-}" >"$WORK/probe" 2>&1
}
URL=""
probe "$LIST3" "192.0.2.10:50056 12.5" "198.51.100.20:50056 7.2" "203.0.113.30:50056 40"
check "all answer: ok, the closest named, with its time" "$(cat "$WORK/probe")" "ok BAM: 3 of 3 nodes of Jito's registry answer on their gRPC port; the closest, 198.51.100.20:50056, connects in 7.2 ms"
check "the list asked for is Jito's registry" "$(head -n 1 "$WORK/curls")" "$REG"
check "every node of the list asked on its gRPC port, in order" "$(tail -n +2 "$WORK/curls" | tr '\n' ' ')" "https://192.0.2.10:50056/ https://198.51.100.20:50056/ https://203.0.113.30:50056/ "
probe "$LIST3" "192.0.2.10:50056 5" "198.51.100.20:50056 7.2"
check "another closest node: that one" "$(cat "$WORK/probe")" "ok BAM: 2 of 3 nodes of Jito's registry answer on their gRPC port; the closest, 192.0.2.10:50056, connects in 5.0 ms"
probe "$LIST3" "203.0.113.30:50056 28"
check "the closest at 28 ms: warn" "$(cat "$WORK/probe")" "warn BAM: the closest of 1 answering nodes of Jito's registry, 203.0.113.30:50056, connects in 28.0 ms, and the registry takes a node within 30 ms"
probe "$LIST3" "203.0.113.30:50056 27.9"
check "the closest at 27.9 ms: ok" "$(cut -c1-3 "$WORK/probe")" "ok "
probe "$LIST3"
check "no node connects: warn" "$(cat "$WORK/probe")" "warn BAM: none of the 3 nodes of Jito's registry took a TCP connection on its gRPC port (outbound TCP blocked?)"
printf '%s' "$LIST3" >"$WORK/list"; echo 22 >"$WORK/list.rc"; : >"$WORK/curls"; region_bam_registry_probe >"$WORK/probe" 2>&1
check "the list does not come: warn with curl's code" "$(cat "$WORK/probe")" "warn BAM: Jito's node registry $REG did not answer over HTTPS (curl exit 22), and jito-solana takes its BAM node from that list"
check "  and no node is asked" "$(grep -c ':50056/$' "$WORK/curls")" "0"
probe "$LIST3"; echo 403 >"$WORK/list.http"; region_bam_registry_probe >"$WORK/probe" 2>&1; : >"$WORK/list.http"
check "the list answers 403: warn with curl's code, as -f makes it" "$(cat "$WORK/probe")" "warn BAM: Jito's node registry $REG did not answer over HTTPS (curl exit 22), and jito-solana takes its BAM node from that list"
L40=""; for i in $(seq 1 40); do L40+="${L40:+,}$(node "192.0.2.$i")"; done
probe "{\"nodes\":[$L40]}" "192.0.2.33:50056 3"
check "40 nodes in the list: the first 32 are asked, as Jito's probe round" "$(grep -c ':50056/$' "$WORK/curls")|$(grep -c '^warn BAM: none of the 32 nodes' "$WORK/probe")" "32|1"
probe '{"generated_at":"2026-12-21T10:00:00Z","nodes":[]}'
check "a list with no node: warn" "$(cat "$WORK/probe")" "warn BAM: Jito's node registry $REG answered, but with no node in it"
probe "{\"nodes\":[{\"ip\":\"\$(touch $WORK/pwned)\",\"grpc_port\":50056},$(node 192.0.2.10 0),$(node 198.51.100.20 50057)]}" "198.51.100.20:50057 9"
check "only an IPv4 address with a port is asked, and on the port the list gives" "$(tail -n +2 "$WORK/curls" | tr '\n' ' ')|$([[ -e "$WORK/pwned" ]] && echo pwned)" "https://198.51.100.20:50057/ |"
URL=https://list.example.invalid/v1/nodes
probe "$LIST3" "192.0.2.10:50056 6"
check "another list: that one is asked" "$(head -n 1 "$WORK/curls")" "https://list.example.invalid/v1/nodes"
URL=""

echo "== BAM through Jito's node registry: in phase 0 =="
# pf <BAM_URL or ""> <MEV_MODE or ""> [CLIENT]: the region check of phase 0, the
# count of its warnings in $WORK/pfw
pf() {
    : >"$WORK/curls"; UP=("$BE_FIRST")
    ( unset BAM_URL MEV_MODE CLIENT
      if [[ -n "$1" ]]; then BAM_URL=$1; fi; if [[ -n "$2" ]]; then MEV_MODE=$2; fi; if [[ -n "${3:-}" ]]; then export CLIENT=$3; fi
      _PF_WARN=0; _pf_check_region; echo "$_PF_WARN" >"$WORK/pfw" ) >"$WORK/pf" 2>&1
}
printf '%s' "$LIST3" >"$WORK/list"; : >"$WORK/list.rc"; printf '%s\n' "198.51.100.20:50056 31" >"$WORK/ms"
pf "" ""
check "jito-solana: phase 0 asks Jito's registry" "$(grep -c "^$REG$" "$WORK/curls")" "1"
check "  and a warning of it is counted" "$(cat "$WORK/pfw")|$(grep -c '\[WARN\] BAM: the closest of 1 answering nodes' "$WORK/pf")" "1|1"
printf '%s\n' "198.51.100.20:50056 9" >"$WORK/ms"
pf "" ""
check "  an ok is not a warning" "$(cat "$WORK/pfw")|$(grep -c '\[OK\] BAM: 1 of 3 nodes' "$WORK/pf")" "0|1"
pf http://bam.example.invalid:50055 bam
check "BAM_URL naming one node: Jito's registry is asked" "$(grep -c "^$REG$" "$WORK/curls")" "1"
pf https://list.example.invalid/v1/nodes bam
check "BAM_URL naming a list: that list is asked" "$(grep -c '^https://list.example.invalid/v1/nodes$' "$WORK/curls")|$(grep -c "^$REG$" "$WORK/curls")" "1|0"
pf "" relayer
check "relayer: no list is asked" "$(grep -c -v ':50056/$' "$WORK/curls")" "0"
if declare -F client_is_fd >/dev/null; then
    pf "" "" firebam
    check "CLIENT=firebam: not this check (FireBAM's preflight has its own)" "$(grep -c "^$REG$" "$WORK/curls")" "0"
fi

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
