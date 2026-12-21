#!/usr/bin/env bash
# Self-contained tests for lib/fdstart.sh (CLIENT=firebam: the gate after the
# reboot, the first start, the wait): no root, no such hardware, no systemd. Every
# probe is a mock or a fixture.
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
PROC_ROOT="$WORK/proc"; SOLANA_SERVICE="$WORK/solana.service"; PROC_CPUINFO="$WORK/cpuinfo"; HUGEPAGES_1G="$WORK/nr"; MODULE_SYSFS_ROOT="$WORK/module"; AUX_SYSFS_ROOT="$WORK/aux"
# The host's /etc/resolv.conf decides the form of the unit (fd_unit_text): the test's own file, never the
# one of the machine it runs on. stub: systemd-resolved's stub, where the unit runs configure through nsenter.
HOST_RESOLV_CONF="$WORK/host-resolv.conf"; FD_RESOLV_FILE="$WORK/fd-resolv.conf"
resolv() { if [[ "$1" == stub ]]; then printf '%s\n' 'nameserver 127.0.0.53' 'options edns0 trust-ad'; else printf '%s\n' 'nameserver 203.0.113.53' 'options edns0 trust-ad'; fi >"$HOST_RESOLV_CONF"; }
resolv plain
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
    fd_unit_text >"$SOLANA_SERVICE"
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
for k in fd_iso fd_hk fd_hugepages; do box mlx5_core; state_clear $k; bad "phase 6 has not recorded $k" 'is not recorded: run phase 6 again'; done
box mlx5_core; check "what an earlier check counted is not in it" "$(_FD_GATE_BAD=3 gate)" "0|0"

echo "== the release the unit starts =="
box mlx5_core; check "the one that was built -> goes on, and says which" "$(gate)|$(said 'solana.service starts FireBAM v26.11.4$')" "0|0|1"
echo 'ExecStopPost=/opt/other/after' >>"$SOLANA_SERVICE"; check "  a command of another kind after it -> the same" "$(gate)" "0|0"
OTHER='solana.service starts FireBAM v26.11.4 (/opt/firebam/v26.11.4/bin/firedancer), and the release built here is v26.12.0. Phase 6 has to set the box up for that one: deeploy.sh install --only 6$'
box mlx5_core; state_set firebam_tag v26.12.0;                 bad "another one was built after phase 6" "$OTHER"
box mlx5_core; state_set firebam_tag v26.12.0; mark_phase_done 6; bad "  whatever the mark of phase 6 says"    "$OTHER"
fd_unit_text >"$SOLANA_SERVICE"; check "  phase 6 has run for it -> goes on" "$(gate)|$(said 'solana.service starts FireBAM v26.12.0$')" "0|0|1"
UP='solana.service starts FireBAM v26.11.4 (/opt/firebam/v26.11.4/bin/firedancer), and the release built here is v26.12.0. To move to that one is an upgrade, which is not in this version of DeePloy. To build v26.11.4 again, set FIREBAM_TAG="v26.11.4" and run: deeploy.sh install --only 4$'
box mlx5_core; state_set firebam_tag v26.12.0; state_set fd_first_start ok; bad "  the one the unit starts has been started: phase 6 would be an upgrade" "$UP"
box mlx5_core; rm "$SOLANA_SERVICE";                           bad "there is no unit"                    'solana.service starts nothing, and the release built here is v26.11.4'
box mlx5_core; printf '[Service]\nExecStart=/opt/other/firedancer run --config x\n' >"$SOLANA_SERVICE"; bad "it starts something else" 'solana.service starts /opt/other/firedancer, and the release'

echo "== the same, where the unit runs configure through nsenter =="
# On a host with systemd-resolved's stub ExecStartPre= is '+<nsenter> --mount=/proc/1/ns/mnt -- <firedancer> configure …'
# (fd_unit_text). What the unit starts, and its release, are ExecStart='s in either form.
NS='^ExecStartPre=+/usr/bin/nsenter --mount=/proc/1/ns/mnt -- /opt/firebam/v26.11.4/bin/firedancer configure init '
EXEC='/opt/firebam/v26.11.4/bin/firedancer run --config /opt/firebam/v26.11.4/config.toml'
for host in plain stub; do
    resolv "$host"; box mlx5_core
    check "$host: configure through nsenter (the form under test)" "$(grep -c -- "$NS" "$SOLANA_SERVICE")" "$([[ "$host" == stub ]] && echo 1 || echo 0)"
    check "  what the unit starts, and its release -> ExecStart's"  "$(_fd_unit_exec)|$(_fd_unit_tag)" "$EXEC|v26.11.4"
    check "  the one that was built -> goes on"                     "$(gate)|$(said 'solana.service starts FireBAM v26.11.4$')" "0|0|1"
    box mlx5_core; state_set firebam_tag v26.12.0;                  bad "  another one was built after phase 6" "$OTHER"
done
# systemd takes the lines in any order. With ExecStartPre= last, a pattern that took it too would read nsenter's line.
resolv stub; box mlx5_core; awk '/^ExecStartPre=/ { pre = $0; next } { print } /^ExecStart=/ { print pre }' "$SOLANA_SERVICE" >"$WORK/unit" && mv "$WORK/unit" "$SOLANA_SERVICE"
check "stub, ExecStartPre= after ExecStart= (the order under test) -> ExecStart's all the same" "$(grep -oE '^ExecStart(Pre)?=' "$SOLANA_SERVICE" | tr '\n' ' ')|$(_fd_unit_exec)|$(_fd_unit_tag)|$(gate)" "ExecStart= ExecStartPre= |$EXEC|v26.11.4|0|0"
resolv plain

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

# --- phase 8: a small stand-in for systemd and the network. What the install does to them is applied, so the cases read the
# outcome: SVC and TIMER (active|inactive), ENABLED (yes|no) are files.
set_to() { printf '%s' "$2" >"$WORK/$1"; }
is() { cat "$WORK/$1" 2>/dev/null; }
CMDS="$WORK/cmds"
run() {
    printf '%s\n' "$*" >>"$CMDS"
    case "$*" in
        "systemctl start solana.service") [[ "$START" == fails ]] && return 1; set_to SVC active; [[ "$START" == cuts ]] && set_to NET no; return 0 ;;
        "systemctl stop deeploy-fd-deadman.timer") [[ "$TIMER_STAYS" == yes ]] || set_to TIMER inactive ;;
        systemd-run*) case "$ARM" in fails) return 1 ;; silent) ;; *) set_to TIMER active ;; esac ;;
        sync) set_to SYNCED "$(state_get fd_first_start -)" ;;
        "systemctl enable solana.service")  set_to ENABLED yes ;;
        "systemctl disable solana.service") set_to ENABLED no ;;
    esac
    return 0
}
systemctl() {
    case "$*" in
        "is-active --quiet solana.service")  [[ "$(is SVC)" == active ]] ;;
        "is-enabled --quiet solana.service") [[ "$(is ENABLED)" == yes ]] ;;
        "show -p ActiveState --value deeploy-fd-deadman.timer") is TIMER ;;
        "show -p MainPID --value solana.service") echo "$PID" ;;
        *) echo "unexpected: systemctl $*" >>"$CMDS"; return 1 ;;
    esac
}
_fd_tcp() { echo "$1" >>"$WORK/tcp"; [[ "$(is NET)" == yes ]]; }
_fd_xdp_mode() { echo "$XDP"; }
echo "== what is left of it in its cgroup =="
mkdir "$WORK/cgroup"; printf '41\n42\n' >"$WORK/cgroup/cgroup.procs"
check "its processes"                   "$(FD_CGROUP="$WORK/cgroup"; fd_unit_procs | tr '\n' ' ')" "41 42 "
check "no cgroup: none"                 "$(FD_CGROUP="$WORK/no-cgroup"; fd_unit_procs 2>&1)" ""

fd_unit_procs() { if [[ "$(is SVC)" == active || "$LEFT" == yes ]]; then echo 4242; fi; }
sleep() { echo "$1" >>"$WORK/slept"; set_to CLOCK $(( $(is CLOCK) + ${1%.*} )); }
date() { if [[ "$*" == +%s ]]; then is CLOCK; else command date "$@"; fi; }
journalctl() { printf 'NOTICE  12-11 01:00:00 something\n\033[31mERR\033[0m     12-11 01:00:01 on %s: it broke\n' "$(uname -n)"; }
node8() { box mlx5_core; : >"$CMDS"; rm -f "$WORK/SYNCED"; : >"$WORK/tcp"; : >"$WORK/slept"; set_to SVC inactive; set_to TIMER inactive; set_to ENABLED no; set_to NET yes; set_to CLOCK 1000
          XDP=1 START=works ARM=works TIMER_STAYS=no LEFT=no PID=0; }
start() { ( fd_start_service ) >"$WORK/out" 2>&1; printf '%s|svc %s|timer %s|enabled %s|first %s' "$?" "$(is SVC)" "$(is TIMER)" "$(is ENABLED)" "$(state_get fd_first_start -)"; }

echo "== the network check =="
node8; fd_net_works; check "one answers in each of three rounds, 5 s apart" "$?|$(tr '\n' ' ' <"$WORK/tcp")|$(tr '\n' ' ' <"$WORK/slept")" "0|1.1.1.1 1.1.1.1 1.1.1.1 |5 5 "
node8; set_to NET no; fd_net_works; check "none answers -> no, after the first round" "$?|$(tr '\n' ' ' <"$WORK/tcp")" "1|1.1.1.1 8.8.8.8 9.9.9.9 "
node8; n=0; _fd_tcp() { echo "$1" >>"$WORK/tcp"; [[ "$1" == 9.9.9.9 ]]; }; fd_net_works; check "only the third answers -> yes" "$?" "0"
_fd_tcp() { echo "$1" >>"$WORK/tcp"; (( $(grep -c . "$WORK/tcp") < 3 )); }; node8; fd_net_works; check "it stops answering in the third round -> no" "$?" "1"
_fd_tcp() { echo "$1" >>"$WORK/tcp"; [[ "$(is NET)" == yes ]]; }

echo "== the first start =="
node8; check "it goes well: enabled, the reboot called off"  "$(start)" "0|svc active|timer inactive|enabled yes|first ok"
check "  in this order" "$(sed 's/^systemd-run.*/armed/' "$CMDS" | tr '\n' ';')" \
    "sync;systemctl stop deeploy-fd-deadman.timer;systemctl reset-failed deeploy-fd-deadman.timer deeploy-fd-deadman.service;armed;systemctl daemon-reload;systemctl start solana.service;systemctl stop deeploy-fd-deadman.timer;systemctl enable solana.service;"
check "  the mark of a first start is on the disk before it"  "$(is SYNCED)" "armed"
check "  the reboot that was armed"                          "$(grep '^systemd-run' "$CMDS")" "systemd-run --unit=deeploy-fd-deadman --on-active=10min --timer-property=AccuracySec=1s /usr/bin/systemctl reboot"
node8; set_to ENABLED yes; XDP=""; start >/dev/null; check "a unit that was enabled is not, until it has gone well" "$(is ENABLED)" "no"
node8; set_to NET no; check "no network before it -> refused, nothing armed or started" "$(start)|$(said 'Nothing was started')|$(grep -c 'systemd-run\|start solana' "$CMDS")" "1|svc inactive|timer inactive|enabled no|first -|1|0"
node8; ARM=fails;  check "the reboot cannot be armed -> refused"       "$(start)|$(said 'could not be armed')" "1|svc inactive|timer inactive|enabled no|first -|1"
node8; ARM=silent; check "  nor is it there after the command -> refused" "$(start)|$(said 'could not be armed')" "1|svc inactive|timer inactive|enabled no|first -|1"
check "  and it is taken away again, should it be there after all" "$(tail -n 1 "$CMDS")" "systemctl stop deeploy-fd-deadman.timer"
node8; START=fails; check "it does not start -> the reboot stays armed"   "$(start)|$(said 'it did not start')" "1|svc inactive|timer active|enabled no|first armed|1"
check "  its journal is printed, without colors and the host's name"   "$(said '^    ERR     12-11 01:00:01 on <host>: it broke$')|$(grep -c "$(uname -n)" "$WORK/out")" "1|0"
node8; START=cuts; check "it cuts the network -> the reboot stays armed"  "$(start)|$(said 'the network does not work any more')" "1|svc active|timer active|enabled no|first armed|1"
node8; XDP="";     check "XDP does not appear -> the reboot stays armed"  "$(start)|$(said 'XDP did not appear on enp1s0 within 120 s')" "1|svc active|timer active|enabled no|first armed|1"
_fd_tcp() { set_to SVC inactive; return 0; }      # the network answers, and FireBAM is gone meanwhile
node8; check "it dies while the network is looked at -> the reboot stays armed" "$(start)|$(said 'was running, and is not any more')" "1|svc inactive|timer active|enabled no|first armed|1"
_fd_tcp() { echo "$1" >>"$WORK/tcp"; [[ "$(is NET)" == yes ]]; }
node8; TIMER_STAYS=yes; check "the reboot cannot be called off -> it says so, and nothing starts at boot" "$(start)|$(said 'could not be called off')" "1|svc active|timer active|enabled no|first armed|1"
node8; state_set fd_first_start armed; check "once more after a bad one -> it warns, and tries" "$(start)|$(said 'did not end well')" "0|svc active|timer inactive|enabled yes|first ok|1"
node8; set_to SVC active; set_to TIMER active; state_set fd_first_start armed
check "it runs, but the run that started it was cut off: good -> called off, enabled, not restarted" "$(start)|$(grep -c 'start solana' "$CMDS")" "0|svc active|timer inactive|enabled yes|first ok|0"
node8; set_to SVC active; set_to TIMER active; set_to NET no; state_set fd_first_start armed
check "  the same, and the network is gone -> the reboot stays armed, and it says so" "$(start)|$(said 'The box reboots by itself')" "1|svc active|timer active|enabled no|first armed|1"
node8; set_to SVC active
check "started by hand, and it is well -> enabled, nothing else" "$(start)|$(cat "$CMDS")" "0|svc active|timer inactive|enabled yes|first ok|systemctl enable solana.service"
node8; set_to SVC active; XDP=""
check "  the same, without XDP -> not enabled, and it says why" "$(start)|$(said 'not as it should: XDP did not appear')|$(said 'reboots by itself')" "1|svc active|timer inactive|enabled no|first -|1|0"
node8; set_to SVC active; ( DRY_RUN=1 _STATE_SHADOW=""; fd_start_service ) >"$WORK/out" 2>&1; check "  a dry run leaves it" "$?|$(cat "$CMDS")" "0|"
node8; ( DRY_RUN=1 _STATE_SHADOW=""; fd_start_service ) >"$WORK/out" 2>&1; check "a dry run starts nothing" "$?|$(cat "$CMDS")|$(state_get fd_first_start -)" "0||-"

echo "== another release, after a first start that went badly =="
# v26.11.4 did not start well, and 'install --only 4' has built v26.12.0 since. What 'install --only 8' does, at a terminal.
only8() { ( NONINTERACTIVE=0; start_precheck_disk() { :; }; fd_wait_catchup() { :; }; fd_verify_run() { :; }; fd_print_summary() { :; }; fd_start_run ) >"$WORK/out" 2>&1
          printf '%s|svc %s|enabled %s|first %s|%s' "$?" "$(is SVC)" "$(is ENABLED)" "$(state_get fd_first_start -)" "$(grep -c 'start solana' "$CMDS")"; }
after_bad() { node8; state_set fd_first_start armed; state_set firebam_tag v26.12.0; state_set fd_bin /opt/firebam/v26.12.0/bin/firedancer; }
after_bad; check "phase 6 has not run for it -> refused: the old one would start and be taken for the new" "$(only8)|$(said "$OTHER")" "1|svc inactive|enabled no|first armed|0|1"
after_bad; fd_unit_text >"$SOLANA_SERVICE"; check "  it has -> the new one starts" "$(only8)" "0|svc active|enabled yes|first ok|1"

echo "== a later start =="
node8; state_set fd_first_start ok; check "a plain start, enabled, no reboot armed" "$(start)|$(grep -c 'systemd-run' "$CMDS")" "0|svc active|timer inactive|enabled yes|first ok|0"
check "  in this order" "$(tr '\n' ';' <"$CMDS")" "systemctl daemon-reload;systemctl enable solana.service;systemctl start solana.service;"
for f in ok armed; do node8; LEFT=yes; state_set fd_first_start $f; check "not running, but a process of it is left ($f) -> refused" "$(start)|$(said 'still has processes')|$(cat "$CMDS")" "1|svc inactive|timer inactive|enabled no|first $f|1|"; done
node8; state_set fd_first_start ok; set_to SVC active; check "it runs -> left alone" "$(start)|$(cat "$CMDS")" "0|svc active|timer inactive|enabled no|first ok|"

echo "== until XDP is there =="
node8; set_to READS 0; _fd_xdp_mode() { local n; n=$(is READS); set_to READS $((n + 1)); (( n < 3 )) || echo 1; }
check "it comes after a while"          "$(_fd_xdp_appears enp1s0 120; echo $?)|$(tr '\n' ' ' <"$WORK/slept")" "0|2 2 2 "
node8; _fd_xdp_mode() { :; }
check "it does not come -> no, after the seconds it was given" "$(_fd_xdp_appears enp1s0 120; echo $?)|$(grep -c . "$WORK/slept")" "1|60"

echo "== the kind of XDP program =="
unset -f _fd_xdp_mode
# shellcheck disable=SC1090  # the functions the cases above stood in for, again
eval "$(sed -n '/^_fd_xdp_mode()/p' "$ROOT/lib/fdstart.sh")"
ip() { [[ "$*" == "-d -j link show enp1s0" ]] && printf '%s\n' "$LINK"; }
LINK='[{"ifindex":2,"ifname":"enp1s0","mtu":1500,"xdp":{"mode":1,"prog":{"id":42,"jited":1}},"operstate":"UP"}]'; check "in the driver: 1" "$(_fd_xdp_mode enp1s0)" "1"
LINK='[{"ifindex":2,"ifname":"enp1s0","mtu":1500,"xdp":{"mode":2,"prog":{"id":42}},"operstate":"UP"}]';           check "in the kernel: 2" "$(_fd_xdp_mode enp1s0)" "2"
LINK='[{"ifindex":2,"ifname":"enp1s0","mtu":1500,"operstate":"UP"}]';                                              check "none: nothing"    "$(_fd_xdp_mode enp1s0)" ""

echo "== how far behind it is =="
curl() { printf '%s\n' "$*" >"$WORK/curl"; printf '%s\n' "$ANSWER"; }
ANSWER='{"jsonrpc":"2.0","result":434123456,"id":1}'; check "a slot, from an RPC" "$(_fd_slot http://x)|$(grep -c '"getSlot","params":\[{"commitment":"processed"}\]} http://x$' "$WORK/curl")" "434123456|1"
ANSWER='{"jsonrpc":"2.0","error":{"code":-32005,"message":"Node is behind by 42 slots"},"id":1}'; check "an error is no slot" "$(_fd_slot http://x)" ""
unset -f curl
_fd_slot() { case "$1" in "$DEFAULT_PUBLIC_RPC") echo "$THEM" ;; http://127.0.0.1:9899) echo "$US" ;; *) echo 1 ;; esac; }
lag() { node8; state_set rpc_port 9899; US=$1 THEM=$2 _FD_LAG=old; fd_lag_read; printf '%s|%s' "$_FD_LAG" "$_FD_LAG_SAYS"; }
check "behind"                          "$(lag 100 142)" "42|42 slots behind (us:100 them:142)"
check "no answer from this box"         "$(lag '' 142)" "|no slot from the node's RPC: it answers once the snapshot is loaded"
check "no port recorded -> the usual one" "$(state_clear rpc_port; _fd_slot() { if [[ "$1" == *:8899 || "$1" == "$DEFAULT_PUBLIC_RPC" ]]; then echo 7; fi; }; fd_lag_read; printf '%s' "$_FD_LAG")" "0"
check "no answer from the cluster"      "$(lag 100 '')" "|no slot from the cluster's RPC, $DEFAULT_PUBLIC_RPC (us:100)"

echo "== until it has caught up =="
# LAGS: what each reading finds, one word each; the last one stays. "-" is no answer.
fd_lag_read() { local -a w; read -r -a w <<<"$LAGS"; local n; n=$(is READS); set_to READS $((n + 1)); (( n < ${#w[@]} )) || n=$((${#w[@]} - 1)); _FD_LAG=${w[n]}; [[ "$_FD_LAG" != - ]] || _FD_LAG=""; _FD_LAG_SAYS="lag ${w[n]}"; }
wait8() { node8; set_to SVC active; set_to READS 0; LAGS=$1; ( CATCHUP_INTERVAL=15 FD_CATCHUP_TIMEOUT=600; fd_wait_catchup ) >"$WORK/out" 2>&1; printf '%s after %s s' "$?" "$(( $(is CLOCK) - 1000 ))"; }
check "within 50 slots twice, a minute apart -> caught up"   "$(wait8 '9000 50 10 5 1 0')" "0 after 75 s"
check "51 slots behind does not count"                       "$(wait8 '51')|$(said 'has not caught up in 600 s')" "1 after 615 s|1"
check "it falls back in between -> the minute starts again"  "$(wait8 '10 10 200 10')" "0 after 105 s"
check "no answer in between -> the same"                     "$(wait8 '10 10 - 10')" "0 after 105 s"
check "ahead of the cluster's RPC counts"                    "$(wait8 '-3')" "0 after 60 s"
check "never an answer -> it gives up"                       "$(wait8 '-')" "1 after 615 s"
node8; set_to READS 0; LAGS=0; ( fd_wait_catchup ) >"$WORK/out" 2>&1; check "FireBAM is not running -> it does not wait" "$?|$(said 'not active')" "1|1"
node8; ( DRY_RUN=1; fd_wait_catchup ) >"$WORK/out" 2>&1; check "a dry run does not wait either" "$?|$(said 'would compare')" "0|1"

echo "== the key move is printed, and no more =="
# UNIT: another unit than phase 6 wrote, or "none"
swap() { node8; case "${UNIT:-}" in "") ;; none) rm "$SOLANA_SERVICE" ;; *) printf '%s' "$UNIT" >"$SOLANA_SERVICE" ;; esac; PID=${RUNS:-0}; state_set fd_base /mnt/ledger/firedancer; state_set vote_account_pubkey Vote111111111111111111111111111111111111111; fd_print_swap_steps "$@"; }
OUT=$(swap /root/solana/mainnet-validator-keypair.json)
BIN=/opt/firebam/v26.11.4/bin/firedancer CFG=/opt/firebam/v26.11.4/config.toml
check "with the vote history, the binary and the config of the running unit" "$(grep -c "^ *$BIN set-identity /root/solana/mainnet-validator-keypair.json --vote-history-file /root/vote_history-staked.bin --config $CFG\$" <<<"$OUT")" "1"
# FireBAM's data folder, named in prose after the key move ("look in <folder> and ..."), is not a command.
check "every command of FireBAM has its full path and its config" "$(grep -E '(^|[ /])firedancer ' <<<"$OUT" | grep -vE '<its firedancer>|runs Firedancer|look in /mnt/ledger/firedancer and ' | grep -cvE "$BIN .* --config $CFG")" "0"
check "the old validator first"                                   "$(grep -n 'set-identity' <<<"$OUT" | head -1 | grep -c 'old-unstaked-keypair')" "1"
OFF=$(swap)
check "offbox: the key is read from standard input, and no command carries it" "$(grep -c "set-identity - --vote-history-file" <<<"$OFF")|$(grep -cE '< *[a-z]*\.json|mainnet-validator-keypair' <<<"$OFF")" "1|0"
check "the vote history is never left out"                        "$(grep -c 'do-not-require' <<<"$OUT$OFF")" "0"
# FireBAM v26.11.4 (0e888194, src/discof/votor/fd_votor_tile.c) opens both names of its vote history at start
# (:2932-2939), writes each record into the .bin.swp and then makes it the .bin (write_vote_history, :1262-1288): by
# RENAME_EXCHANGE (:1285) as it votes (:2644-2647), before a leader window (:2458) and when a set-identity leaves the
# old identity (:2141); by a plain rename (:1279-1284) when the set-identity takes the new one on (:2229-2234). Even
# during ordinary voting, a stop before the exchange can leave a higher slot in the .bin.swp or the same window in
# both files; during a set-identity the incoming identity may have no .bin yet (:2172-2177). So the text names the
# writing and not the set-identity alone. That .bin.swp is in FireBAM's folder or, if the guard moved it, in an
# archive next to it (share/deeploy-fd-guard.sh, 2). The guard compares only the records it recognises, by the key
# inside each, and tries to move a .bin.swp only when its highest slot is above that of every matching .bin and
# .bin.bak, or when it recognises no such record; it says nothing when it does not, and can fail (its unit's 10 s, a
# rename that fails, a live process): so the text names the journal and both places, says the guard runs and tries,
# and claims nothing more of it.
said_all() { sed -E 's/^ +//' <<<"$1" | tr '\n' ' ' | grep -c -F -- "$2"; }
check "before step c again: the guard's journal, on a line of its own, either way" "$(grep -c '^ *journalctl -u deeploy-fd-guard\.service$' <<<"$OUT$OFF")" "2"
check "  where to look: FireBAM's folder and the guard's archives next to it, by their paths" "$(said_all "$OUT" "and look in /mnt/ledger/firedancer and /mnt/ledger/firedancer-vh-archive-*: if FireBAM stopped while it was writing its vote history, which it does as it votes and not only in a set-identity, the newest record of the staked key's votes can be a .bin.swp there.")" "1"
check "  why a .bin.swp can be newer: FireBAM writes as it votes, not in a set-identity alone" "$(said_all "$OUT" "which it does as it votes and not only in a set-identity")|$(said_all "$OUT" "in the middle of a set-identity")" "1|0"
check "  the guard runs before the start and tries to put the history back; no more is promised" "$(said_all "$OUT" "deeploy-fd-guard.service runs before such a start:")|$(said_all "$OUT" "the guard tries to put it back.")|$(said_all "$OUT" "sees to it")|$(said_all "$OUT" "the guard puts it back")" "1|1|0|0"
check "    FireBAM's data elsewhere -> that archive" "$(said_all "$(node8; state_set fd_base /srv/fd; fd_print_swap_steps /k.json)" "and look in /srv/fd and /srv/fd-vh-archive-*: ")" "1"
check "  the record with the highest slot, and where to read how to choose it" "$(said_all "$OUT" "Pass a copy of the record with the highest slot; docs/KEY-MODEL.md says how to choose.")" "1"
check "  and not that this box's .bin is the newest" "$(said_all "$OUT" "history is this box's own vote_history-<staked-pubkey>.bin")" "0"
check "  and no more of the guard than it does: not that it moved the file, not that it always names the slots" "$(said_all "$OUT" "the guard may have moved")|$(said_all "$OUT" "Its line names the slots")" "0|0"
# The checks above read the file mode only and count the journal line over both modes: the old reminder in one mode,
# or two journal lines in one and none in the other, passed them (Astra RC2-DOCS-2, 14). So each mode on its own:
# the whole reminder, the journal command on exactly one line, and none of the old phrases. A journal line counts with
# any spaces or tabs around it: a second one with a space at its end passed a count of exact lines (RC2-DOCS-3, 14).
REMINDER="Any restart of FireBAM (a crash, a reboot) brings this box back on the sync identity, and it does not vote until you repeat step c. deeploy-fd-guard.service runs before such a start: Firedancer refuses to start while the sync identity's vote history is set aside, as it is after a key move, and the guard tries to put it back. Before you repeat step c, read journalctl -u deeploy-fd-guard.service and look in /mnt/ledger/firedancer and /mnt/ledger/firedancer-vh-archive-*: if FireBAM stopped while it was writing its vote history, which it does as it votes and not only in a set-identity, the newest record of the staked key's votes can be a .bin.swp there. Pass a copy of the record with the highest slot; docs/KEY-MODEL.md says how to choose."
reminder_of() {   # <what one mode printed> -> <the whole reminder: 1> <journal command lines> <old phrases found>
    echo "$(said_all "$1" "$REMINDER") $(grep -c -E '^[[:space:]]*journalctl -u deeploy-fd-guard\.service[[:space:]]*$' <<<"$1") $(sed -E 's/^ +//' <<<"$1" | tr '\n' ' ' | grep -o -F -e 'sees to it' -e 'the guard puts it back' -e 'in the middle of a set-identity' -e "history is this box's own vote_history-<staked-pubkey>.bin" -e 'the guard may have moved' -e 'Its line names the slots' | wc -l | tr -d ' ')"
}
check "Both file and offbox print the revised restart reminder and exactly one journal command each" \
      "file $(reminder_of "$OUT"); offbox $(reminder_of "$OFF")" "file 1 1 0; offbox 1 1 0"
mkdir -p "$PROC_ROOT/42"; printf '/opt/firebam/v1.0.0/bin/firedancer\0run\0--config\0/opt/firebam/v1.0.0/config.toml\0' >"$PROC_ROOT/42/cmdline"
UNIT=$'[Service]\nExecStart=/opt/firebam/v2.0.0/bin/firedancer run --config /opt/firebam/v2.0.0/config.toml\nRestart=always\n'
used() { swap | grep -oE '/opt/firebam/v[0-9.]+/(bin/firedancer|config.toml)' | sort -u | tr '\n' ' '; }
check "the unit has another build than phase 4 recorded -> the unit's" "$(used)" "/opt/firebam/v2.0.0/bin/firedancer /opt/firebam/v2.0.0/config.toml "
check "the process that runs is yet another -> the process's"          "$(RUNS=42; used)" "/opt/firebam/v1.0.0/bin/firedancer /opt/firebam/v1.0.0/config.toml "
resolv stub; box mlx5_core; UNIT=$(sed 's#/opt/firebam/v26\.11\.4/#/opt/firebam/v2.0.0/#g' "$SOLANA_SERVICE"); resolv plain
check "  the unit runs configure through nsenter -> its ExecStart's"   "$(grep -c '^ExecStartPre=+/usr/bin/nsenter ' <<<"$UNIT")|$(used)" "1|/opt/firebam/v2.0.0/bin/firedancer /opt/firebam/v2.0.0/config.toml "
UNIT=none
check "  control: neither -> what phase 4 recorded"                    "$(used)" "/opt/firebam/v26.11.4/bin/firedancer /opt/firebam/v26.11.4/config.toml "
unset UNIT
keymove() { node8; [[ -z "$1" ]] || state_set staked_key_mode "$1"; state_set staked_keypair /k.json; fd_print_key_move 2>&1; }
check "file mode: where the key goes, and the move with it"       "$(keymove file | grep -cE 'Place the staked keypair at:  /k.json|set-identity /k.json ')" "2"
check "offbox mode: no path of a key"                             "$(keymove offbox | grep -cE '/k.json|Place the staked keypair')|$(keymove offbox | grep -c 'set-identity - ')" "0|1"
# The reminder by the key mode phase 5 stored, as fd_print_key_move reads it: the swap above passes a key or none and
# stores no mode, and a reminder cut short in stored offbox mode passed every check of it (Astra RC2-DOCS-3, 14).
check "Each stored key mode prints the revised restart reminder and exactly one journal command" \
      "file $(reminder_of "$(keymove file)"); offbox $(reminder_of "$(keymove offbox)")" "file 1 1 0; offbox 1 1 0"

echo "== phase 8 as a whole =="
phase8() { node8; ( CLIENT=firebam; for f in fd_reboot_gate start_precheck_disk fd_start_service; do eval "$f() { echo $f; }"; done
    eval "fd_wait_catchup() { echo fd_wait_catchup; return $1; }; fd_verify_run() { echo fd_verify_run; return $2; }"
    fd_print_summary() { echo "summary $*"; }; start_run ) >"$WORK/out" 2>&1; printf '%s: %s' "$?" "$(tr '\n' ' ' <"$WORK/out")"; }
check "all well"                          "$(phase8 0 0)" "0: fd_reboot_gate start_precheck_disk fd_start_service fd_wait_catchup fd_verify_run summary 0 0 "
check "it does not catch up -> not done"  "$(phase8 1 0)" "1: fd_reboot_gate start_precheck_disk fd_start_service fd_wait_catchup fd_verify_run summary 1 0 "
check "the verification finds something -> done, and said" "$(phase8 0 1)" "0: fd_reboot_gate start_precheck_disk fd_start_service fd_wait_catchup fd_verify_run summary 0 1 "
check "the disk check looks where FireBAM's data is" "$(node8; state_set fd_accounts /a; state_set fd_snapshots /s; ( CLIENT=firebam; for f in fd_reboot_gate fd_start_service fd_wait_catchup fd_verify_run fd_print_summary; do eval "$f() { :; }"; done; start_precheck_disk() { echo "$ACCOUNTS_PATH $SNAPSHOTS_PATH"; }; start_run ))" "/a /s"
node8; state_set staked_keypair /k.json; ( fd_print_summary 1 0 ) >"$WORK/out" 2>&1; check "not caught up -> no key move is printed" "$?|$(said 'DO NOT move the staked key')|$(said 'set-identity')" "0|1|0"
( fd_print_summary 0 1 ) >"$WORK/out" 2>&1; check "caught up -> it is, with the verification's finding" "$(said 'set-identity /k.json')|$(said 'The verification found something')" "1|1"
check "  without DoubleZero nothing is said of it" "$(said 'dz-connect')" "0"
state_set dz_enabled true; ( fd_print_summary 0 0 ) >"$WORK/out" 2>&1; check "  with it: what comes after the move" "$(said 'dz-connect')" "1"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
