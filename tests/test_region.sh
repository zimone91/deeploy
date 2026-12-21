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
    state_set jito_tag v4.5.1-jito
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

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
