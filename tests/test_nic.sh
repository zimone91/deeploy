#!/usr/bin/env bash
# Self-contained tests for lib/nic.sh — no NIC, no systemd, no cargo. systemctl/
# git/cargo/setcap are mocked; service/script paths are temp. Covers the mlx5
# IRQ map, bnxt ring/offload tuning, dispatch by driver, and the ZC-test dry-run.
#
# Mocks shadow real commands and are invoked indirectly.
# SC2016: printf'd cargo/env scripts intentionally contain literal $PWD/$PATH.
# SC2030/SC2031: env tweaks inside $(..)/(..) are deliberately subshell-local.
# shellcheck disable=SC2329,SC2016,SC2030,SC2031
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
# shellcheck source-path=SCRIPTDIR source=../lib/nic.sh
source "$ROOT/lib/nic.sh"

PASS=0; FAIL=0
check()       { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
check_true()  { if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }
check_false() { if eval "$2"; then FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; else PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; fi; }

DRY_RUN=0 common_init
CALLS="$WORK/calls"; : >"$CALLS"
require_root() { :; }
systemctl() { echo "systemctl $*" >>"$CALLS"; }
git()       { echo "git $*" >>"$CALLS"; }
cargo()     { echo "cargo $*" >>"$CALLS"; }
setcap()    { echo "setcap $*" >>"$CALLS"; }

state_set solana_home /root/solana
export MLX5_IRQ_SCRIPT="$WORK/mlx5.sh" MLX5_IRQ_SERVICE="$WORK/mlx5.service"
export NIC_TUNING_SCRIPT="$WORK/nic.sh" NIC_TUNING_SERVICE="$WORK/nic.service"

echo "== mlx5 IRQ script: no hardcoded map =="
# The script as nic_mlx5_setup writes it, in a subshell: a writer that dies
# fails the checks, not the suite. State as on the rc9 box: XDP cores 1-2.
mkmap() { rm -f "$WORK/map.sh"; ( MLX5_IRQ_SCRIPT="$WORK/map.sh" MLX5_IRQ_SERVICE="$WORK/map.service"; nic_mlx5_setup ) >/dev/null 2>&1; }
state_set xdp_cores 1-2; mkmap; M=$(cat "$WORK/map.sh" 2>/dev/null)
check "R10-3: no hardcoded MAP, no TODO"   "$(grep -c '^MAP=' <<<"$M")|$(grep -ci 'TODO' <<<"$M")" "0|0"
check "interface via ip route (not hardcoded)" "$(grep -c 'ip route show default' <<<"$M")" "1"
check "no hardcoded enp interface"    "$(grep -c 'enp133' <<<"$M")" "0"
check "writes smp_affinity_list"      "$(grep -c 'smp_affinity_list' <<<"$M")" "1"

echo "== R10-3: the map is computed at boot (the script run on a fake /proc and /sys) =="
# mkroot <online> <isolated>; irq <n> <name> <effective cpu>; aff <n> = what the script left
R="$WORK/root"
mkroot() { rm -rf "$R"; mkdir -p "$R/sys/devices/system/cpu" "$R/proc/irq"
    echo "$1" >"$R/sys/devices/system/cpu/online"; echo "$2" >"$R/sys/devices/system/cpu/isolated"
    echo "           CPU0       CPU1" >"$R/proc/interrupts"; }
irq() { mkdir -p "$R/proc/irq/$1"; echo "$3" >"$R/proc/irq/$1/effective_affinity_list"; echo "$3" >"$R/proc/irq/$1/smp_affinity_list"
    printf ' %s:  0  0  IR-PCI-MSIX-%s  0-edge  %s\n' "$1" "${2#*@pci:}" "$2" >>"$R/proc/interrupts"; }
aff() { cat "$R/proc/irq/$1/smp_affinity_list"; }
runmap() {    # [bus-info] [default-route NIC] -> the written script run on $R; its log + rc in $WORK/irq.log
    mkmap; : >"$WORK/irq.log"
    ( MOCK_BUS=${1-0000:85:00.0} MOCK_NIC=${2-enp133s0f0np0}
      ip()      { [[ -n "$MOCK_NIC" ]] && echo "default via 10.0.0.1 dev $MOCK_NIC proto static"; }
      ethtool() { printf 'driver: mlx5_core\nbus-info: %s\n' "$MOCK_BUS"; }
      logger()  { shift 2; echo "$*" >>"$IRQLOG"; }
      export -f ip ethtool logger; export MOCK_BUS MOCK_NIC IRQLOG="$WORK/irq.log" MLX5_IRQ_ROOT="$R"
      bash "$WORK/map.sh"; echo "rc=$?" >>"$WORK/irq.log" ); }
# The rc9 box (§9): port 0 is the default route, port 1 is down; comp<i> -> CPU i.
mkroot 0-47 "1-2,10,25-26,34"
irq 253 mlx5_async0@pci:0000:85:00.0 20; irq 254 mlx5_comp0@pci:0000:85:00.0 0
irq 256 mlx5_async0@pci:0000:85:00.1 21; irq 257 mlx5_comp0@pci:0000:85:00.1 0
for i in $(seq 1 47); do irq $((260 + i)) "mlx5_comp$i@pci:0000:85:00.0" "$i"; done
echo 0-47 >"$R/proc/irq/253/smp_affinity_list"; echo 0-47 >"$R/proc/irq/256/smp_affinity_list"   # as measured: smp 0-47, effective 20/21
runmap
check "R10-3b: rc9 layout: comp1, 2, 10, 25, 26, 34 -> 3 4 5 6 7 8 (round-robin, non-isolated, not CPU0)" \
    "$(aff 261) $(aff 262) $(aff 270) $(aff 285) $(aff 286) $(aff 294)" "3 4 5 6 7 8"
check "R10-3b: rc9 layout: CPU0 not in the pool (it keeps comp0, XDP queue 0): nothing moved onto it" \
    "$(grep -c -- '-> cpu0$' "$WORK/irq.log")|$(aff 254)" "0|0"
check "R10-3: rc9 layout: 6 writes, nothing else (async0 judged by its effective CPU); port 1 untouched; rc 0" \
    "$(grep -c ' -> cpu' "$WORK/irq.log")|$(aff 253) $(aff 256) $(aff 257)|$(grep -c '^rc=0$' "$WORK/irq.log")" "6|0-47 0-47 0|1"
# Another layout: 32 CPUs, one XDP core (1) and, isolated by an older install,
# the PoH core 6 with its sibling 22 (17 is core 1's); both ports up, the default
# route on the second, whose lines come AFTER the first port's.
mkroot 0-31 "1,6,17,22"; state_set xdp_cores 1
for i in $(seq 0 15); do irq $((100 + i)) "mlx5_comp$i@pci:0000:41:00.0" "$i"; done
irq 200 mlx5_async0@pci:0000:41:00.1 17,22                                  # two isolated CPUs: moved once
for i in $(seq 0 15); do irq $((201 + i)) "mlx5_comp$i@pci:0000:41:00.1" "$i"; done
echo 5 >"$R/proc/irq/202/effective_affinity_list"; echo 5 >"$R/proc/irq/202/smp_affinity_list"   # comp1 on a non-isolated CPU: stays
echo 1 >"$R/proc/irq/216/effective_affinity_list"; echo 1 >"$R/proc/irq/216/smp_affinity_list"   # comp15 on XDP core 1: moves
runmap 0000:41:00.1 enp65s0f1np1
check "R10-3b: 2nd layout: async0 (CPUs 17,22), comp6, comp15 (on CPU1) -> 2 3 4; comp1 on CPU5 stays" \
    "$(aff 200) $(aff 207) $(aff 216) $(aff 202)" "2 3 4 5"
check "R10-3: 2nd layout: the other port's comp1/comp6 untouched; 3 writes; rc 0" \
    "$(aff 101) $(aff 106)|$(grep -c ' -> cpu' "$WORK/irq.log")|$(grep -c '^rc=0$' "$WORK/irq.log")" "1 6|3|1"
runmap 0000:99:00.0 enp65s0f1np1
check "R10-3: no mlx5 IRQ of that PCI address -> logged, nothing written" "$(grep -c 'no mlx5 IRQ of pci:0000:99:00.0' "$WORK/irq.log")|$(grep -c ' -> cpu' "$WORK/irq.log")" "1|0"
runmap "" enp65s0f1np1
check "R10-3: no PCI address from ethtool -> rc 1, logged" "$(grep -c 'no PCI address' "$WORK/irq.log")|$(grep -c '^rc=1$' "$WORK/irq.log")" "1|1"
runmap 0000:41:00.1 ""
check "R10-3: no default-route NIC -> rc 1, logged" "$(grep -c 'no default-route NIC' "$WORK/irq.log")|$(grep -c '^rc=1$' "$WORK/irq.log")" "1|1"
mkroot 0-3 1-3; irq 10 mlx5_comp1@pci:0000:85:00.0 1; state_set xdp_cores 1
runmap
check "R10-3b: CPU0 the only non-isolated CPU -> rc 1, logged, nothing written" \
    "$(grep -c 'no non-isolated online CPU besides CPU0' "$WORK/irq.log")|$(grep -c '^rc=1$' "$WORK/irq.log")|$(aff 10)" "1|1|1"

echo "== mlx5 service =="
MS=$(_nic_render_mlx5_service)
check "Before=solana.service"  "$(grep -c 'Before=solana.service' <<<"$MS")" "1"
check "RemainAfterExit=yes"    "$(grep -c 'RemainAfterExit=yes' <<<"$MS")" "1"
check "ExecStart = script"     "$(grep -c "ExecStart=$WORK/mlx5.sh" <<<"$MS")" "1"

echo "== bnxt: the offloads off first, then the rings; a refusal fails the unit =="
# The script on a card that keeps its own settings (files in $CARD) and follows a bnxt_en's rules: while GRO is on it takes rx 2047 at most, a
# ring above its maximum is refused with 81, and ethtool -K answers 0 when it changed only some of what was asked (ethtool 6.7 does that).
# KEEPS: the offloads it will not turn off. TAKES: the largest rx it takes, whatever maximum it names.
CARD="$WORK/card"; mkdir -p "$CARD"
card() {    # <max rx> <max tx>: a card as a boot leaves it
    local f; for f in gro lro gso tso; do echo on >"$CARD/$f"; done
    echo 511 >"$CARD/rx"; echo 511 >"$CARD/tx"; echo "$1" >"$CARD/maxrx"; echo "$2" >"$CARD/maxtx"; KEEPS="" TAKES=99999
}
# the card's side; runs in the script's own bash
card_ethtool() {
    local maxrx maxtx; maxrx=$(cat "$CARD/maxrx"); maxtx=$(cat "$CARD/maxtx")
    echo "$*" >>"$CARD/calls"
    [[ "$2" == enp1s0 ]] || { echo "Cannot get device settings: No such device" >&2; return 71; }
    if [[ "$maxrx" =~ ^[0-9]+$ && "$(cat "$CARD/gro")" == on ]] && (( maxrx > 2047 )); then maxrx=2047; fi
    case "$1" in
        -K) shift 2; while (( $# )); do [[ " $KEEPS " == *" $1 "* ]] || echo "$2" >"$CARD/$1"; shift 2; done ;;
        -k) printf 'Features for %s:\nrx-checksumming: on\ntcp-segmentation-offload: %s\n\ttx-tcp-segmentation: on\ngeneric-segmentation-offload: %s\ngeneric-receive-offload: %s\nlarge-receive-offload: %s\n' \
                "$2" "$(cat "$CARD/tso")" "$(cat "$CARD/gso")" "$(cat "$CARD/gro")" "$(cat "$CARD/lro")" ;;
        -g) printf 'Ring parameters for %s:\nPre-set maximums:\nRX:\t\t%s\nRX Mini:\tn/a\nTX:\t\t%s\nCurrent hardware settings:\nRX:\t\t%s\nRX Mini:\tn/a\nTX:\t\t%s\n' \
                "$2" "$maxrx" "$maxtx" "$(cat "$CARD/rx")" "$(cat "$CARD/tx")" ;;
        -G) [[ "$maxrx" =~ ^[0-9]+$ ]] || maxrx=99999; [[ "$maxtx" =~ ^[0-9]+$ ]] || maxtx=99999
            (( $4 <= maxrx && $6 <= maxtx && $4 <= TAKES )) || { echo "netlink error: Invalid argument" >&2; return 81; }
            echo "$4" >"$CARD/rx"; echo "$6" >"$CARD/tx" ;;
    esac
}
tune() {    # [default-route NIC] -> "its status|gro lro gso tso|rx/tx", and what it logged is in $CARD/log
    _nic_render_bnxt_script >"$CARD/tune.sh"; : >"$CARD/calls"; : >"$CARD/log"
    ( MOCK_NIC=${1-enp1s0}
      ip()      { [[ -n "$MOCK_NIC" ]] && echo "default via 10.0.0.1 dev $MOCK_NIC proto static"; }
      ethtool() { card_ethtool "$@"; }
      logger()  { printf '%s\n' "${*: -1}" >>"$CARD/log"; }
      export -f ip ethtool card_ethtool logger; export MOCK_NIC CARD KEEPS TAKES
      bash "$CARD/tune.sh" ) >"$CARD/out" 2>&1
    printf '%s|%s %s %s %s|%s/%s' "$?" "$(cat "$CARD/gro")" "$(cat "$CARD/lro")" "$(cat "$CARD/gso")" "$(cat "$CARD/tso")" "$(cat "$CARD/rx")" "$(cat "$CARD/tx")"
}
logged() { grep -cF -- "$1" "$CARD/log"; }
card 8191 2047
check "a card as a boot leaves it -> offloads off, rings 2048/512"  "$(tune)" "0|off off off off|2048/512"
check "  it says so once, and nothing was refused"                  "$(logged 'tuned enp1s0 (gro/lro/gso/tso off, rings 2048/512)')|$(logged refused)" "1|0"
check "  again: the same"                                           "$(tune)" "0|off off off off|2048/512"
( BNXT_RX_RING=4096 BNXT_TX_RING=1024; card 8191 2047; tune ) >"$CARD/other"
check "the numbers are BNXT_RX_RING and BNXT_TX_RING"               "$(cat "$CARD/other")" "0|off off off off|4096/1024"
card 2048 512;  check "a maximum of exactly 2048/512"               "$(tune)" "0|off off off off|2048/512"
card 2047 511;  check "a lower maximum -> the request halved to the power of two up to it" "$(tune)|$(logged 'rings 1024/256)')" "0|off off off off|1024/256|1"
card 100 60;    check "a much lower one"                            "$(tune)" "0|off off off off|64/32"
card n/a n/a;   check "no maximum to read -> 2048/512 is asked for" "$(tune)" "0|off off off off|2048/512"
# what the card refuses: exit 1, and the log names it; the rest is done
card 8191 2047; KEEPS=gro; check "gro stays on -> exit 1; the rings it takes with GRO on" "$(tune)|$(logged 'refused: generic-receive-offload off')" "1|on off off off|1024/512|1"
card 8191 2047; KEEPS=lro; check "lro stays on -> exit 1" "$(tune)|$(logged 'refused: large-receive-offload off')"        "1|off on off off|2048/512|1"
card 8191 2047; KEEPS=gso; check "gso stays on -> exit 1" "$(tune)|$(logged 'refused: generic-segmentation-offload off')" "1|off off on off|2048/512|1"
card 8191 2047; KEEPS=tso; check "tso stays on -> exit 1" "$(tune)|$(logged 'refused: tcp-segmentation-offload off')"     "1|off off off on|2048/512|1"
check "  then nothing claims the card is tuned"           "$(logged tuned)" "0"
card 8191 2047; TAKES=1024; check "2048/512 refused -> exit 1, rings 512/512" "$(tune)|$(logged 'refused: rings rx 2048 tx 512')" "1|off off off off|512/512|1"
card 8191 2047; TAKES=256;  check "512/512 refused too -> exit 1, rings as they were" "$(tune)" "1|off off off off|511/511"
card 8191 2047; check "no default route -> exit 1, nothing is asked of any card" "$(tune "")|$(grep -c . "$CARD/calls")|$(logged 'no default-route NIC')" "1|on on on on|511/511|0|1"
card 8191 2047; check "a NIC that is not there -> exit 1"           "$(tune enp9s9)" "1|on on on on|511/511"
check "nothing in the script hides a refusal"                       "$(_nic_render_bnxt_script | grep -cE '\|\| *(true|:|logger|echo)')" "0"
check "the script says what it asks of a lower maximum and after a refusal; no largest power of two it takes" "$(_nic_render_bnxt_script | grep -cxF -e '# The rings. Where the card reports a lower maximum, the request is halved to the power of' -e '# two up to it; if the card refuses what is asked, 512/512 is tried once.')|$(_nic_render_bnxt_script | grep -c 'largest power of two')" "2|0"

echo "== bnxt service =="
BS=$(_nic_render_bnxt_service)
check "Before=solana.service" "$(grep -c 'Before=solana.service' <<<"$BS")" "1"
check "RemainAfterExit=yes"   "$(grep -c 'RemainAfterExit=yes' <<<"$BS")" "1"
# A failed unit must not keep the validator down: nothing may need this one.
needs_it() { grep -rhE '^[^#]*(Requires|Requisite|BindsTo|PartOf|Wants|Upholds)=.*nic-tuning' "$@" | grep -c .; }
printf 'Requires=network.target nic-tuning.service\n' >"$WORK/needs"
check "a unit that needs it would be seen"         "$(needs_it "$WORK/needs")" "1"
check "no unit needs it, so solana.service starts after it failed too" "$(needs_it "$ROOT/lib" "$ROOT/deeploy.sh")|$(grep -cE '^(RequiredBy|UpheldBy)=' <<<"$BS")" "0|0"

echo "== dispatch: mlx5_core =="
state_set nic_driver mlx5_core; : >"$CALLS"
nic_run >/dev/null 2>&1
check_true  "mlx5 script written"  "[[ -x \"$WORK/mlx5.sh\" ]]"
check_true  "mlx5 service written" "[[ -f \"$WORK/mlx5.service\" ]]"
check "mlx5 service enabled"       "$(grep -c 'systemctl enable mlx5-irq-affinity.service' "$CALLS")" "1"
check_false "no nic-tuning for mlx5" "[[ -f \"$WORK/nic.service\" ]]"

echo "== dispatch: bnxt_en =="
state_set nic_driver bnxt_en; : >"$CALLS"; rm -f "$WORK/nic.sh" "$WORK/nic.service"
nic_bnxt_xdp_test() { return 0; }   # stub the heavy clone/build for the setup test
bash()  { echo "bash $*" >>"$CALLS"; }   # and the tuning script: it is not for the card of the host this runs on
pgrep() { return 1; }
nic_run >/dev/null 2>&1
check_true "nic-tuning script written"  "[[ -x \"$WORK/nic.sh\" ]]"
check_true "nic-tuning service written" "[[ -f \"$WORK/nic.service\" ]]"
check "nic-tuning enabled"              "$(grep -c 'systemctl enable nic-tuning.service' "$CALLS")" "1"
check "the card is tuned now, once"     "$(grep -c "^bash $WORK/nic.sh$" "$CALLS")" "1"
unset -f bash pgrep

echo "== bnxt: phase 6 goes on after a refusal, and leaves the card of a running validator alone =="
# setup <the tuning script's status> <pgrep's status>, as the installer runs it -> "its status|runs of the script|XDP tests"
setup() {
    local script_rc=$1 pgrep_rc=$2; : >"$CALLS"
    ( set -Eeuo pipefail; deeploy_init_traps; trap - EXIT
      bash()  { echo "bash $*" >>"$CALLS"; return "$script_rc"; }
      pgrep() { echo "pgrep $*" >>"$CALLS"; return "$pgrep_rc"; }
      nic_bnxt_xdp_test() { echo xdp >>"$CALLS"; }
      nic_bnxt_setup ) >"$WORK/setup.out" 2>&1
    printf '%s|%s|%s' "$?" "$(grep -c "^bash $WORK/nic.sh$" "$CALLS")" "$(grep -c '^xdp$' "$CALLS")"
}
said() { grep -c -- "$1" "$WORK/setup.out"; }
check "the card takes it all -> no warning"           "$(setup 0 1)|$(said 'did not go through')" "0|1|1|0"
check "the card refuses -> a warning, and it goes on" "$(setup 1 1)|$(said 'WARN.*did not go through')|$(said FAIL)" "0|1|1|1|0"
check "the validator runs -> the card is left alone, and it says so" "$(setup 0 0)|$(said 'the card is left as it is')" "0|0|1|1"
check "  asked by the validator's own command line"   "$(grep -c '^pgrep -f ^agave-validator --identity$' "$CALLS")" "1"
check "  the script and the unit are written all the same" "$([[ -x "$WORK/nic.sh" && -f "$WORK/nic.service" ]] && echo yes || echo no)|$(grep -c 'systemctl enable nic-tuning.service' "$CALLS")" "yes|1"

echo "== dispatch: other driver -> nothing =="
state_set nic_driver r8169; rm -f "$WORK/mlx5.service" "$WORK/nic.service"
nic_run >/dev/null 2>&1
check_false "no mlx5 service" "[[ -f \"$WORK/mlx5.service\" ]]"
check_false "no nic service"  "[[ -f \"$WORK/nic.service\" ]]"

echo "== bnxt ZC test: dry-run does no clone =="
unset -f nic_bnxt_xdp_test
source "$ROOT/lib/nic.sh"   # reload the real function (guard skips, so re-source won't redefine — define directly)
# Re-source is guarded; pull the real function back by clearing the guard.
_DEEPLOY_NIC_SOURCED=""; source "$ROOT/lib/nic.sh"
: >"$CALLS"
DRY_RUN=1 nic_bnxt_xdp_test >/dev/null 2>&1
DRY_RUN=0
check "dry-run: no git clone" "$(grep -c 'git clone' "$CALLS")" "0"

echo "== bnxt ZC test invokes binary with prod CLI (IP + --xdp-interface + --timeout-ms) =="
export XDPCALLS="$WORK/xdpcalls"; : >"$XDPCALLS"
export XDP_COMPAT_SRC="$WORK/xdpsrc"
ip()    { echo "default via 1.1.1.1 dev bnxtnic"; }
cargo() { :; }
git()   { if [[ "$1" == clone ]]; then local d=${!#}; mkdir -p "$d/target/release"
            printf '#!/bin/bash\necho "xdpargs: $*" >> "%s"\nexit 0\n' "$XDPCALLS" >"$d/target/release/xdptest"
            chmod +x "$d/target/release/xdptest"; fi; }
nic_bnxt_xdp_test >/dev/null 2>&1
check "xdp test: '8.8.8.8 --xdp-interface bnxtnic --timeout-ms 1000'" \
    "$(grep -c 'xdpargs: 8.8.8.8 --xdp-interface bnxtnic --timeout-ms 1000' "$XDPCALLS")" "1"

echo "== REGRESSION: nic resolves rustup cargo from ~/.cargo/bin (not on ambient PATH) =="
# The real-box bug: after a fresh rustup install, cargo lives in ~/.cargo/bin,
# which is NOT on the PATH nic.sh inherits -> 'cargo: command not found'. Use a
# REAL on-disk cargo (no cargo() shell mock, which would mask PATH resolution)
# and a CARGO_HOME whose bin is absent from PATH; ensure_cargo_env must find it.
unset -f cargo
CARGO_SBX="$WORK/cargohome"; mkdir -p "$CARGO_SBX/bin"
CARGOLOG="$WORK/cargo.log"; : >"$CARGOLOG"
printf '#!/bin/bash\necho "cargo $*" >> "%s"\nmkdir -p "$PWD/target/release"\nprintf "#!/bin/bash\\necho built >> \\"%s\\"\\nexit 0\\n" > "$PWD/target/release/xdptest"\nchmod +x "$PWD/target/release/xdptest"\n' "$CARGOLOG" "$XDPCALLS" >"$CARGO_SBX/bin/cargo"
chmod +x "$CARGO_SBX/bin/cargo"
printf 'export PATH="%s/bin:$PATH"\n' "$CARGO_SBX" >"$CARGO_SBX/env"
git()    { if [[ "$1" == clone ]]; then local d=${!#}; mkdir -p "$d"; fi; }   # bare clone; cargo makes the binary
setcap() { :; }
export XDP_COMPAT_SRC="$WORK/xdpsrc2"
RC=$( export CARGO_HOME="$CARGO_SBX" PATH="/usr/bin:/bin"      # cargo NOT on PATH initially
      command -v cargo >/dev/null 2>&1 && echo "PRE_FOUND" >&2
      nic_bnxt_xdp_test >/dev/null 2>&1; echo $? )
check "nic ZC test SUCCEEDS once cargo is resolved (rc 0)" "$RC" "0"
check "cargo build --release actually ran"                 "$(grep -c 'cargo build --release' "$CARGOLOG")" "1"

echo "== nic warns cleanly (no crash) when cargo is truly absent =="
git() { if [[ "$1" == clone ]]; then local d=${!#}; mkdir -p "$d"; fi; }
WOUT=$( export CARGO_HOME="$WORK/nocargo_at_all" PATH="/usr/bin:/bin" XDP_COMPAT_SRC="$WORK/xdpsrc3"
        nic_bnxt_xdp_test 2>&1; echo "rc=$?" )
check "absent cargo -> returns 1 (do-not-start)"  "$(grep -c 'rc=1' <<<"$WOUT")" "1"
check "absent cargo -> warns 'cargo not found'"   "$(grep -c 'cargo not found' <<<"$WOUT")" "1"

echo "== README Status: a failed bnxt XDP check only warns =="
# nic_bnxt_setup goes on after a failed check ("Proceeding, but XDP is
# unverified"), and phase 8 starts the validator; the README says so. Here the
# check fails and the tuning script is logged, not run.
BOUT=$( nic_bnxt_xdp_test() { return 1; }
        bash() { echo "bash $*" >>"$CALLS"; }; pgrep() { return 1; }
        NIC_TUNING_SCRIPT="$WORK/bnxt-fail.sh" NIC_TUNING_SERVICE="$WORK/bnxt-fail.service"
        nic_bnxt_setup 2>&1; echo "rc=$?" )
check "failed bnxt XDP check -> setup returns 0 and warns" "$(grep -c '^rc=0$' <<<"$BOUT")|$(grep -c 'Proceeding, but XDP is unverified' <<<"$BOUT")" "1|1"
check "README: a failed bnxt XDP check only warns" "$(grep -c 'On bnxt_en, a failed AF_XDP check prints "Do not start the validator." and' "$ROOT/README.md")" "1"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
