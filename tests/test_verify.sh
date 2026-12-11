#!/usr/bin/env bash
# Self-contained tests for lib/verify.sh — the _vf_* probe wrappers are
# overridden to inject a "good" or "bad" system, asserting ok vs warn/fail.
#
# Mocks shadow real commands and are invoked indirectly.
# shellcheck disable=SC2329
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never

# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
source "$ROOT/lib/common.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/constants.sh
source "$ROOT/lib/constants.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/verify.sh
source "$ROOT/lib/verify.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
reset() { _VF_WARN=0; _VF_FAIL=0; }

DRY_RUN=0 common_init
# The rc9 box's isolated set: its IRQ placement is what the R10-3 cases below
# measure. Here it is only a value verify_isolation compares with the kernel's.
state_set isolated_set "1-2,10,25-26,34"
# Hermetic: no PoH-pin file of a real older install is looked for under /root or /etc.
export SOLANA_SERVICE="$WORK/units/solana.service"; state_set solana_home "$WORK/home"
# ... and none of the box's needrestart configuration (a directory that does not exist = not installed).
export NEEDRESTART_DIR="$WORK/no-needrestart"
# The real probe, kept under another name for its own test (the next block mocks it).
eval "$(declare -f _vf_blk_creation_thread | sed '1s/^_vf_blk_creation_thread/_real_vf_blk_creation_thread/')"

# "Good" system
_vf_pid()          { echo 12345; }
_vf_proc_limits()  { printf 'Max core file size        0           0           bytes\nMax open files            2000000     2000000     files\nMax locked memory         unlimited   unlimited   bytes\n'; }
_vf_coredump_filter() { echo 00000010; }
_vf_proc_nice()    { echo "-10"; }
_vf_oom_score()    { echo "-1000"; }
_vf_blk_creation_thread() { echo 999; }
_vf_isolated()     { echo "1-2,10,25-26,34"; }
# Fake cpufreq sysfs (R10-2): mkcpus <gov of cpu0> <gov of the others> <count>
mkcpus() { local i; rm -rf "$WORK/cpu"
    for ((i = 0; i < $3; i++)); do mkdir -p "$WORK/cpu/cpu$i/cpufreq"
        if (( i == 0 )); then echo "$1"; else echo "$2"; fi >"$WORK/cpu/cpu$i/cpufreq/scaling_governor"; done; }
mkcpus performance performance 4; export VF_CPU_SYSFS="$WORK/cpu"
_vf_thp()          { echo "always madvise [never]"; }
_vf_ksm()          { echo 0; }
_vf_numa()         { echo 0; }
_vf_sysctl()       { case "$1" in net.core.rmem_max) echo 134217728;; fs.nr_open) echo 2000000;; esac; }
_vf_catchup()      { echo "caught up (us:100 them:100)"; }

echo "== good system: every check clean =="
reset; verify_process      >/dev/null 2>&1; check "process running"  "$_VF_FAIL/$_VF_WARN" "0/0"
reset; verify_limits       >/dev/null 2>&1; check "limits ok"        "$_VF_WARN" "0"
reset; verify_priority     >/dev/null 2>&1; check "priority ok"      "$_VF_WARN" "0"
reset; verify_isolation    >/dev/null 2>&1; check "isolation ok"     "$_VF_FAIL" "0"
reset; verify_block_creation_loop >"$WORK/bcl" 2>&1; check "block creation loop ok" "$_VF_WARN|$(grep -c 'Alpenglow block creation loop running' "$WORK/bcl")" "0|1"
reset; verify_perf_tweaks  >/dev/null 2>&1; check "perf tweaks ok"   "$_VF_WARN" "0"
reset; verify_sysctl       >/dev/null 2>&1; check "sysctl ok"        "$_VF_WARN" "0"
reset; verify_catchup      >/dev/null 2>&1; check "catchup ok"       "$_VF_WARN" "0"
reset; verify_poh_leftovers >"$WORK/lo" 2>&1; check "no PoH-pin leftovers: ok and silent" "$_VF_WARN|$(wc -c <"$WORK/lo" | tr -d ' ')" "0|0"

echo "== env-class: verify_run resolves SOLANA_BIN absolute with HOME UNSET (systemd) =="
# verify runs inside Phase 8 via the resume service, where $HOME is empty. The
# source-time default would be '/.local/...'; verify_run must re-resolve HOME-free.
( unset SOLANA_BIN
  state_set solana_bin "/root/.local/share/solana/install/active_release/bin"
  HOME="" verify_run >/dev/null 2>&1
  echo "$SOLANA_BIN" ) >"$WORK/vbin" 2>&1
check "verify SOLANA_BIN from state (HOME unset)" "$(cat "$WORK/vbin")" "/root/.local/share/solana/install/active_release/bin"
check "verify never '/.local' (empty-HOME) path"  "$(grep -c '^/\.local' "$WORK/vbin")" "0"

echo "== bad system: failures + warnings detected =="
_vf_pid() { echo ""; }
reset; verify_process >/dev/null 2>&1; check "no process -> FAIL" "$_VF_FAIL" "1"
_vf_pid() { echo 12345; }
_vf_isolated() { echo "10,34"; }
reset; verify_isolation >/dev/null 2>&1; check "isolation mismatch -> FAIL" "$_VF_FAIL" "1"
_vf_isolated() { echo "1-2,10,25-26,34"; }
VF_PID=12345   # restore (the no-process test left it empty)
_vf_blk_creation_thread() { echo ""; }
reset; verify_block_creation_loop >"$WORK/bcl" 2>&1; check "no solBlkCreatLoop thread -> warn, naming it" "$_VF_WARN|$(grep -c 'no solBlkCreatLoop thread in pid 12345' "$WORK/bcl")" "1|1"
VF_PID=""; reset; verify_block_creation_loop >"$WORK/bcl" 2>&1; check "no validator process -> the thread is not looked for" "$_VF_WARN|$(wc -c <"$WORK/bcl" | tr -d ' ')" "0|0"
VF_PID=12345
_vf_blk_creation_thread() { echo 999; }
mkcpus powersave powersave 4
reset; verify_perf_tweaks >/dev/null 2>&1; check "bad governor -> >=1 warn" "$([[ $_VF_WARN -ge 1 ]] && echo y || echo n)" "y"
mkcpus performance performance 4
_vf_catchup() { echo "85 slots behind (us:10 them:95)"; }
reset; verify_catchup >/dev/null 2>&1; check "behind -> warn" "$_VF_WARN" "1"
_vf_catchup() { echo "caught up (us:100 them:100)"; }

echo "== R5: the solBlkCreatLoop probe reads the validator's thread list =="
# The probe asks for the threads of one pid, `ps -T -p <pid> -o spid,comm`; the mock answers that call and no other.
ps() { [[ "$*" == "-T -p 100 -o spid,comm" ]] || return 1; printf '   SPID COMMAND\n  101 agave-validator\n  102 solBlkCreatLoop\n  103 solPohTickProd\n'; }
check "probe: the thread id of solBlkCreatLoop"            "$(_real_vf_blk_creation_thread 100)" "102"
ps() { [[ "$*" == "-T -p 100 -o spid,comm" ]] || return 1; printf '   SPID COMMAND\n  101 agave-validator\n  103 solPohTickProd\n'; }
check "probe: no such thread -> nothing (solPohTickProd is not it)" "$(_real_vf_blk_creation_thread 100)" ""
ps() { return 1; }
check "probe: ps fails (pid gone) -> nothing, no abort under set -Eeuo pipefail" "$( ( set -Eeuo pipefail; _real_vf_blk_creation_thread 100 ); echo "rc=$?" )" "rc=0"
unset -f ps

echo "== R5: leftovers of an older DeePloy's PoH pinning =="
LH="$WORK/home"; LU="$WORK/units"; mkdir -p "$LH" "$LU"
for f in "$LH/set_poh_affinity.sh" "$LH/wait_and_pin_poh.sh" "$LU/solana-poh-pin.service" "$LU/solana-poh-pin.timer"; do
    : >"$f"; reset; verify_poh_leftovers >"$WORK/lo" 2>&1
    check "leftover ${f##*/} alone -> one WARN with the re-run hint" "$_VF_WARN|$(grep -c 'leftover PoH-pin unit from an older DeePloy: re-run phase 6 to remove it' "$WORK/lo")|$(grep -c "found: .*${f##*/}" "$WORK/lo")" "1|1|1"
    rm -f "$f"
done
reset; verify_poh_leftovers >"$WORK/lo" 2>&1
check "after they are gone: ok and silent again" "$_VF_WARN|$(wc -c <"$WORK/lo" | tr -d ' ')" "0|0"
: >"$LH/set_poh_affinity.sh"; : >"$LH/wait_and_pin_poh.sh"; : >"$LU/solana-poh-pin.service"; : >"$LU/solana-poh-pin.timer"
reset; verify_poh_leftovers >"$WORK/lo" 2>&1
check "all four there -> still ONE warning, all four listed" "$_VF_WARN|$(grep -c 'leftover PoH-pin unit' "$WORK/lo")|$(grep -o 'solana-poh-pin\.\(service\|timer\)\|set_poh_affinity.sh\|wait_and_pin_poh.sh' "$WORK/lo" | sort -u | wc -l | tr -d ' ')" "1|1|4"
verify_run >"$WORK/run" 2>&1
check "verify_run runs the leftovers check and the thread check" "$(grep -c 'leftover PoH-pin unit' "$WORK/run")|$(grep -c 'Alpenglow block creation loop running' "$WORK/run")" "1|1"
check "verify_run: nothing about a PoH thread's affinity or a timer being active (the leftovers lines aside)" "$(grep -v 'found:\|leftover PoH-pin unit' "$WORK/run" | grep -ci 'solPohTickProd\|poh-pin\|PoH thread\|PoH core')" "0"
rm -f "$LH/set_poh_affinity.sh" "$LH/wait_and_pin_poh.sh" "$LU/solana-poh-pin.service" "$LU/solana-poh-pin.timer"
check "the old checks are gone" "$(declare -F verify_poh_affinity verify_pohpin_timer _vf_poh_thread _vf_timer_active _vf_taskset 2>/dev/null | wc -l | tr -d ' ')" "0"

echo "== R9: needrestart must never restart the validator =="
# verify_needrestart has its own default for the directory whose presence says that needrestart is installed. Where this suite runs there
# may be no /etc/needrestart, and then no output tells that default from any other path; so it is read from the source.
# shellcheck disable=SC2016  # the pattern is the source text, ${...} included
check "default dir of verify_needrestart is /etc/needrestart (the source)" \
      "$(grep -c 'local dir="${NEEDRESTART_DIR:-/etc/needrestart}"' "$ROOT/lib/verify.sh")" "1"
NRD="$WORK/etc-needrestart"; NRF="$NRD/conf.d/90-deeploy-solana.conf"
# shellcheck disable=SC2016  # Perl, not shell: $nrconf stays literal
OVR='$nrconf{override_rc}{qr(^solana\.service$)} = 0;'
reset; verify_needrestart >"$WORK/nr" 2>&1
check "needrestart not installed: silent, no warning"      "$_VF_WARN|$(wc -c <"$WORK/nr" | tr -d ' ')" "0|0"
export NEEDRESTART_DIR="$NRD"; mkdir -p "$NRD"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "installed, no drop-in: WARN naming the file and the risk" "$_VF_WARN|$(grep -c "$NRF does not carry the override for solana.service" "$WORK/nr")|$(grep -c 'a library update can restart the validator' "$WORK/nr")" "1|1|1"
mkdir -p "$NRD/conf.d"; printf '%s\n' '# Written by DeePloy.' "$OVR" >"$NRF"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "the drop-in with the override line: ok, no warning" "$_VF_WARN|$(grep -c 'needrestart will not restart solana.service' "$WORK/nr")" "0|1"
printf '%s\n' "# $OVR" >"$NRF"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "the line only commented out: WARN"                  "$_VF_WARN" "1"
# shellcheck disable=SC2016  # Perl, not shell: $nrconf stays literal
printf '%s\n' '$nrconf{override_rc}{qr(^solana\.service$)} = 1;' >"$NRF"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "the override set to restart (= 1): WARN"            "$_VF_WARN" "1"
: >"$NRF"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "an empty drop-in: WARN"                             "$_VF_WARN" "1"
# shellcheck disable=SC2016  # Perl, not shell: $nrconf stays literal
printf '%s\n' '# an operator line' "$OVR" '$nrconf{restart} = "l";' >"$NRF"
reset; verify_needrestart >"$WORK/nr" 2>&1
check "the line among others the operator added: ok"       "$_VF_WARN" "0"
verify_run >"$WORK/run" 2>&1
check "verify_run runs it" "$(grep -c 'needrestart will not restart solana.service' "$WORK/run")" "1"
rm -f "$NRF"
verify_run >"$WORK/run" 2>&1
check "verify_run: the missing drop-in is a WARN in the run too" "$(grep -c 'does not carry the override for solana.service' "$WORK/run")" "1"
export NEEDRESTART_DIR="$WORK/no-needrestart"

echo "== R10-2: the governor of every cpufreq CPU, not cpu0 alone =="
mkcpus performance ondemand 12
reset; verify_governors >"$WORK/gov" 2>&1
check "R10-2: cpu0 performance, 11 ondemand -> WARN with the count" "$_VF_WARN|$(grep -c 'governor = performance on 1/12 CPUs' "$WORK/gov")" "1|1"
check "R10-2: the others listed, in CPU order" "$(grep -c 'the others: cpu1(ondemand) cpu2(ondemand) .* cpu10(ondemand) cpu11(ondemand)$' "$WORK/gov")" "1"
mkcpus performance performance 12; mkdir -p "$WORK/cpu/cpu12"     # cpu12: no cpufreq dir, not counted
reset; verify_governors >"$WORK/gov" 2>&1
check "R10-2: all performance -> ok, CPUs without cpufreq skipped" "$_VF_WARN|$(grep -c 'governor = performance on 12/12 CPUs' "$WORK/gov")" "0|1"
rm -rf "$WORK/cpu"; mkdir -p "$WORK/cpu"
reset; verify_governors >"$WORK/gov" 2>&1
check "R10-2: no cpufreq CPU at all -> WARN" "$_VF_WARN|$(grep -c 'no cpufreq CPU found' "$WORK/gov")" "1|1"
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; verify_governors ) 2>&1 )
check "R10-2: real probe, empty sysfs, ERR trap -> no stray [FAIL] line" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"
mkcpus performance ondemand 4
verify_run >"$WORK/run" 2>&1
check "R10-2: verify_run (the post-reboot check) reads every CPU" "$(grep -c 'governor = performance on 1/4 CPUs' "$WORK/run")" "1"
mkcpus performance performance 4

echo "== R10-3: every mlx5 IRQ of the default-route NIC off the isolated CPUs, XDP cores included =="
# Fake /proc: pirq <n> <name> <effective cpu>. _vf_isolated says 1-2,10,25-26,34.
P="$WORK/proc"; export VF_PROC="$P"
pirq() { mkdir -p "$P/irq/$1"; echo "$3" >"$P/irq/$1/effective_affinity_list"
    printf ' %s:  0  0  IR-PCI-MSIX-%s  0-edge  %s\n' "$1" "${2#*@pci:}" "$2" >>"$P/interrupts"; }
ip()      { echo "default via 10.0.0.1 dev enp133s0f0np0 proto static"; }
ethtool() { printf 'driver: mlx5_core\nbus-info: %s\n' "${MOCK_BUS-0000:85:00.0}"; }
state_set nic_driver mlx5_core; state_set xdp_cores 1-2      # as on the rc9 box: exempts nothing
# The rc9 box after the old map (§9): comp10/25-28 moved, comp1/comp2 kept on the
# XDP cores 1/2, comp34 left on CPU34; the other port's comp0 is put on an
# isolated CPU — not this NIC's, not flagged.
rm -rf "$P"; mkdir -p "$P"; : >"$P/interrupts"
pirq 253 mlx5_async0@pci:0000:85:00.0 20; pirq 254 mlx5_comp0@pci:0000:85:00.0 0
pirq 256 mlx5_async0@pci:0000:85:00.1 21; pirq 257 mlx5_comp0@pci:0000:85:00.1 10
for i in $(seq 1 47); do pirq $((260 + i)) "mlx5_comp$i@pci:0000:85:00.0" "$i"; done
for p in 270:11 285:7 286:8 287:9 288:12; do echo "${p#*:}" >"$P/irq/${p%:*}/effective_affinity_list"; done
reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3b: the rc9 box (§9): comp1, comp2 on the XDP cores and comp34 -> WARN naming the three" \
    "$_VF_WARN|$(grep -c 'isolated CPUs: mlx5_comp1(irq 261)->cpu1 mlx5_comp2(irq 262)->cpu2 mlx5_comp34(irq 294)->cpu34 (' "$WORK/nicirq")" "1|1"
verify_run >"$WORK/run" 2>&1
check "R10-3: verify_run (the post-reboot check) runs it" "$(grep -c 'mlx5_comp34(irq 294)->cpu34' "$WORK/run")" "1"
echo 26 >"$P/irq/286/effective_affinity_list"; echo 10,34 >"$P/irq/253/effective_affinity_list"
reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3: every one listed, once each, in /proc/interrupts order" \
    "$(grep -c 'CPUs: mlx5_async0(irq 253)->cpu10 mlx5_comp1(irq 261)->cpu1 mlx5_comp2(irq 262)->cpu2 mlx5_comp26(irq 286)->cpu26 mlx5_comp34(irq 294)->cpu34 (' "$WORK/nicirq")" "1"
# What the R10-3b script leaves on that box: comp1, 2, 10, 25, 26, 34 on 3 4 5 6 7 8.
for p in 253:20 261:3 262:4 270:5 285:6 286:7 287:27 288:28 294:8; do echo "${p#*:}" >"$P/irq/${p%:*}/effective_affinity_list"; done
reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3b: none on an isolated CPU -> ok" "$_VF_WARN|$(grep -c 'none of 49 on an isolated CPU$' "$WORK/nicirq")" "0|1"
echo 1 >"$P/irq/275/effective_affinity_list"
reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3: an IRQ on an XDP core (comp15 on CPU1) -> WARN naming it" "$_VF_WARN|$(grep -c 'isolated CPUs: mlx5_comp15(irq 275)->cpu1 (' "$WORK/nicirq")" "1|1"
echo 15 >"$P/irq/275/effective_affinity_list"
MOCK_BUS=0000:99:00.0; reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3: no mlx5 IRQ of that PCI address -> WARN" "$_VF_WARN|$(grep -c 'none found for enp133s0f0np0 (pci 0000:99:00.0)' "$WORK/nicirq")" "1|1"
MOCK_BUS=""; reset; verify_nic_irqs >"$WORK/nicirq" 2>&1; unset MOCK_BUS
check "R10-3: no PCI address -> WARN" "$_VF_WARN|$(grep -c 'no PCI address for enp133s0f0np0' "$WORK/nicirq")" "1|1"
ip() { :; }; reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3: no default-route NIC -> WARN" "$_VF_WARN|$(grep -c 'mlx5 IRQs: no default-route NIC' "$WORK/nicirq")" "1|1"
ip() { echo "default via 10.0.0.1 dev enp133s0f0np0 proto static"; }
state_set nic_driver bnxt_en; reset; verify_nic_irqs >"$WORK/nicirq" 2>&1
check "R10-3: not mlx5 -> no check, no output" "$_VF_WARN|$(wc -c <"$WORK/nicirq" | tr -d ' ')" "0|0"
state_set nic_driver mlx5_core; export VF_PROC="$WORK/noproc"
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; verify_nic_irqs ) 2>&1 )
check "R10-3: real probe, no /proc/interrupts, ERR trap -> no stray [FAIL] line" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"
export VF_PROC="$P"; state_clear nic_driver

echo "== R10-5: the XDP UMEM's huge pages =="
# meminfo and solana.log lines as on the rc9 box (§18: chk-18.txt, chk-18b.txt);
# the start line is the one jito logs first (execute.rs:160).
export VF_MEMINFO="$WORK/meminfo"; mkdir -p "$WORK/solhome"; state_set solana_home "$WORK/solhome"
meminfo() { printf 'HugePages_Total:    %s\nHugePages_Free:     %s\nHugePages_Rsvd:        0\nHugepagesize:       2048 kB\n' "$1" "$1" >"$VF_MEMINFO"; }
START='[2026-10-05T14:37:40.101Z INFO  agave_validator::commands::run::execute] Starting validator with: ['
FELL='[2026-10-05T14:37:41.896259110Z WARN  agave_xdp::tx_loop] huge page alloc failed, falling back to regular page size'
state_set xdp_hugepages 32; meminfo 0
printf '%s\n' "$START" "$FELL" "$FELL" "$START" "$FELL" "$FELL" >"$WORK/solhome/solana.log"
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: the rc9 box: 0 huge pages, 2 fallbacks since the last start -> 2 WARN" \
    "$_VF_WARN|$(grep -c 'HugePages_Total = 0 (expected >= 32' "$WORK/hp")|$(grep -c 'regular pages: 2 .huge page alloc failed. since the last start' "$WORK/hp")" "2|1|1"
meminfo 32; printf '%s\n' "$START" >>"$WORK/solhome/solana.log"
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: 32 reserved, a clean start after the fallbacks -> ok, ok" \
    "$_VF_WARN|$(grep -c 'HugePages_Total = 32 (>= 32' "$WORK/hp")|$(grep -c 'no .huge page alloc failed. since the last start' "$WORK/hp")" "0|1|1"
meminfo 31
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: 31 < 32 -> WARN" "$_VF_WARN|$(grep -c 'HugePages_Total = 31 (expected >= 32' "$WORK/hp")" "1|1"
meminfo x
OUT=$( ( reset; verify_hugepages; echo "warn=$_VF_WARN" ) 2>&1 )
check "R10-5: HugePages_Total not a number -> WARN with it, no crash under set -u" "$(grep -c 'HugePages_Total = x (expected >= 32' <<<"$OUT")|$(grep -c '^warn=' <<<"$OUT")" "1|1"
# A day after the start: solana.log rotated (daily), no start line and no fallback in it.
meminfo 32; printf '%s\n' '[2026-10-06T00:00:05.120Z INFO  solana_metrics::metrics] datapoint: a line after the rotation' >"$WORK/solhome/solana.log"
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: rotated log, no start line in it -> fallback not checked (said), neither ok nor WARN" \
    "$_VF_WARN|$(grep -c 'the XDP huge page fallback is not checked' "$WORK/hp")|$(grep -c 'no .huge page alloc failed. since the last start' "$WORK/hp")" "0|1|0"
rm -f "$WORK/solhome/solana.log"
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: no log -> fallback not checked (said), not a WARN" "$_VF_WARN|$(grep -c 'the XDP huge page fallback is not checked' "$WORK/hp")" "0|1"
printf '%s\n' "$START" "$FELL" >"$WORK/solhome/solana.log"
verify_run >"$WORK/run" 2>&1
check "R10-5: verify_run (the post-reboot check) runs it" "$(grep -c 'regular pages: 1 ' "$WORK/run")" "1"
state_clear xdp_hugepages
reset; verify_hugepages >"$WORK/hp" 2>&1
check "R10-5: XDP off (nothing reserved) -> no check, no output" "$_VF_WARN|$(wc -c <"$WORK/hp" | tr -d ' ')" "0|0"
state_set xdp_hugepages 32; export VF_MEMINFO="$WORK/nomeminfo"; state_set solana_home "$WORK/nosolhome"
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; verify_hugepages ) 2>&1 )
check "R10-5: real probes, no meminfo, no log, ERR trap -> no stray [FAIL] line" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"
state_clear xdp_hugepages; state_clear solana_home; export VF_MEMINFO="$WORK/meminfo"

echo "== R10-6: identity — on the sync key is a WARN that names both cases =="
STK=kBi4uaoKafaLnLz7yjSScDDBTSH3riu7rGRm56txbNu; SYN=SyncPk1111111111111111111111111111111111111
LIVE=""; _vf_identity() { printf '%s' "$LIVE"; }; _vf_sync_pubkey() { printf '%s' "$SYN"; }
state_clear staked_pubkey
LIVE=$SYN; reset; verify_identity >"$WORK/id" 2>&1
check "R10-6: no staked pubkey recorded -> skipped, no warn" "$_VF_WARN|$(grep -c 'identity check skipped' "$WORK/id")" "0|1"
state_set staked_pubkey "$STK"
LIVE=$STK; reset; verify_identity >"$WORK/id" 2>&1
check "R10-6: live == staked -> ok"             "$_VF_WARN|$(grep -c "running on the staked identity $STK" "$WORK/id")" "0|1"
LIVE=$SYN; reset; verify_identity >"$WORK/id" 2>&1
check "R10-6: live == sync -> WARN"             "$_VF_WARN|$(grep -c 'NOT voting as staked' "$WORK/id")" "1|1"
check "R10-6: the WARN names both cases"        "$(grep -c 'expected before the swap; after a swap it means a restart reverted the identity' "$WORK/id")" "1"
LIVE=AnotherPk11111111111111111111111111111111111; reset; verify_identity >"$WORK/id" 2>&1
check "R10-6: neither staked nor sync -> WARN"  "$_VF_WARN|$(grep -c 'is neither the staked' "$WORK/id")" "1|1"
LIVE=""; reset; verify_identity >"$WORK/id" 2>&1
check "R10-6: no answer from getIdentity -> WARN" "$_VF_WARN|$(grep -c 'did not answer' "$WORK/id")" "1|1"
state_clear staked_pubkey

echo "== R10-10: no core dumps (the validator's memory holds its identity key) =="
reset; verify_limits >"$WORK/lim" 2>&1
check "R10-10: core 0/0 -> ok"                 "$(grep -cF 'core dump limit (soft/hard) = 0/0' "$WORK/lim")" "1"
check "R10-10: coredump_filter 00000010 -> ok" "$(grep -cF 'coredump_filter = 00000010' "$WORK/lim")" "1"
# 00000033 is the kernel default, measured on the rc9 box.
_vf_coredump_filter() { echo 00000033; }
reset; verify_limits >/dev/null 2>&1; check "R10-10: coredump_filter 00000033 -> warn" "$_VF_WARN" "1"
_vf_coredump_filter() { echo 00000010; }
_vf_proc_limits() { printf 'Max core file size        unlimited   unlimited   bytes\nMax open files            2000000     2000000     files\nMax locked memory         unlimited   unlimited   bytes\n'; }
reset; verify_limits >/dev/null 2>&1; check "R10-10: core unlimited -> warn" "$_VF_WARN" "1"
# Soft 0 / hard unlimited was measured on the rc9 box: the process may raise it.
_vf_proc_limits() { printf 'Max core file size        0           unlimited   bytes\nMax open files            2000000     2000000     files\nMax locked memory         unlimited   unlimited   bytes\n'; }
reset; verify_limits >/dev/null 2>&1; check "R10-10: core soft 0 / hard unlimited -> warn" "$_VF_WARN" "1"
_vf_proc_limits() { printf 'Max core file size        0           0           bytes\nMax open files            2000000     2000000     files\nMax locked memory         unlimited   unlimited   bytes\n'; }
# The real probes, on a pid that cannot exist, under DeePloy's ERR trap: a probe
# that fails inside $( ) would print a stray "[FAIL] line N" (ERR-NOISE-SUBST).
NOISE=$( ( unset _DEEPLOY_VERIFY_SOURCED
           # shellcheck source-path=SCRIPTDIR source=../lib/verify.sh
           source "$ROOT/lib/verify.sh"
           set -E; deeploy_init_traps; trap - EXIT; VF_PID=999999999; verify_limits ) 2>&1 )
check "R10-10: real probes, no such pid -> no stray [FAIL] line" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"

echo "== R10-4: catchup — two bounded getSlot reads, never 'solana catchup' =="
# getSlot mock: the node (127.0.0.1) answers $US, the cluster $THEM; DOWN = no
# answer (curl's exit for a refused connection).
curl() { local url=${!#} a
    case "$url" in http://127.0.0.1:*) a=$US ;; *) a=$THEM ;; esac
    [[ "$a" != DOWN ]] || return 7
    printf '{"jsonrpc":"2.0","result":%s,"id":1}\n' "$a"; }
# Through a pipe, 'solana catchup' prints nothing while the node is behind: its
# spinner is not drawn off a terminal. This stub does the same until it is
# killed, and appends its PID to $STUBS.
STUBS="$WORK/stubs"; : >"$STUBS"; mkdir -p "$WORK/bin"
printf '#!/bin/bash\necho $$ >>"%s"\nexec sleep 120\n' "$STUBS" >"$WORK/bin/solana"; chmod +x "$WORK/bin/solana"
# within <secs> <ERE> <cmd...>: runs <cmd> in the background and prints the
# first line of its output matching <ERE> as soon as there is one, or nothing
# after <secs>; then kills <cmd> and every stub still waiting.
within() {
    local secs=$1 re=$2 out="$WORK/within.out" pid i; shift 2
    : >"$out"                                     # the background process may come to it later than the first look
    "$@" >"$out" 2>&1 &
    pid=$!
    for (( i = 0; i < secs * 10; i++ )); do
        grep -qE "$re" "$out" && break
        command sleep 0.1
    done
    { kill -KILL "$pid"; wait "$pid"; xargs kill -KILL <"$STUBS"; } 2>/dev/null
    : >"$STUBS"
    grep -m1 -E "$re" "$out"
}
# verify_catchup with the real probe: verify.sh sourced again, in the
# background subshell only.
real_catchup() { unset _DEEPLOY_VERIFY_SOURCED
    # shellcheck source-path=SCRIPTDIR source=../lib/verify.sh
    source "$ROOT/lib/verify.sh"
    SOLANA_BIN="$WORK/bin" verify_catchup; }
US=10 THEM=95
check "behind, 'solana' silent -> a WARN within 5 s" "$(grep -c 'not caught up: 85 slots behind (us:10 them:95)$' <<<"$(within 5 'caught up' real_catchup)")" "1"
US=100 THEM=100
check "caught up -> ok, with both slots"             "$(grep -c '\[OK\] catchup: caught up (us:100 them:100)$' <<<"$(within 5 'caught up' real_catchup)")" "1"
US=99 THEM=100
check "1 behind -> ok (the CLI's window is 4)"       "$(grep -c '\[OK\] catchup: caught up (us:99 them:100)$' <<<"$(within 5 'caught up' real_catchup)")" "1"
US=DOWN THEM=95
check "the node's RPC silent -> a WARN that says so" "$(grep -c "not caught up: no slot from the node's RPC at http://127.0.0.1:8899$" <<<"$(within 5 'caught up' real_catchup)")" "1"
unset -f curl

echo "== R10-8: BAM connection attempts in the window of solana.log =="
# Lines in the rc9 box's format (jito c21f9074, the sites read again at d545d8c2:
# core/src/bam_manager.rs 187, 199-203, 210, 222; core/src/bam_connection.rs 204
# at d545d8c2, 202 at 7037b4f4, 199 as cited for c21f9074), and, the kinds whose
# name ends in 5, in the form of 3b99039a = v4.5.0-jito (bam_manager.rs 281, 313,
# 325, 333-336, 380-383, and the datapoint of 58-69; composed from that code, not
# taken from a log). Times, url and pubkey are synthetic.
# bl <date-time> <kind> [elapsed] [max allowed] prints one line, or for ls5 and ce5,
# a whole refused attempt of 4.5, the three it logs.
mkdir -p "$WORK/bamhome"; state_set solana_home "$WORK/bamhome"; state_set mev_mode bam
BLOG="$WORK/bamhome/solana.log"
bl() {
    local t="[$1.100000000Z"
    case "$2" in
        start) echo "$t INFO  agave_validator::commands::run::execute] Starting validator with: [" ;;
        cf)    echo "$t ERROR solana_core::bam_manager] Failed to connect to BAM with url: http://bam.example.invalid: transport error" ;;
        nh)    echo "$t WARN  solana_core::bam_manager] BAM connection not healthy after waiting for 6s, disconnecting and will retry" ;;
        est)   echo "$t INFO  solana_core::bam_manager] BAM connection established" ;;
        lost)  echo "$t WARN  solana_core::bam_manager] BAM connection unhealthy" ;;
        ce)    echo "$t ERROR solana_core::bam_connection] Failed to receive message from inbound stream: Status { code: PermissionDenied, message: \"Challenge expired (elapsed since creation: $3, max allowed: ${4:-30ms}). Check latency from bam node to validator\", source: None }" ;;
        ls)    echo "$t ERROR solana_core::bam_connection] Failed to receive message from inbound stream: Status { code: PermissionDenied, message: \"Validator is not on the leader schedule: Sync1111111111111111111111111111111111111111\", source: None }" ;;
        est5)  echo "$t INFO  solana_core::bam_manager] BAM connection established to http://bam.example.invalid:50055" ;;
        lost5) echo "$t WARN  solana_core::bam_manager] BAM connection to http://bam.example.invalid:50055 unhealthy, disconnecting" ;;
        fee)   echo "$t ERROR solana_core::bam_manager] BAM initial builder config could not publish a fee snapshot; falling back to Block Engine" ;;
        nh5)   echo "$t WARN  solana_core::bam_manager] BAM connection to http://bam.example.invalid:50055 failed: ${3:-no heartbeat or builder config after 6s}; will retry" ;;
        cf5)   echo "$t ERROR solana_core::bam_manager] Failed to connect to BAM with url: http://bam.example.invalid:50055: Failed to start stream: PermissionDenied: Validator is not on the leader schedule: Sync1111111111111111111111111111111111111111" ;;
        ls5)   bl "$1" ls; bl "$1" nh5 "inbound stream: PermissionDenied: Validator is not on the leader schedule: Sync1111111111111111111111111111111111111111"
               echo "$t WARN  solana_metrics::metrics] datapoint: bam_manager-connection,event=connect_failed url=\"http://bam.example.invalid:50055\" error=\"inbound stream: PermissionDenied: Validator is not on the leader schedule: Sync1111111111111111111111111111111111111111\" attempts=1i" ;;
        ce5)   bl "$1" ce "$3" "${4:-30ms}"; bl "$1" nh5 "inbound stream: PermissionDenied: Challenge expired (elapsed since creation: $3, max allowed: ${4:-30ms}). Check latency from bam node to validator"
               echo "$t WARN  solana_metrics::metrics] datapoint: bam_manager-connection,event=connect_failed url=\"http://bam.example.invalid:50055\" error=\"inbound stream: PermissionDenied: Challenge expired (elapsed since creation: $3, max allowed: ${4:-30ms}). Check latency from bam node to validator\" attempts=1i" ;;
        tick)  echo "$t INFO  solana_metrics::metrics] datapoint: bam_connection-metrics unhealthy_connection_count=1i" ;;
    esac
}
D=2026-10-05T
bam() { reset; verify_bam >"$WORK/bam" 2>&1; }
{ bl ${D}14:30:00 start; bl ${D}14:38:00 ce 31.9ms; bl ${D}14:38:00 nh
  bl ${D}14:40:10 ce 31.2ms; bl ${D}14:40:10 nh; bl ${D}14:40:11 ce 32.8ms; bl ${D}14:40:11 nh
  bl ${D}14:40:12 ce 30.4ms; bl ${D}14:40:12 nh; bl ${D}14:41:00 ls; bl ${D}14:41:00 nh
  bl ${D}14:41:01 ls; bl ${D}14:41:01 nh; bl ${D}14:42:00 cf; bl ${D}14:48:28 tick; } >"$BLOG"
bam
check "R10-8: failed attempts, none established -> WARN with the last event, the window and the counts" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:42:00Z (connect failed), 2026-10-05T14:38:28Z to 2026-10-05T14:48:28Z (last 10 min): 0 established, 5 not healthy, 1 connect failed, 0 lost after established; Challenge expired 3 (elapsed p50 31.2ms, max allowed 30ms), not on the leader schedule 2' "$WORK/bam")" "1|1"
check "R10-8: the 6 s in the not-healthy line is not printed" "$(grep -c '6s' "$WORK/bam")" "0"
{ bl ${D}14:40:00 ce 31ms 45ms; bl ${D}14:40:00 nh; bl ${D}14:40:01 ce 31ms; bl ${D}14:40:01 nh
  bl ${D}14:40:02 ce 31ms 45ms; bl ${D}14:40:02 nh; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: max allowed parsed, each value once, in order (45ms, 30ms)" "$(grep -c '(elapsed p50 31ms, max allowed 45ms, 30ms), not on the leader schedule 0$' "$WORK/bam")" "1"
{ for v in 33ms 31ms 32ms; do bl ${D}14:40:00 ce $v; bl ${D}14:40:00 nh; done; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: p50 nearest rank, odd n (31 32 33 -> 32ms)" "$(grep -c 'Challenge expired 3 (elapsed p50 32ms, ' "$WORK/bam")" "1"
{ for v in 34ms 31ms 33ms 32ms; do bl ${D}14:40:00 ce $v; bl ${D}14:40:00 nh; done; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: p50 nearest rank, even n (31 32 33 34 -> 32ms)" "$(grep -c 'Challenge expired 4 (elapsed p50 32ms, ' "$WORK/bam")" "1"
{ for v in 1.5s 35ms 40ms; do bl ${D}14:40:00 ce $v; bl ${D}14:40:00 nh; done; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: seconds sort as 1000 ms (35ms 40ms 1.5s -> 40ms)" "$(grep -c 'Challenge expired 3 (elapsed p50 40ms, max allowed 30ms)' "$WORK/bam")" "1"
{ for v in 35ms 36ms 900µs; do bl ${D}14:40:00 ce $v; bl ${D}14:40:00 nh; done; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: a value in another unit is not in p50, and says so" "$(grep -c 'Challenge expired 3 (elapsed p50 35ms, 1 not in p50, max allowed 30ms)' "$WORK/bam")" "1"
{ bl ${D}14:40:00 ce 900µs; bl ${D}14:40:00 nh; bl ${D}14:41:00 tick; } >"$BLOG"
bam
check "R10-8: no value in ms or s -> no p50, the count said" "$(grep -c 'Challenge expired 1 (1 not in p50, max allowed 30ms), ' "$WORK/bam")" "1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 nh; bl ${D}14:40:01 nh; bl ${D}14:40:02 est; bl ${D}14:44:00 lost; bl ${D}14:44:01 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: established, lost, not healthy -> WARN with the last event, the loss counted" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:44:01Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 3 not healthy, 0 connect failed, 1 lost after established; Challenge expired 0, not on the leader schedule 0' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 nh; bl ${D}14:40:02 est; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: not healthy, then established -> ok, connected since it" \
    "$_VF_WARN|$(grep -cF '[OK] BAM: connected since 2026-10-05T14:40:02Z, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 1 not healthy, 0 connect failed, 0 lost after established' "$WORK/bam")" "0|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 est; bl ${D}14:41:00 lost; bl ${D}14:42:00 est; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: established, lost, established -> ok, connected since the second" \
    "$_VF_WARN|$(grep -cF '[OK] BAM: connected since 2026-10-05T14:42:00Z, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 2 established, 0 not healthy, 0 connect failed, 1 lost after established' "$WORK/bam")" "0|1"
{ bl ${D}14:00:00 tick; bl ${D}14:44:58 lost; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: only a loss, at the window's end -> WARN, the loss in the line" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:44:58Z (lost), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 0 not healthy, 0 connect failed, 1 lost after established' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:41:00 tick; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: no connection event in the window -> info, not a WARN" \
    "$_VF_WARN|$(grep -cF 'BAM: no connection event, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min); a steady connection logs none' "$WORK/bam")" "0|1"
{ bl ${D}14:20:00 start; bl ${D}14:40:00 ce 31ms; bl ${D}14:40:00 nh; bl ${D}14:40:01 cf; bl ${D}14:42:00 start
  bl ${D}14:42:30 ce 32ms; bl ${D}14:42:30 nh; bl ${D}14:43:00 ls; bl ${D}14:43:00 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: a start inside the window bounds it; lines before it not counted" \
    "$(grep -cF 'BAM: not connected, last event 2026-10-05T14:43:00Z (not healthy), 2026-10-05T14:42:00Z to 2026-10-05T14:45:00Z (since the validator start): 0 established, 2 not healthy, 0 connect failed, 0 lost after established; Challenge expired 1 (elapsed p50 32ms, max allowed 30ms), not on the leader schedule 1' "$WORK/bam")" "1"
# Longer than the 1000 lines the first-timestamp probe reads: the first line is
# only at the head.
{ bl ${D}14:41:30 tick; for i in $(seq 1 1200); do bl ${D}14:41:40 tick; done
  bl ${D}14:42:00 ls; bl ${D}14:42:00 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: a log that begins inside the window (rotated) bounds it" \
    "$(grep -cF 'BAM: not connected, last event 2026-10-05T14:42:00Z (not healthy), 2026-10-05T14:41:30Z to 2026-10-05T14:45:00Z (since solana.log begins): 0 established, 1 not healthy' "$WORK/bam")" "1"
{ bl ${D}14:35:00 tick; bl ${D}14:42:00 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: a log that begins exactly 10 min before its end -> the last 10 min" "$(grep -cF '2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min)' "$WORK/bam")" "1"
{ bl ${D}14:00:00 tick; bl ${D}14:35:00 start; bl ${D}14:42:00 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: a start exactly 10 min before the end -> since the start" "$(grep -cF '2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (since the validator start)' "$WORK/bam")" "1"
{ bl ${D}14:00:00 tick; bl ${D}14:42:00 cf; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: only a failed connect -> WARN" "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:42:00Z (connect failed), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 0 not healthy, 1 connect failed' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:42:00 est; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: only established -> ok" "$_VF_WARN|$(grep -cF '[OK] BAM: connected since 2026-10-05T14:42:00Z, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 0 not healthy, 0 connect failed' "$WORK/bam")" "0|1"
{ bl ${D}14:40:00 nh; bl ${D}14:44:00 start; printf '%s\n' '    "--bam-url",' '    "http://bam.example.invalid",' ']'; } >"$BLOG"
bam
check "R10-8: the window ends at the last timestamped line, not at a continuation line" \
    "$(grep -cF 'BAM: no connection event, 2026-10-05T14:44:00Z to 2026-10-05T14:44:00Z (since the validator start)' "$WORK/bam")" "1"
{ bl ${D}14:50:00 tick; bl ${D}14:42:00 nh; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "R10-8: timestamps that run backwards -> not checked (said), not a WARN" \
    "$_VF_WARN|$(grep -cF 'BAM: the timestamps of solana.log run backwards (2026-10-05T14:50:00Z after 2026-10-05T14:45:00Z)' "$WORK/bam")" "0|1"
# The log grows while grep reads it: lines written after the last timestamp
# the tail probe saw are not in the window (here the probe saw 14:45:00).
saw() { _vf_log_last() { echo 2026-10-05T14:45:00.100000000Z; }; reset; verify_bam 2>&1; }
{ bl ${D}14:00:00 tick; bl ${D}14:44:00 nh; bl ${D}14:45:00 nh; bl ${D}14:45:03 est; } >"$BLOG"
check "R10-8: an event after the window's end is not counted, the verdict is the window's" \
    "$(saw | grep -cF '[WARN] BAM: not connected, last event 2026-10-05T14:45:00Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 2 not healthy')" "1"
{ bl ${D}14:00:00 tick; bl ${D}14:44:00 nh; bl ${D}14:45:02 start; } >"$BLOG"
check "R10-8: a start after the window's end -> not backwards, the counts untouched" \
    "$(saw | grep -cF '[WARN] BAM: not connected, last event 2026-10-05T14:44:00Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 1 not healthy')" "1"
{ bl 2028-02-29T23:54:59 nh; bl 2028-02-29T23:55:00 nh; bl 2028-03-01T00:05:00 tick; } >"$BLOG"
bam
check "R10-8: the window across a leap day's midnight" "$(grep -cF '2028-02-29T23:55:00Z to 2028-03-01T00:05:00Z (last 10 min): 0 established, 1 not healthy' "$WORK/bam")" "1"
{ bl 2026-02-28T23:54:59 nh; bl 2026-02-28T23:55:00 nh; bl 2026-03-01T00:05:00 tick; } >"$BLOG"
bam
check "R10-8: the window across a month's end" "$(grep -cF '2026-02-28T23:55:00Z to 2026-03-01T00:05:00Z (last 10 min): 0 established, 1 not healthy' "$WORK/bam")" "1"
{ bl 2026-12-31T23:54:59 nh; bl 2026-12-31T23:55:00 nh; bl 2027-01-01T00:05:00 tick; } >"$BLOG"
bam
check "R10-8: the window across a year's end" "$(grep -cF '2026-12-31T23:55:00Z to 2027-01-01T00:05:00Z (last 10 min): 0 established, 1 not healthy' "$WORK/bam")" "1"
{ bl 2100-02-28T23:54:59 nh; bl 2100-02-28T23:55:00 nh; bl 2100-03-01T00:05:00 tick; } >"$BLOG"
bam
check "R10-8: the window across February's end in 2100 (not a leap year)" "$(grep -cF '2100-02-28T23:55:00Z to 2100-03-01T00:05:00Z (last 10 min): 0 established, 1 not healthy' "$WORK/bam")" "1"
# The same attempts as jito-solana 4.5 logs them.
{ bl ${D}14:00:00 tick; bl ${D}14:41:00 ls5; bl ${D}14:42:00 ls5; bl ${D}14:43:00 ls5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: refused as not on the leader schedule, as on the sync identity -> WARN, each refusal counted once" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:43:00Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 3 not healthy, 0 connect failed, 0 lost after established; Challenge expired 0, not on the leader schedule 3' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:41:00 ce5 34ms 45ms; bl ${D}14:42:00 ce5 31ms; bl ${D}14:43:00 ce5 33ms; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: Challenge expired -> each counted once, p50 and max allowed over them" \
    "$(grep -cF '0 established, 3 not healthy, 0 connect failed, 0 lost after established; Challenge expired 3 (elapsed p50 33ms, max allowed 45ms, 30ms), not on the leader schedule 0' "$WORK/bam")" "1"
{ bl ${D}14:00:00 tick; bl ${D}14:41:00 nh5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: no heartbeat -> WARN, not healthy, no reason counted" \
    "$_VF_WARN|$(grep -cF 'last event 2026-10-05T14:41:00Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 1 not healthy, 0 connect failed, 0 lost after established; Challenge expired 0, not on the leader schedule 0' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:41:00 cf5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: a failed connect that names the reason -> connect failed, the reason counted" \
    "$_VF_WARN|$(grep -cF 'last event 2026-10-05T14:41:00Z (connect failed), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 0 established, 0 not healthy, 1 connect failed, 0 lost after established; Challenge expired 0, not on the leader schedule 1' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 ls5; bl ${D}14:41:00 est5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: refused, then established -> ok" \
    "$_VF_WARN|$(grep -cF '[OK] BAM: connected since 2026-10-05T14:41:00Z, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 1 not healthy, 0 connect failed, 0 lost after established; Challenge expired 0, not on the leader schedule 1' "$WORK/bam")" "0|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 est5; bl ${D}14:43:00 lost5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: established, then unhealthy -> WARN, lost" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:43:00Z (lost), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 0 not healthy, 0 connect failed, 1 lost after established' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 est5; bl ${D}14:43:00 lost5; bl ${D}14:43:30 ls5; bl ${D}14:44:00 ls5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "4.5: established, unhealthy, refused twice -> WARN, all three counted" \
    "$_VF_WARN|$(grep -cF 'last event 2026-10-05T14:44:00Z (not healthy), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 2 not healthy, 0 connect failed, 1 lost after established; Challenge expired 0, not on the leader schedule 2' "$WORK/bam")" "1|1"
{ bl ${D}14:00:00 tick; bl ${D}14:40:00 est5; bl ${D}14:40:01 fee; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "established, then no fee snapshot: back on the Block Engine -> WARN, lost" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, last event 2026-10-05T14:40:01Z (lost), 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): 1 established, 0 not healthy, 0 connect failed, 1 lost after established' "$WORK/bam")" "1|1"
# BAM discovery through Jito's node registry, in the form of b88353af = v4.5.1-jito
# (core/src/bam_discovery.rs 199-201 and 251; 173-175 and 225 at 3b99039a =
# v4.5.0-jito), and v4.5.1's warning for a url it replaces with the registry
# (bam_manager.rs 435-440). Composed from that code, not taken from a log.
# Discovery reports the leader schedule when it changes, and the warning comes at
# the start.
bld() {
    local t="[$1.100000000Z" reg=https://mainnet.registry.bam.jito.wtf/v1/nodes
    case "$2" in
        reg) echo "$t INFO  solana_core::bam_discovery] BAM discovery following registry $reg" ;;
        off) echo "$t INFO  solana_core::bam_discovery] BAM discovery: identity is not on the leader schedule, not connecting" ;;
        on)  echo "$t INFO  solana_core::bam_discovery] BAM discovery: identity is on the leader schedule, selecting a node" ;;
        ovr) echo "$t WARN  solana_core::bam_manager] BAM url $3 is overridden by the BAM registry $reg, which picks the nearest healthy BAM node. Recommended: set --bam-url $reg to use the registry without this warning. To connect to $3 itself instead, add --bam-direct at startup or to set-bam-config." ;;
    esac
}
{ bl ${D}14:00:00 start; bld ${D}14:00:04 reg; bld ${D}14:00:05 off; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "registry, not on the leader schedule since long before the window -> info that says so, not a WARN" \
    "$_VF_WARN|$(grep -cF 'BAM: not connected, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min): since 2026-10-05T14:00:05Z the BAM discovery of jito-solana finds the identity not on the leader schedule, so it picks no BAM node' "$WORK/bam")" "0|1"
check "  and not the line of a steady connection" "$(grep -c 'a steady connection logs none' "$WORK/bam")" "0"
{ bl ${D}14:40:00 start; bld ${D}14:40:05 off; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "registry, not on the leader schedule since a start in the window -> the time of that line" \
    "$(grep -cF 'BAM: not connected, 2026-10-05T14:40:00Z to 2026-10-05T14:45:00Z (since the validator start): since 2026-10-05T14:40:05Z the BAM discovery' "$WORK/bam")" "1"
{ bl ${D}14:00:00 start; bld ${D}14:00:05 off; bld ${D}14:20:00 on; bl ${D}14:20:01 est5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "registry, on the leader schedule later -> a steady connection, as before" \
    "$_VF_WARN|$(grep -cF 'BAM: no connection event, 2026-10-05T14:35:00Z to 2026-10-05T14:45:00Z (last 10 min); a steady connection logs none' "$WORK/bam")" "0|1"
{ bl ${D}14:00:00 start; bld ${D}14:00:05 off; bl ${D}14:30:00 start; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "the discovery line of a run before the last start does not count" "$(grep -c 'so it picks no BAM node' "$WORK/bam")" "0"
{ bl ${D}14:40:00 start; bld ${D}14:40:05 off; bl ${D}14:41:00 nh5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "the discovery line counts as not on the leader schedule" "$(grep -c 'not on the leader schedule 1$' "$WORK/bam")" "1"
{ bl ${D}14:00:00 start; bld ${D}14:00:01 ovr http://bam.example.invalid; bld ${D}14:00:02 reg; bl ${D}14:00:30 est5; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "v4.5.1 replaced a url with the registry at the start -> WARN that names both and the way out" \
    "$_VF_WARN|$(grep -cF "[WARN] BAM: at its last start jito-solana replaced the BAM url it was given, http://bam.example.invalid, with Jito's node registry https://mainnet.registry.bam.jito.wtf/v1/nodes. install --only 6 writes the registry into validator.sh unless deeploy.conf names another BAM_URL; it takes effect at the next restart" "$WORK/bam")" "1|1"
check "  and the line of the connection as well" "$(grep -c 'BAM: no connection event' "$WORK/bam")" "1"
{ bl ${D}14:00:00 start; bld ${D}14:00:01 ovr http://bam2.example.invalid:50055; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "another url -> that one is named" "$(grep -cF 'the BAM url it was given, http://bam2.example.invalid:50055, with' "$WORK/bam")" "1"
{ bl ${D}14:00:00 start; bld ${D}14:00:01 ovr http://bam.example.invalid; bl ${D}14:30:00 start; bld ${D}14:30:01 reg; bl ${D}14:45:00 tick; } >"$BLOG"
bam
check "the warning of a run before the last start -> no WARN" "$_VF_WARN|$(grep -c 'replaced the BAM url' "$WORK/bam")" "0|0"
# Probes that only record a read: with relayer nothing is read or printed.
: >"$WORK/bamreads"; state_set mev_mode relayer
OUT=$( _vf_log_last() { echo read >>"$WORK/bamreads"; }; _vf_log_first() { echo read >>"$WORK/bamreads"; }
       _vf_bam_lines() { echo read >>"$WORK/bamreads"; }; verify_bam 2>&1 )
check "R10-8: MEV mode relayer -> solana.log not read, nothing printed" "$(wc -l <"$WORK/bamreads" | tr -d ' ')|$OUT" "0|"
state_set mev_mode bam
OUT=$( _vf_log_last() { echo read >>"$WORK/bamreads"; }; verify_bam 2>&1 )
check "R10-8: MEV mode bam -> read (the control)" "$(wc -l <"$WORK/bamreads" | tr -d ' ')" "1"
state_clear mev_mode
OUT=$( _vf_log_last() { echo read >>"$WORK/bamreads"; }; verify_bam 2>&1 )
check "R10-8: no MEV mode recorded -> bam, read" "$(wc -l <"$WORK/bamreads" | tr -d ' ')" "2"
state_set mev_mode bam
rm -f "$BLOG"
bam
check "R10-8: no log -> not checked (said), not a WARN" "$_VF_WARN|$(grep -cF 'BAM: no timestamped line in solana.log' "$WORK/bam")" "0|1"
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; verify_bam ) 2>&1 )
check "R10-8: real probes, no log, ERR trap -> no stray [FAIL] line" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"
# No BAM line at all (grep finds nothing), and enough lines that the head of the
# first-timestamp probe closes its pipe early.
for i in $(seq 1 1200); do bl ${D}14:40:00 tick; done >"$BLOG"
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; verify_bam ) 2>&1 )
check "R10-8: real probes, no BAM line, a long log, ERR trap -> info only, no stray [FAIL]" \
    "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")|$(grep -c 'BAM: no connection event' <<<"$NOISE")" "0|1"
{ bl ${D}14:40:00 nh; bl ${D}14:41:00 tick; } >"$BLOG"
verify_run >"$WORK/run" 2>&1
check "R10-8: verify_run runs it" "$(grep -c 'BAM: not connected, last event' "$WORK/run")" "1"
state_clear solana_home; state_clear mev_mode

echo "== verify_run summary =="
verify_run >/dev/null 2>&1; check "all-good verify_run passes" "$?" "0"
_vf_isolated() { echo "wrong-set"; }
verify_run >/dev/null 2>&1; check "verify_run with a FAIL returns 1" "$?" "1"

echo "== Alpenglow: BLS key and VAT balance in the vote account (public RPC, advisory) =="
# getAccountInfo jsonParsed, in the RPC's own shape: value.lamports, value.space.
# The rent for 3762 bytes is the one measured from the RPC on 2026-10-14 and -19.
VACCT=Vote111111111111111111111111111111111111111     # 32 bytes of base58 (test_common)
RENT=19761200
vacct() {                         # <lamports> <bls: key | null | absent> [space, default 3762]
    local bls="" space=${3:-3762}
    case "$2" in null) bls='"blsPubkeyCompressed":null,' ;; absent) ;; *) bls="\"blsPubkeyCompressed\":\"$2\"," ;; esac
    printf '{"jsonrpc":"2.0","result":{"context":{"slot":1},"value":{"data":{"parsed":{"info":{%s"commission":0,"nodePubkey":"NodePk1111111111111111111111111111111111111"},"type":"vote"},"program":"vote","space":%s},"executable":false,"lamports":%s,"owner":"Vote111111111111111111111111111111111111111","rentEpoch":18446744073709551615,"space":%s}},"id":1}\n' "$bls" "$space" "$1" "$space"
}
# A second size answers its own rent, a stand-in and not a measured value: the
# rent must be read for the account's own size.
RENT2=30000000
ACCT=""; RENTOUT=$RENT; VREADS="$WORK/vreads"; : >"$VREADS"
_vf_vote_account() { printf '%s\n' "$1" >>"$VREADS"; printf '%s' "$ACCT"; }
_vf_rent_min()     { case "$1" in 3762) printf '%s' "$RENTOUT" ;; 4000) printf '%s' "$RENT2" ;; esac; return 0; }
state_set vote_account_pubkey "$VACCT"
ACCT=$(vacct 1000000000 b4Rf2kBLSkey); reset; verify_vote_account >"$WORK/va" 2>&1
check "BLS key + 1 SOL -> no warning"           "$_VF_WARN" "0"
check "  the BLS key is named ok"                "$(grep -c 'carries a BLS key (blsPubkeyCompressed)' "$WORK/va")" "1"
check "  the balance is named ok, with its epochs" "$(grep -c "holds 1000000000 lamports: rent ${RENT} + 1 epoch(s) of VAT" "$WORK/va")" "1"
ACCT=$(vacct 1000000000 b4Rf2kBLSkey 4000); reset; verify_vote_account >"$WORK/va" 2>&1
check "  the rent is read for the account's own size" "$_VF_WARN|$(grep -c "holds 1000000000 lamports: rent ${RENT2} + 1 epoch(s) of VAT" "$WORK/va")" "0|1"
ACCT=$(vacct 1000000000 null); reset; verify_vote_account >"$WORK/va" 2>&1
check "BLS null -> one warning, naming it"       "$_VF_WARN|$(grep -c 'has no BLS key (blsPubkeyCompressed)' "$WORK/va")" "1|1"
ACCT=$(vacct 1000000000 absent); reset; verify_vote_account >"$WORK/va" 2>&1
check "BLS absent -> one warning"                "$_VF_WARN|$(grep -c 'has no BLS key' "$WORK/va")" "1|1"
ACCT=$(vacct 500000000 b4Rf2kBLSkey); reset; verify_vote_account >"$WORK/va" 2>&1
check "0.5 SOL -> one warning, below rent + VAT" "$_VF_WARN|$(grep -c "below rent ${RENT} + one epoch of VAT 800000000 = $((RENT + 800000000))" "$WORK/va")" "1|1"
check "  and it says why the minimum applies: Alpenglow is active, no 'until then'" "$(grep -c 'Alpenglow is active on mainnet-beta, so the VAT minimum applies' "$WORK/va")|$(grep -c 'until then the rent alone is enough' "$WORK/va")" "1|0"
ACCT=$(vacct $((RENT + 800000000)) b4Rf2kBLSkey); reset; verify_vote_account >/dev/null 2>&1
check "exactly rent + one epoch -> no warning"   "$_VF_WARN" "0"
ACCT=""; reset; verify_vote_account >"$WORK/va" 2>&1
check "no answer from the RPC -> info, no warning" "$_VF_WARN|$(grep -c 'not read from' "$WORK/va")" "0|1"
ACCT='{"jsonrpc":"2.0","result":{"context":{"slot":1},"value":null},"id":1}'; reset; verify_vote_account >"$WORK/va" 2>&1
check "no such account (value null) -> one warning, naming it" "$_VF_WARN|$(grep -c 'does not exist on' "$WORK/va")|$(grep -c 'not read from' "$WORK/va")" "1|1|0"
ACCT=$(vacct 1000000000 b4Rf2kBLSkey); RENTOUT=""; reset; verify_vote_account >"$WORK/va" 2>&1
check "no rent from the RPC -> info, the balance unchecked" "$_VF_WARN|$(grep -c 'rent-exempt minimum for 3762 bytes not read' "$WORK/va")" "0|1"
RENTOUT=$RENT
state_set vote_account_pubkey "$(printf 'z%.0s' {1..44})"; : >"$VREADS"; reset; verify_vote_account >"$WORK/va" 2>&1
check "a pubkey that is not 32 bytes -> one warning, no read" "$_VF_WARN|$(grep -c 'is not 32 bytes of base58' "$WORK/va")|$(grep -c . "$VREADS")" "1|1|0"
state_clear vote_account_pubkey; reset; verify_vote_account >"$WORK/va" 2>&1
check "no vote pubkey recorded -> skipped, no warning" "$_VF_WARN|$(grep -c 'vote account pubkey not recorded' "$WORK/va")" "0|1"
state_set vote_account_pubkey "$VACCT"; ACCT=$(vacct 1000000000 null)
verify_run >"$WORK/run" 2>&1
check "verify_run runs it"                       "$(grep -c 'has no BLS key' "$WORK/run")" "1"
state_clear vote_account_pubkey
# Alpenglow has been active on mainnet-beta since epoch 1064 and DeePloy runs there only, so the docs do not say
# the minimum waits for it. tests/test_docs.sh checks anchors only: the sentence is checked here, with the warning it describes.
OPJ=$(tr '\n' ' ' <"$ROOT/docs/OPERATING.md" | tr -s ' ')
check "OPERATING: the ticket's minimum applies, Alpenglow being active since epoch 1064 — no 'until then'" \
      "$(grep -cF "Alpenglow has been active on mainnet-beta since epoch 1064, so the ticket's minimum applies" <<<"$OPJ")|$(grep -rnF 'until then the rent alone is enough' "$ROOT/lib" "$ROOT/docs" "$ROOT/README.md" | grep -c .)" "1|0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
