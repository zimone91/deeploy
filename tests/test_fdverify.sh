#!/usr/bin/env bash
# Self-contained tests for lib/fdverify.sh (CLIENT=firebam: 'verify'): no root, no
# FireBAM. Every probe is a mock or a fixture.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never DEEPLOY_CMD=deeploy.sh
unset CLIENT FIREBAM_TAG FD_ROOT

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
require_root() { :; }
said() { grep -c -- "$1" "$WORK/out"; }
sleep() { :; }
# run_vf <check> — "failures/warnings"; what it said is in $WORK/out
run_vf() { _VF_WARN=0; _VF_FAIL=0; "$@" >"$WORK/out" 2>&1; printf '%s/%s' "$_VF_FAIL" "$_VF_WARN"; }
fresh() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; state_set client firebam; state_set fd_nic enp1s0; state_set nic_driver mlx5_core; }

echo "== what it asks =="
asks() { ( for f in systemctl curl journalctl readlink; do eval "$f() { echo \"$f \$*\"; }"; done; "$@" ); }
check "systemd, of solana.service" "$(asks _fdv_show MainPID)" "systemctl show -p MainPID --value solana.service"
check "its program"                "$(asks _fdv_exe 42)" "readlink /proc/42/exe"
check "its metrics, on this box"   "$(asks _fdv_metrics)" "curl -sS -m 5 http://127.0.0.1:7999/metrics"
check "  and whether they answer"  "$(asks _fdv_metrics_code)" "curl -sS -o /dev/null -m 5 -w %{http_code} http://127.0.0.1:7999/metrics"
check "the journal of one start"   "$(asks _fdv_journal abc)" "journalctl _SYSTEMD_INVOCATION_ID=abc -o cat --no-pager -q"

echo "== is it running =="
_fdv_show() { case "$1" in ActiveState) echo "$ACTIVE" ;; MainPID) echo 4242 ;; NRestarts) echo "$RESTARTS" ;; InvocationID) echo abc ;; esac; }
_fdv_exe() { [[ "$1" == 4242 ]] && echo "$EXE"; }
_fdv_metrics_code() { echo "$CODE"; }
_fdv_journal() { [[ "$1" == abc ]] && printf '%b' "$JOURNAL"; }
running() { fresh; ACTIVE=active RESTARTS=0 EXE=/opt/firebam/v26.11.4/bin/firedancer CODE=200 JOURNAL='NOTICE  12-11 01:00:00.1 0 main.c(1): hello\nWARNING 12-11 01:00:01.1 0 bam.c(2): no stake\n'; }
running; check "it runs, and all is well"                 "$(run_vf fd_verify_process)" "0/0"
running; ACTIVE=failed;   check "the unit is not active"    "$(run_vf fd_verify_process)|$(said 'is not running')" "1/0|1"
running; EXE=/opt/firebam/v26.11.1/bin/firedancer; check "another binary runs" "$(run_vf fd_verify_process)|$(said 'v26.11.1/bin/firedancer, not /opt/firebam/v26.11.4')" "1/0|1"
running; EXE="";          check "its binary is not known"  "$(run_vf fd_verify_process)|$(said 'unknown, not')" "1/0|1"
running; RESTARTS=2;      check "systemd restarted it"     "$(run_vf fd_verify_process)|$(said 'restarted it 2 times')" "1/0|1"
running; CODE=000;        check "its metrics do not answer" "$(run_vf fd_verify_process)|$(said 'do not answer')" "1/0|1"
running; JOURNAL+='\033[31mERR\033[0m     12-11 01:00:02.1 0 net.c(3): broken\n'; check "an error in its log" "$(run_vf fd_verify_process)|$(said '1 error line(s).*net.c(3): broken')" "1/0|1"
running; JOURNAL+='NOTICE  12-11 ERR is only a word here\n'; check "the word ERR inside a line is none" "$(run_vf fd_verify_process)" "0/0"
running; JOURNAL="";      check "no line of this start in the journal -> not known, a warning" "$(run_vf fd_verify_process)|$(said 'is not known')" "0/1|1"

echo "== no core dumps: the process read as Agave's is (verify_core) =="
_vf_proc_limits() { [[ "$1" == 4242 ]] && printf 'Max core file size        %s           %s           bytes\nMax open files            1024                 1024                 files\n' "${CORE% *}" "${CORE#* }"; }
_vf_coredump_filter() { [[ "$1" == 4242 ]] && echo "$FILTER"; }
nocore() { running; CORE="0 0" FILTER=00000010; }
nocore; check "core limit 0/0, a core would hold the ELF headers alone -> no warning" "$(run_vf fd_verify_core)|$(said 'core dump limit (soft/hard) = 0/0$')|$(said 'coredump_filter = 00000010$')" "0/0|1|1"
nocore; CORE="unlimited unlimited"; check "a core limit -> a warning that names it" "$(run_vf fd_verify_core)|$(said 'core dump limit (soft/hard) = unlimited/unlimited (expected 0/0)')" "0/1|1"
nocore; CORE="0 unlimited";         check "  the hard limit alone -> a warning too"  "$(run_vf fd_verify_core)" "0/1"
nocore; FILTER=00000033;            check "the kernel's default filter -> a warning" "$(run_vf fd_verify_core)|$(said 'coredump_filter = 00000033 (expected 00000010)')" "0/1|1"
nocore; check "it does not run -> nothing read here: fd_verify_process says so" "$(_fdv_show() { echo 0; }; run_vf fd_verify_core)|$(grep -c . "$WORK/out")" "0/0|0"

echo "== the network =="
NET_SYSFS_ROOT="$WORK/net"; FD_VERIFY_SECONDS=5
_fd_xdp_mode() { [[ "$1" == enp1s0 ]] && echo "$XDP"; }
# Firedancer's own count has a line for each net tile, among others whose names begin like it. sysfs rx_packets grows by another
# number here, as it does on mlx5_core.
_fdv_metrics() { cat "$WORK/metrics"; }
count() {                                         # <"tile 0's tile 1's", or "" for no answer>
    local a b; read -r a b <<<"$1"; : >"$WORK/metrics"; [[ -n "$a" ]] || return 0
    printf '# HELP net_pkt_rx_total Packets\n# TYPE net_pkt_rx_total counter\nnet_pkt_rx_total{kind="net",kind_id="0"} %s\nnet_pkt_rx_total{kind="net",kind_id="1"} %s\nnet_pkt_rx_bytes_total{kind="net",kind_id="0"} %s000\nnet_pkt_rx_dropped_total{kind="net",kind_id="1",pkt_rx_drop_reason="x"} %s\nquic_pkt_rx_total{kind="quic",kind_id="0"} %s\n' "$a" "$b" "$a" "$b" "$b" >"$WORK/metrics"
}
card() { fresh; state_set nic_driver "$1"; rm -rf "$WORK/net"; mkdir -p "$WORK/net/enp1s0/statistics"; local n; for n in rx_dropped rx_missed_errors rx_fifo_errors; do echo 10 >"$WORK/net/enp1s0/statistics/$n"; done; echo 1000 >"$WORK/net/enp1s0/statistics/rx_packets"; LOST=0
    FIRST="6000000000 500" THEN="6000003000 1500"
    XDP=$2; sleep() { echo $((10 + LOST)) >"$WORK/net/enp1s0/statistics/rx_missed_errors"; echo 1758 >"$WORK/net/enp1s0/statistics/rx_packets"; count "$THEN"; }; }
net() { count "$FIRST"; run_vf fd_verify_network; printf '|%s' "$(grep -c . "$WORK/out")"; }        # "failures/warnings|lines"
for c in mlx5_core:1 ice:1 ice:2 bnxt_en:2 i40e:1 i40e:2; do card "${c%:*}" "${c#*:}"; check "${c%:*}, XDP mode ${c#*:} -> as it should be" "$(net)|$(said 'lost no packet in 5 s (4000 came through)$')" "0/0|2|1"; done
for c in mlx5_core:2 bnxt_en:1; do card "${c%:*}" "${c#*:}"; check "${c%:*}, XDP mode ${c#*:} -> wrong" "$(net)" "1/0|2"; done
card mlx5_core ""; check "no XDP program"                  "$(net)|$(said 'no XDP program')" "1/0|2|1"
card mlx5_core 1; LOST=7; check "packets lost while it looks" "$(net)|$(said 'lost 7 packets in 5 s (4000 came through)$')" "0/1|2|1"
card mlx5_core 1; THEN=$FIRST; check "none came through"   "$(net)|$(said '(0 came through)$')" "0/0|2|1"
card mlx5_core 1; FIRST=""; check "its metrics did not answer at first -> how many is not known, and no more than that" "$(net)|$(said 'lost no packet in 5 s (how many came through is not known)$')" "0/0|2|1"
card mlx5_core 1; THEN="";  check "  the second time"      "$(net)|$(said '(how many came through is not known)$')" "0/0|2|1"
card mlx5_core 1; FIRST="0 0" THEN=""; check "  the second time, after none" "$(net)|$(said '(how many came through is not known)$')" "0/0|2|1"
card mlx5_core 1; THEN="900 100"; check "  it was started again meanwhile" "$(net)|$(said '(how many came through is not known)$')" "0/0|2|1"
card mlx5_core 1; rm "$WORK/net/enp1s0/statistics/rx_fifo_errors"; check "a counter that is not there -> not known" "$(net)|$(said 'could not be read')" "0/1|2|1"
card mlx5_core 1; sleep() { rm "$WORK/net/enp1s0/statistics/rx_missed_errors"; }; check "a counter that goes away while it looks -> not known" "$(net)|$(said 'could not be read')" "0/1|2|1"
sleep() { :; }

echo "== sysctl, the units =="
_vf_sysctl() { case "$1" in net.core.rmem_max) echo 8388608 ;; vm.min_free_kbytes) echo 262144 ;; vm.compaction_proactiveness) echo "$COMPACTION" ;; net.ipv4.tcp_rmem) printf '4096\t131072\t33554432\n' ;; esac; }
COMPACTION=0;  check "as phase 2 set it"                   "$(run_vf fd_verify_sysctl)|$(said 'as phase 2 set it')" "0/0|1"
COMPACTION=20; check "one key is another"                  "$(run_vf fd_verify_sysctl)|$(said 'as phase 2 set it')|$(said "vm.compaction_proactiveness is '20', not '0'")" "0/1|0|1"
COMPACTION=""; check "one key cannot be read"              "$(run_vf fd_verify_sysctl)|$(said "is 'unknown', not '0'")" "0/1|1"
systemctl() { case "$1" in is-enabled) case "$2" in "$OFF.service") echo disabled; return 1 ;; *) echo enabled ;; esac ;; is-failed) [[ "$3" == "$FAILED.service" ]] ;; esac; }
OFF="" FAILED="";                   check "every unit is in place"      "$(run_vf fd_verify_units)|$(said 'are in place')" "0/0|1"
OFF=solana FAILED="";               check "FireBAM does not start at boot"    "$(run_vf fd_verify_units)|$(said 'solana.service is disabled')|$(said 'are in place')" "0/1|1|0"
OFF=deeploy-fd-guard FAILED="";     check "the guard is not enabled"          "$(run_vf fd_verify_units)|$(said 'deeploy-fd-guard.service is disabled')|$(said 'are in place')" "0/1|1|0"
OFF="" FAILED=deeploy-fd-irqpin;    check "the interrupts' unit failed"       "$(run_vf fd_verify_units)|$(said 'deeploy-fd-irqpin.service failed')|$(said 'are in place')" "0/1|1|0"
unset -f systemctl

echo "== caught up, and as whom =="
fd_lag_read() { _FD_LAG=$LAG; _FD_LAG_SAYS="lag ${LAG:-unknown}"; }
for l in 0:0/0 50:0/0 -3:0/0 51:0/1 :0/1; do LAG=${l%:*}; check "${LAG:-no answer}" "$(run_vf fd_verify_catchup)" "${l#*:}"; done
fresh; state_set sync_pubkey SYNC1; _vf_identity() { echo "$LIVE"; }
LIVE=SYNC1;  check "the sync identity, the staked one not recorded: not known which is right" "$(run_vf fd_verify_identity)|$(said 'on the sync identity')|$(said '\[')" "0/0|1|0"
LIVE=OTHER9; check "  another: it can be the staked one"  "$(run_vf fd_verify_identity)|$(said 'identity OTHER9: the staked one.s pubkey is not recorded')|$(said '\[')" "0/0|1|0"
state_set staked_pubkey STAKE2; LIVE=STAKE2; check "the staked one" "$(run_vf fd_verify_identity)|$(said 'the staked identity')" "0/0|1"
LIVE=SYNC1;  check "the sync one, where the staked one is known -> said" "$(run_vf fd_verify_identity)|$(said 'expected before the key move')" "0/1|1"
LIVE=OTHER9; check "neither of the two -> wrong"          "$(run_vf fd_verify_identity)|$(said 'neither the sync identity nor the staked one')" "1/0|1"
LIVE="";     check "no answer -> not known"               "$(run_vf fd_verify_identity)|$(said 'is not known')" "0/1|1"
unset -f _vf_identity
# The form of Firedancer's answer, through the reader the Agave path has (common.sh).
curl() { printf '{"jsonrpc":"2.0","result":{"identity":"Vote111111111111111111111111111111111111111"},"id":1}\n'; }
check "Firedancer's answer to getIdentity is read"        "$(deeploy_live_identity)" "Vote111111111111111111111111111111111111111"
unset -f curl

echo "== the two numbers =="
metrics() { _fdv_metrics() { printf '# HELP accdb_account_used Account versions\n# TYPE accdb_account_used gauge\naccdb_account_used_other{kind="x"} 1\naccdb_account_used{kind="accdb",kind_id="0"} %s\naccdb_account_capacity{kind="accdb",kind_id="0"} %s\nbam_is_keepalive_rtt_valid{kind="bam",kind_id="0"} %s\nbam_keepalive_rtt_smoothed_nanos{kind="bam",kind_id="0"} %s\n' "${M[@]}"; }; }
metrics
M=(1239208970 1600000000 1 8123456);  check "77 % and 8 ms"    "$(run_vf fd_verify_numbers)|$(said 'is 77 % full')|$(said 'BAM is 8 ms away')" "0/0|1|1"
M=(1440000000 1600000000 1 8123456);  check "90 % -> a warning" "$(run_vf fd_verify_numbers)|$(said 'is 90 % full')" "0/1|1"
M=(1439999999 1600000000 1 27999999); check "89 % and 27 ms -> none" "$(run_vf fd_verify_numbers)" "0/0"
M=(1239208970 1600000000 1 28000000); check "28 ms -> a warning" "$(run_vf fd_verify_numbers)|$(said 'BAM is 28 ms away')" "0/1|1"
M=(1239208970 1600000000 0 99000000); check "the round trip is not valid yet -> none" "$(run_vf fd_verify_numbers)|$(said 'has not been measured')" "0/0|1"
M=(1239208970 0 1 8123456);           check "a capacity of 0 -> not known"  "$(run_vf fd_verify_numbers)|$(said 'could not be read')" "0/1|1"
_fdv_metrics() { :; };                check "no metrics -> not known"       "$(run_vf fd_verify_numbers)|$(said 'could not be read')|$(said 'has not been measured')" "0/1|1|1"

echo "== verify as a whole =="
CHECKS="fd_verify_process fd_verify_core verify_isolation fd_verify_network fd_verify_sysctl fd_verify_units fd_verify_catchup fd_verify_identity fd_verify_numbers verify_vote_account verify_needrestart"
whole() { fresh; ( CLIENT=firebam; for f in $CHECKS; do eval "$f() { echo CALLED $f; }"; done; eval "$1"; verify_run ) >"$WORK/out" 2>&1; printf '%s' "$?"; }
check "every check, in order, and it passes"       "$(whole :)|$(grep '^CALLED' "$WORK/out" | sed 's/CALLED //' | tr '\n' ' ')" "0|$CHECKS "
check "a warning -> it passes"                     "$(whole 'fd_verify_sysctl() { vf_warn x; }')|$(said '1 warning(s), 0 failure(s)')" "0|1"
check "what an earlier check counted is not in it"  "$(whole '_VF_FAIL=3 _VF_WARN=3')|$(said '0 warning(s), 0 failure(s)')" "0|1"
check "a dry run makes none of them"               "$(whole 'DRY_RUN=1')|$(said CALLED)|$(said 'would check the running FireBAM')" "0|0|1"
check "a failure -> it does not"                   "$(whole 'fd_verify_network() { vf_fail x; }')|$(said '0 warning(s), 1 failure(s)')|$(said 'WARN.*Verification found 1 failure')" "1|1|1"
check "the checks of Agave's process and log are not made" "$(whole :; grep -cE 'CALLED verify_(process|limits|priority|block_creation_loop|nic_irqs|perf_tweaks|sysctl|hugepages|catchup|bam|identity|poh)' "$WORK/out")" "00"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
