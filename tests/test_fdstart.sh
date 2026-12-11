#!/usr/bin/env bash
# Self-contained tests for lib/fdstart.sh (CLIENT=firebam: the gate after the
# reboot): no root, no such hardware. Every probe is a mock or a fixture.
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
unset CLIENT

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
require_root() { :; }
said() { grep -c -- "$1" "$WORK/out"; }
PROC_CPUINFO="$WORK/cpuinfo"; HUGEPAGES_1G="$WORK/nr"; MODULE_SYSFS_ROOT="$WORK/module"; AUX_SYSFS_ROOT="$WORK/aux"
_install_read_cmdline()  { printf 'BOOT_IMAGE=/vmlinuz root=UUID=x ro %s\n' "$BOOTED"; }
_install_read_isolated() { printf '%s\n' "$ISOLATED"; }
ethtool() {                                       # -g: the rings, -k: the offloads
    case "$1" in
        -g) printf 'Ring parameters for %s:\nPre-set maximums:\nRX:\t8191\nTX:\t2047\nCurrent hardware settings:\nRX:\t%s\nTX:\t%s\n' "$2" "${RINGS% *}" "${RINGS#* }" ;;
        -k) printf 'Features for %s:\ngeneric-segmentation-offload: off\ngeneric-receive-offload: %s\nrx-gro-hw: off\n' "$2" "$GRO" ;;
    esac
}
PARAMS='isolcpus=domain,managed_irq,1-23,25-47 nohz_full=1-23,25-47 rcu_nocbs=1-23,25-47 irqaffinity=0,24 hugepagesz=1G hugepages=156 panic=30 nvme_core.default_ps_max_latency_us=0 amd_pstate=passive'
# The state of a box after phase 6 and a good reboot.
box() {                                           # <driver>
    rm -rf "${DEEPLOY_STATE_DIR:?}/state.d" "$MODULE_SYSFS_ROOT" "$AUX_SYSFS_ROOT"; mkdir -p "$DEEPLOY_STATE_DIR/state.d" "$MODULE_SYSFS_ROOT" "$AUX_SYSFS_ROOT"
    state_set client firebam; state_set fd_iso 1-23,25-47; state_set fd_hk 0,24; state_set fd_hugepages 156; state_set isolated_set 1-23,25-47
    state_set nic_driver "$1"; state_set fd_nic enp1s0
    case "$1" in ice) state_set fd_rings "4096 2048"; RINGS="4096 2048" ;; bnxt_en) state_set fd_rings "8191 2047"; RINGS="8191 2047" ;; *) RINGS="1024 1024" ;; esac
    BOOTED="quiet $PARAMS" ISOLATED=1-23,25-47 GRO=off; echo 156 >"$HUGEPAGES_1G"; printf 'vendor_id\t: AuthenticAMD\n' >"$PROC_CPUINFO"
}
gate() { ( fd_reboot_gate ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(said '\[FAIL\]')"; }
# One thing that is not as it should be: its own line, and the last one that refuses.
bad() { check "$1" "$(gate)|$(said "$2")" "1|2|1"; }

echo "== a box that came up as it should =="
for d in mlx5_core ice bnxt_en i40e; do box "$d"; check "$d -> goes on" "$(gate)|$(said 'as phase 6 left it')" "0|0|1"; done
box mlx5_core; printf 'vendor_id\t: GenuineIntel\n' >"$PROC_CPUINFO"; BOOTED="quiet ${PARAMS% amd_pstate=passive}"
check "Intel: amd_pstate is not asked for" "$(gate)" "0|0"

echo "== and one that did not: the kernel =="
box mlx5_core; BOOTED=quiet;                                   bad "started without the parameters"     'without what phase 6 wrote: isolcpus nohz_full rcu_nocbs irqaffinity hugepagesz hugepages panic nvme_core.default_ps_max_latency_us amd_pstate\.'
box mlx5_core; BOOTED="quiet ${PARAMS/panic=30/panic=0}";      bad "one parameter has another value"    'without what phase 6 wrote: panic\.'
box mlx5_core; BOOTED="quiet ${PARAMS/hugepages=156/hugepages=15}"; bad "hugepages=15 is not hugepages=156" 'without what phase 6 wrote: hugepages\.'
box mlx5_core; ISOLATED=1-23;                                  bad "other CPUs are isolated"            "the isolated CPUs are '1-23', not 1-23,25-47"
box mlx5_core; ISOLATED="";                                    bad "none are"                           "the isolated CPUs are 'none'"
box mlx5_core; echo 150 >"$HUGEPAGES_1G";                      bad "fewer huge pages"                   '150 huge pages of 1 GiB, not 156'
box mlx5_core; rm "$HUGEPAGES_1G";                             bad "no huge pages of 1 GiB at all"      'no huge pages of 1 GiB, not 156'
box mlx5_core; state_clear fd_hugepages;                       bad "phase 6 has not recorded what it wrote" 'is not recorded: run phase 6 again'

echo "== the network card =="
box ice; mkdir "$MODULE_SYSFS_ROOT/irdma";                     bad "ice: irdma is loaded"               'irdma is loaded'
box ice; mkdir -p "$AUX_SYSFS_ROOT/ice.roce.1/driver";         bad "ice: a driver is bound to its RoCE device" 'irdma is loaded'
box ice; mkdir -p "$AUX_SYSFS_ROOT/ice.roce.1";                check "ice: a RoCE device without a driver -> goes on" "$(gate)" "0|0"
box ice; RINGS="2048 2048";                                    bad "ice: other rings"                   'the rings of enp1s0 are 2048 2048, not 4096 2048'
box ice; state_clear fd_rings;                                 bad "ice: no rings recorded"             'the rings enp1s0 should have are not recorded'
box bnxt_en; RINGS="511 511";                                  bad "bnxt_en: other rings"               'the rings of enp1s0 are 511 511, not 8191 2047'
box bnxt_en; GRO=on;                                           bad "bnxt_en: GRO is on"                 'GRO is not off on enp1s0'
box mlx5_core; mkdir "$MODULE_SYSFS_ROOT/irdma"; RINGS="511 511" GRO=on; check "mlx5_core: none of this is asked" "$(gate)" "0|0"
box bnxt_en; RINGS="511 511" GRO=on ISOLATED="" BOOTED=quiet;  check "all at once: every line, then one refusal" "$(gate)|$(said '4 of the checks above failed')" "1|5|1"

echo "== a first start that went badly =="
box mlx5_core; state_set fd_first_start armed;                 bad "unattended -> not again"            'did not end well last time'
check "at a terminal -> goes on"                               "$(NONINTERACTIVE=0 gate)" "0|0"
box mlx5_core; state_set fd_first_start ok;                    check "one that went well -> goes on"    "$(gate)" "0|0"

echo "== every way to phase 8 =="
box mlx5_core; ISOLATED=""
( POST_REBOOT=1; state_set reboot_required 1; _install_reboot_boundary ) >"$WORK/out" 2>&1
check "the resume after the reboot stops at it, and records no reboot" "$?|$(said 'FireBAM is not started')|$(state_get reboot_done -)" "1|1|-"
box mlx5_core; ( POST_REBOOT=1; state_set reboot_required 1; _install_reboot_boundary ) >"$WORK/out" 2>&1
check "  control: a good box goes on"  "$?|$(state_get reboot_done - | grep -c 20)" "0|1"
box mlx5_core; check "where the install asks, a FireBAM box gets this gate" "$( ( fd_reboot_gate() { echo FD-GATE; }; _install_verify_isolation ) 2>&1)" "FD-GATE"
box mlx5_core; state_set client jito; ISOLATED=""; ( _install_verify_isolation ) >"$WORK/out" 2>&1
check "an Agave box has its own check" "$?|$(said 'CPU isolation NOT applied')|$(said 'FireBAM')" "1|1|0"
box mlx5_core; ISOLATED=""; ( DRY_RUN=1; fd_reboot_gate ) >"$WORK/out" 2>&1; check "a dry run reads nothing" "$?" "0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
