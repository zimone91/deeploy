#!/usr/bin/env bash
# Self-contained tests for lib/fdcfg.sh (CLIENT=firebam: the config, the binary's
# read of it, the memory) and for phase 5 of a FireBAM box. The binary is a stub.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GOLDEN="$HERE/golden"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never DEEPLOY_CMD=deeploy.sh FD_ROOT="$WORK/opt"
unset CLIENT FIREBAM_TAG FD_TELEMETRY GOSSIP_PORT RPC_PORT MEV_MODE BAM_URL BLOCK_ENGINE_URL SHRED_RECEIVER_ADDRESS COMMISSION_BPS

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
require_root() { :; }
said() { grep -c -- "$1" "$WORK/out"; }
# The state a box has before phase 6. The URLs, the address and the keys are public ones or examples.
before6() {                                       # <driver>
    rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"
    state_set client firebam; state_set nic_driver "$1"; state_set fd_nic enp1s0
    state_set fd_base /mnt/ledger/firedancer; state_set fd_snapshots /mnt/ledger/firedancer/snapshots; state_set fd_accounts /mnt/accounts/firedancer/accounts.db
    state_set sync_identity /root/solana/unstaked-identity.json; state_set vote_account_pubkey Vote111111111111111111111111111111111111111
    state_set suggested_bam_url http://example.bam.invalid; state_set suggested_block_engine_url https://example.block-engine.invalid; state_set suggested_shred_receiver 203.0.113.7:1002
}
resolve() { ( fd_cfg_resolve ) >"$WORK/out" 2>&1; }
# value <section> <key>: from the config's text
value() { awk -v want="$1" -v k="$2" '/^[ \t]*\[[a-z0-9_.]+\]/ {gsub(/[][ \t]/, ""); s = $0; next} s == want && $1 == k && $2 == "=" {sub(/^[^=]*= */, ""); print; exit}' <<<"$TEXT"; }
text() { ( fd_cfg_resolve >/dev/null 2>&1 && fd_cfg_text ); }

DRIVERS="ice mlx5_core bnxt_en i40e"
if [[ "${1:-}" == --record ]]; then               # make the recordings again, when a change of the file is meant
    for d in $DRIVERS; do before6 "$d"; text >"$GOLDEN/firebam-$d.toml"; done; exit 0
fi

echo "== the whole file, for each driver =="
for d in $DRIVERS; do
    before6 "$d"; text >"$WORK/$d.toml"
    check "$d: byte for byte tests/golden/firebam-$d.toml" "$(diff "$GOLDEN/firebam-$d.toml" "$WORK/$d.toml" 2>&1)" ""
done
check "the drivers differ where they must: [net.xdp] only" \
    "$(for d in mlx5_core bnxt_en i40e; do diff "$WORK/ice.toml" "$WORK/$d.toml" | grep '^[<>]' | grep -cvE '(xdp_mode|xdp_zero_copy|native_bond|poll_mode) = '; done | tr '\n' ' ')" "0 0 0 "

echo "== the mode of the card =="
# mode <driver>: the four keys DeePloy writes for it, or nothing where the choice is Firedancer's
mode() { before6 "$1"; TEXT=$(text); for k in xdp_mode xdp_zero_copy native_bond poll_mode; do printf '%s ' "$(value net.xdp "$k")"; done | sed 's/  *$//'; }
check "mlx5_core: in the driver, zero-copy"                 "$(mode mlx5_core)" '"drv" "true" "false" "softirq"'
check "bnxt_en: in the kernel, no zero-copy"                "$(mode bnxt_en)"   '"skb" "false" "false" "softirq"'
for d in ice i40e ixgbe; do check "$d: none of the four keys, Firedancer chooses" "$(mode "$d")" ""; done
check "ice: neither drv nor true in [net.xdp]"              "$(before6 ice; text | awk '/^[ \t]*\[/ {s = $1} s == "[net.xdp]"' | grep -cE 'drv|true')" "0"
# With "true" on one of these three Firedancer v26.12.0 does not start.
for d in ice i40e bnxt_en; do check "$d: zero-copy is never asked for" "$(before6 "$d"; text | grep -c 'xdp_zero_copy = "true"')" "0"; done

echo "== what the rest of the box relies on =="
before6 mlx5_core; TEXT=$(text)
check "no listening port but gossip's and the RPC's"  "$(grep -oE '^ *[a-z_]*port[a-z_]* = .*' <<<"$TEXT" | sed 's/^ *//' | tr '\n' ';')" "port = 8001;rpc_listen_port = 8899;"
check "the RPC listens on this box only"              "$(value tiles.rpc rpc_listen_address)" '"127.0.0.1"'
check "the failover listener is off"                  "$(value failover enabled)" "false"
check "telemetry is off"                              "$(grep -x 'telemetry = .*' <<<"$TEXT")" "telemetry = false"
check "the identity is the sync one"                  "$(value paths identity_key)" '"/root/solana/unstaked-identity.json"'
check "the word staked is nowhere but in the comment" "$(grep -v '^ *#' <<<"$TEXT" | sed 's/unstaked//g' | grep -c staked)" "0"
check "1.6 billion accounts"                          "$(value accounts max_accounts)" "1600000000"
check "only the known validators' snapshots"          "$(value snapshots.sources.gossip allow_any)|$(value snapshots.sources.gossip allow_list | grep -o '"' | wc -l | tr -d ' ')" "false|8"
check "every section once"                            "$(grep -oE '^ *\[[a-z.]+\]' <<<"$TEXT" | tr -d ' ' | sort | uniq -d)" ""
check "nothing unfilled"                              "$(grep -nE '= *$|""' <<<"$TEXT")" ""

echo "== the operator's choices =="
check "a data array: the paths follow"  "$(before6 ice; state_set fd_base /mnt/data/firedancer; TEXT=$(text); value paths base; value paths shredb; value paths vote_history; value log path)" \
    "$(printf '"%s"\n' /mnt/data/firedancer /mnt/data/firedancer/shreds.db /mnt/data/firedancer /mnt/data/firedancer/firedancer.log)"
choice() { before6 ice; TEXT=$(eval "$1"; text); value "$2" "$3"; }
check "FD_TELEMETRY=true"               "$(before6 ice; FD_TELEMETRY=true text | grep '^telemetry')" "telemetry = true"
check "GOSSIP_PORT=8002"                "$(choice GOSSIP_PORT=8002 gossip port)" "8002"
check "RPC_PORT=9899, and it is recorded" "$(choice RPC_PORT=9899 tiles.rpc rpc_listen_port)|$(state_get rpc_port -)" "9899|9899"
check "COMMISSION_BPS=700"              "$(choice COMMISSION_BPS=700 tiles.bundle commission_bps)" "700"
check "BLOCK_ENGINE_URL"                "$(choice BLOCK_ENGINE_URL=https://other.invalid tiles.bundle url)" '"https://other.invalid"'
check "SHRED_RECEIVER_ADDRESS"          "$(choice SHRED_RECEIVER_ADDRESS=203.0.113.9:1002 tiles.shred additional_shred_destinations_leader)" '["203.0.113.9:1002"]'
check "BAM_URL without a port -> BAM's" "$(choice BAM_URL=http://other.invalid tiles.bam url)" '"http://other.invalid:50055"'
check "  with a slash at the end"       "$(choice BAM_URL=http://other.invalid/ tiles.bam url)" '"http://other.invalid:50055"'
check "  with its own port"             "$(choice BAM_URL=http://other.invalid:1234 tiles.bam url)" '"http://other.invalid:1234"'
check "  it is recorded as given"       "$(choice BAM_URL=http://other.invalid tiles.bam url >/dev/null; state_get bam_url -)" "http://other.invalid"
check "all that was chosen is recorded" "$(before6 ice; ( FD_TELEMETRY=true GOSSIP_PORT=8002 RPC_PORT=9899 COMMISSION_BPS=5; fd_cfg_resolve ) >/dev/null 2>&1; for k in fd_telemetry gossip_port rpc_port mev_mode bam_url block_engine_url shred_receiver commission_bps; do printf '%s=%s;' "$k" "$(state_get "$k" -)"; done)" \
    "fd_telemetry=true;gossip_port=8002;rpc_port=9899;mev_mode=bam;bam_url=http://example.bam.invalid;block_engine_url=https://example.block-engine.invalid;shred_receiver=203.0.113.7:1002;commission_bps=5;"
check "a later run without it keeps it" "$(before6 ice; (BAM_URL=http://kept.invalid; COMMISSION_BPS=300; text >/dev/null); TEXT=$(text); value tiles.bam url; value tiles.bundle commission_bps)" "$(printf '"http://kept.invalid:50055"\n300')"
check "the commission nobody gave is 0" "$(before6 ice; TEXT=$(text); value tiles.bundle commission_bps)" "0"
check "a recorded commission that is not one -> 0" "$(before6 ice; state_set commission_bps 20000; TEXT=$(text); value tiles.bundle commission_bps)" "0"

echo "== DoubleZero =="
dz() { before6 ice; state_set dz_enabled "$1"; text >"$WORK/dz.toml"; diff "$GOLDEN/firebam-ice.toml" "$WORK/dz.toml" | grep '^[<>]'; }
check "with it: GRE, and the leader's shreds go to its group too" "$(dz true)" \
    "$(printf '%s\n' '>         listen_gre = "true"' '<     additional_shred_destinations_leader = ["203.0.113.7:1002"]' '>     additional_shred_destinations_leader = ["203.0.113.7:1002", "233.84.178.1:7733"]')"
check "without it: neither"             "$(dz false)" ""

echo "== refused =="
refuse() { before6 ice; ( eval "$2"; fd_cfg_resolve ) >"$WORK/out" 2>&1; check "$1" "$?|$(said "$3")" "1|1"; }
refuse "MEV_MODE=relayer"                 'MEV_MODE=relayer' 'FAIL.*FireBAM works with BAM'
refuse "no BAM node known"                'state_clear suggested_bam_url' 'FAIL.*MEV endpoints unset (BAM_URL)'
refuse "no block engine, no shred receiver" 'state_clear suggested_block_engine_url; state_clear suggested_shred_receiver' 'FAIL.*MEV endpoints unset (BLOCK_ENGINE_URL SHRED_RECEIVER_ADDRESS)'
refuse "phase 3 has not run"              'state_clear fd_accounts' 'FAIL.*run phase 3 first'
refuse "phase 5 has not run"              'state_clear vote_account_pubkey' 'FAIL.*run phase 5 first'
refuse "phase 0 has not run"              'state_clear fd_nic' 'FAIL.*run phase 0 first'
refuse "a commission above 10000"         'COMMISSION_BPS=20000' 'not valid: COMMISSION_BPS$'
refuse "a quote in a url"                 'BAM_URL='"'"'http://x"y.invalid'"'" 'not valid: BAM_URL$'
refuse "a vote account that is not one"   'state_set vote_account_pubkey 0OIl' 'not valid: VOTE_ACCOUNT_PUBKEY$'
refuse "a path with .."                   'state_set fd_base /mnt/../etc' 'not valid: fd_base$'
refuse "a card's name with a space"       'state_set fd_nic "eth0 x"' 'not valid: fd_nic$'
refuse "a DoubleZero choice that is not one" 'state_set dz_enabled maybe' 'not valid: DZ_ENABLED$'
refuse "a gossip port that is not one"    'GOSSIP_PORT=80000' 'not valid: GOSSIP_PORT$'
refuse "telemetry neither true nor false" 'FD_TELEMETRY=maybe' 'not valid: FD_TELEMETRY$'
refuse "the other three paths"            'state_set fd_snapshots /mnt/../s; state_set fd_accounts /mnt/../a; state_set sync_identity /../k' 'not valid: fd_snapshots fd_accounts sync_identity$'
refuse "a block engine without a scheme, a shred receiver without a port" 'BLOCK_ENGINE_URL=nowhere; SHRED_RECEIVER_ADDRESS=203.0.113.7' 'not valid: BLOCK_ENGINE_URL SHRED_RECEIVER_ADDRESS$'
refuse "two at once, both named"          'GOSSIP_PORT=0; RPC_PORT=x' 'not valid: GOSSIP_PORT RPC_PORT$'
check "  and nothing of it was recorded"  "$(state_get gossip_port -)|$(state_get commission_bps -)" "-|-"

echo "== the binary reads it =="
BIN="$WORK/opt/v26.11.4/bin/firedancer"; mkdir -p "$(dirname "$BIN")"; mkdir "$WORK/tmp"; export TMPDIR="$WORK/tmp"
# The stub: FD_RC, FD_OUT and FD_ERR say how it behaves; its arguments and the config it saw are kept.
cat >"$BIN" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$WORK/fdargs"
cp "$3" "$WORK/fdsaw" 2>/dev/null
if [[ -n "${FD_OUT:-}" ]]; then cat "$FD_OUT"; fi
if [[ -n "${FD_ERR:-}" ]]; then cat "$FD_ERR" >&2; fi
exit "${FD_RC:-0}"
STUB
chmod 755 "$BIN"; export WORK
cat >"$WORK/mem.txt" <<'MEM'
── Summary ─────────────────────────────────────────────
  Total Tiles              54
  Required Gigantic Pages  151
  Required Huge Pages      3532
  Required Normal Pages    18020

── Workspaces (122) ────────────────────────────────────
    5     1.0 GiB  gossip             1  gigantic     0     980606976      93130752

── Tiles (6) ───────────────────────────────────────────
   ID       MLOCK  NAME           KIND  WKSP   CPU  NUMA  LINKS / OBJECTS
    0    34.0 MiB  netlnk            0   108   any     0  in=[-99, -100]  out=[98]
    1     1.4 GiB  net               0   107     1     0  in=[98, -1]  out=[99]
    2     1.4 GiB  net               1   107     2     0  in=[98, -1]  out=[100]
    3   562.0 MiB  snapdc            0    85    20     0  in=[10]  out=[11]
    4   125.6 GiB  execrp            5    11    20     0  in=[40]  out=[93]
    5   125.6 GiB  execrp            9    11    47     0  in=[44]  out=[97]
MEM
printf 'WARNING 12-09 19:10:18.811271 0         fd_config_extract.c(65): Config file contains unrecognized key `net.bogus`\n\033[31mERR\033[0m     12-09 19:10:18.811345 0         fd_config.c(116): Failed to parse config file (/tmp/x): there are unrecognized keys logged above\n' >"$WORK/refusal.txt"
install6() { : >"$WORK/fdargs"; rm -f "$WORK/fdsaw"; ( fd_cfg_resolve && fd_cfg_install && printf '%s %s %s\n' "$_FD_MEM_1G" "$_FD_MEM_2M" "$_FD_MEM_CPUS" >"$WORK/pages" ) >"$WORK/out" 2>&1; }
CONFIG="$WORK/opt/v26.11.4/config.toml"
before6 ice; FD_OUT="$WORK/mem.txt" install6
check "it reads it -> installed, 0644, recorded"    "$?|$(deeploy_path_mode "$CONFIG")|$(state_get fd_config -)" "0|644|$CONFIG"
check "  what it read is what was installed"        "$(cmp "$WORK/fdsaw" "$CONFIG" && echo same)" "same"
check "  by 'mem --config', once"                   "$(sed 's/ [^ ]*$//' "$WORK/fdargs" | tr '\n' ';')" "mem --config;"
check "  the pages and the tiles' CPUs"             "$(cat "$WORK/pages")" "151 3532 1-2,20,47"
# What the 26.11.4 binary printed for the config of firebam-mlx5_core.toml on 24 cores and 48 threads, its summary and its tiles.
REAL=$( ( export FD_OUT="$HERE/fixtures/fd-mem-24c48t.txt"; fd_mem_read "$BIN" "$CONFIG"; printf '%s|%s|%s|%s' "$?" "$_FD_MEM_1G" "$_FD_MEM_2M" "$_FD_MEM_CPUS" ) )
check "  the same from what the real binary printed" "$REAL" "0|151|3532|1-23,25-31,33-37,47"
cp "$CONFIG" "$WORK/first.toml"
before6 bnxt_en; FD_RC=1 FD_ERR="$WORK/refusal.txt" install6
check "it refuses -> the old config stays"          "$?|$(cmp "$WORK/first.toml" "$CONFIG" && echo same)|$(state_get fd_config -)" "1|same|-"
check "  and the key it refused is named"           "$(said 'WARNING: fd_config_extract.c(65): Config file contains unrecognized key `net.bogus`')|$(said 'ERR: fd_config.c(116)')" "1|1"
rm -f "$CONFIG"; FD_RC=1 install6
check "it refuses without a word -> nothing written" "$?|$(ls "$CONFIG" 2>/dev/null)|$(said 'exited 1 and said nothing')" "1||1"
grep -v 'Huge Pages' "$WORK/mem.txt" >"$WORK/mem2.txt"; FD_OUT="$WORK/mem2.txt" install6
check "no page counts in what it prints -> refused" "$?|$(ls "$CONFIG" 2>/dev/null)|$(said 'does not say how many huge pages')" "1||1"
sed 's/ [0-9]* *0  in=/ any     0  in=/' "$WORK/mem.txt" >"$WORK/mem3.txt"; FD_OUT="$WORK/mem3.txt" install6
check "no tile has a CPU -> refused"                "$?|$(ls "$CONFIG" 2>/dev/null)" "1|"
chmod 644 "$BIN"; FD_OUT="$WORK/mem.txt" install6
check "no binary -> refused: phase 4 first"         "$?|$(ls "$CONFIG" 2>/dev/null)|$(said 'FAIL.*phase 4 builds it')" "1||1"
chmod 755 "$BIN"; before6 ice
( DRY_RUN=1 _STATE_SHADOW=""; fd_cfg_resolve && fd_cfg_install && fd_mem_gate ) >"$WORK/out" 2>&1
check "a dry run writes nothing and runs nothing"   "$?|$(ls "$CONFIG" 2>/dev/null)|$(grep -c . "$WORK/fdargs")|$(said "would update $CONFIG")" "0||0|1"
check "no temporary file is left"                   "$(find "$TMPDIR" -type f)" ""

echo "== the memory =="
gate() { before6 ice; _FD_MEM_1G=$2 _FD_MEM_2M=$3 _FD_MEM_CPUS=1-23; printf 'MemTotal:       %d kB\n' $(($1 * 1048576 + 1000)) >"$WORK/meminfo"; ( PROC_MEMINFO="$WORK/meminfo" fd_mem_gate ) >"$WORK/out" 2>&1; printf '%s|%s|%s' "$?" "$(said WARN)" "$(state_get fd_hugepages -)"; }
check "377 GiB, 151 + 5 pages"                      "$(gate 377 151 3532)" "0|0|156"
check "251 GiB, 151 + 2 pages"                      "$(gate 251 151 3532)" "0|0|153"
check "  the counts are recorded"                   "$(state_get fd_pages_1g)|$(state_get fd_pages_2m)|$(state_get fd_tile_cpus)" "151|3532|1-23"
check "244 GiB: 84 left -> a warning"               "$(gate 244 151 3532)|$(said '84 GiB left')" "0|1|153|1"
check "245 GiB: 85 left -> none"                    "$(gate 245 151 3532)" "0|0|153"
check "223 GiB: 63 left -> refused, nothing recorded" "$(gate 223 151 3532)|$(said '63 GiB left')" "1|0|-|1"
check "224 GiB: 64 left -> goes on"                 "$(gate 224 151 3532)" "0|1|153"
check "a larger need counts: 377 GiB, 320 pages"    "$(gate 377 320 3532)" "1|0|-"
check "no MemTotal -> refused, as not known"        "$(before6 ice; ( PROC_MEMINFO="$WORK/none" fd_mem_gate ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(said 'FAIL.*is not known')")" "1|1"

echo "== phase 6 of a FireBAM box =="
steps6() { ( for f in fd_nsenter_gate fd_cfg_resolve fd_cfg_install fd_mem_gate fd_unit_install fd_guard_install fd_grub; do eval "$f() { echo $f; }"; done; validatorcfg_run ) 2>&1 | tr '\n' ' '; }
before6 ice; check "nsenter's check, the config, its check, the memory, the unit, its guard, then the kernel command line" "$(steps6)" "fd_nsenter_gate fd_cfg_resolve fd_cfg_install fd_mem_gate fd_unit_install fd_guard_install fd_grub "
# Phase 6 as it runs, from the state before it, up to the unit: what comes after the unit is not
# this check's, and systemd is a stand-in. Every file of the state is compared, before and after.
SOLANA_SERVICE="$WORK/solana.service" LOGROTATE_FILE="$WORK/logrotate" HOST_RESOLV_CONF="$WORK/host-resolv.conf" FD_RESOLV_FILE="$WORK/fd-resolv.conf"
printf '#!/bin/sh\n' >"$WORK/nsenter"; chmod 755 "$WORK/nsenter"
states() { ( cd "$DEEPLOY_STATE_DIR" && find . -type f -exec cksum {} + | sort ); }
phase6() {                                        # <the host's nameserver line> <nsenter> -> rc|refused|what was written|the state
    local f written=""
    before6 ice; state_set disk_layout two-nvme; printf '%s\n' "$1" 'options edns0 trust-ad' >"$HOST_RESOLV_CONF"
    rm -f "$CONFIG" "$SOLANA_SERVICE" "$LOGROTATE_FILE" "$FD_RESOLV_FILE"; states >"$WORK/states"
    ( FD_NSENTER=$2
      run() { :; }; systemctl() { return 1; }; _fd_unit_show() { if [[ "$1" == LoadState ]]; then echo loaded; else fd_mounts; fi; }
      fd_mem_gate() { :; }; fd_guard_install() { :; }; fd_grub() { :; }
      FD_OUT="$WORK/mem.txt" validatorcfg_run ) >"$WORK/out" 2>&1
    printf '%s|%s|' "$?" "$(said "\[FAIL\] Refusing: $HOST_RESOLV_CONF has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub)")"
    for f in "$CONFIG" "$SOLANA_SERVICE" "$LOGROTATE_FILE" "$FD_RESOLV_FILE"; do [[ -e "$f" ]] && written+="${f##*/} "; done
    printf '%s|' "$written"; if states | cmp -s - "$WORK/states"; then echo "as it was"; else echo "recorded"; fi
}
check "the stub, and an nsenter that can be run: the config, the unit, its log's rotation, the resolv.conf, and the state" "$(phase6 'nameserver 127.0.0.53' "$WORK/nsenter")" "0|0|config.toml solana.service logrotate fd-resolv.conf |recorded"
check "  no nsenter: refused first, nothing written and nothing recorded" "$(phase6 'nameserver 127.0.0.53' "$WORK/none")" "1|1||as it was"
check "  not the stub, and no nsenter: it goes on" "$(phase6 'nameserver 203.0.113.53' "$WORK/none")" "0|0|config.toml solana.service logrotate |recorded"
# The refusal as the operator reads it: install through the dispatcher and DeePloy's exit
# handler, phase 6 on a stub host without nsenter; all of stderr.
refusal6() {                                      # <phases marked done> <install's arguments>... -> its status; stderr in $WORK/err
    local p
    before6 ice; state_set disk_layout two-nvme; printf '%s\n' 'nameserver 127.0.0.53' 'options edns0 trust-ad' >"$HOST_RESOLV_CONF"
    for p in $1; do mark_phase_done "$p"; done; shift
    ( FD_NSENTER="$WORK/none"; set -Eeuo pipefail; deeploy_init_traps; parse_args install "$@"; install_run ) >/dev/null 2>"$WORK/err"
    echo "$?"
}
NONS="  [FAIL] Refusing: $HOST_RESOLV_CONF has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub), so FireBAM's unit runs its configure through $WORK/none, and that is not a file that can be run here (/usr/bin/nsenter comes with util-linux). No file of phase 6 was changed."
cmds()  { grep -o "$DEEPLOY_CMD install[^.,;]*" "$@" | tr '\n' ';'; }    # the commands on the screen, as they would be copied
below() { [[ $(grep -n -F 'Refusing:' "$WORK/err" | cut -d: -f1) -lt $(grep -n -F 'Resume:' "$WORK/err" | cut -d: -f1) ]] && echo below; }
KEEP="keep --config <path> with the same path, and --dry-run, if the run that refused had them"   # the options to keep, by name; no others
check "a first pass through phase 6: the refusal points to the Resume line below it, the one command on the screen" \
    "$(refusal6 "0 1 2 3 4 5")|$(grep -cxF "$NONS Once nsenter is there, run the Resume line below; $KEEP." "$WORK/err")|$(grep -cxF "  Resume:   $DEEPLOY_CMD install --resume" "$WORK/err")|$(below)|$(cmds "$WORK/err")|$(grep -c 'same options' "$WORK/err")" \
    "1|1|1|below|$DEEPLOY_CMD install --resume;|0"
check "  a re-run, phase 6 marked done: the refusal's line has one command, --only 6, and says the Resume line below would skip it" \
    "$(refusal6 "0 1 2 3 4 5 6 7 8" --only 6)|$(grep -cxF "$NONS Once nsenter is there, run phase 6 alone: $DEEPLOY_CMD install --only 6; $KEEP. The Resume line below would skip phase 6." "$WORK/err")|$(grep -F 'Refusing:' "$WORK/err" | cmds)|$(below)|$(grep -c again "$WORK/err")|$(grep -c 'same options' "$WORK/err")" \
    "1|1|$DEEPLOY_CMD install --only 6;|below|0|0"
# DeePloy's path with a space in it: the commands on the screen are copied whole (deeploy_cmd).
SPACED="$WORK/a dir/it's/deeploy.sh"
words() { eval "set -- $1"; printf '%s|' "$@"; }      # a command as printed -> its words, as a shell reads them
check "  a path with a space: the refusal's command and the Resume line keep it whole" \
    "$(DEEPLOY_CMD="$SPACED" refusal6 "0 1 2 3 4 5 6 7 8" --only 6)|$(words "$(grep -F 'Refusing:' "$WORK/err" | sed -E 's/.* run phase 6 alone: (.* install --only 6);.*/\1/')")|$(words "$(sed -n 's/^  Resume:   //p' "$WORK/err")")" \
    "1|$SPACED|install|--only|6||$SPACED|install|--resume|"

echo "== phase 5 of a FireBAM box =="
before6 ice
( for f in keys_resolve_config keys_config_cli keys_generate keys_validate dz_keypair_check_soft; do eval "$f() { echo $f; }"; done
  fd_print_key_move() { echo FD-KEY-MOVE; }; SYNC_IDENTITY=/x; _keys_pubkey() { [[ "$1" == /x ]] && echo PUB; }; keys_print_manual() { echo AGAVE-SWAP; }
  keys_run ) >"$WORK/out" 2>&1
check "the Agave path's steps, and FireBAM's key move in place of its own" "$(grep -oE '^[a-zA-Z_-]+$' "$WORK/out" | tr '\n' ' ')" "keys_resolve_config keys_config_cli keys_generate keys_validate dz_keypair_check_soft FD-KEY-MOVE "
check "the sync identity's pubkey is recorded"      "$(state_get sync_pubkey -)" "PUB"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
