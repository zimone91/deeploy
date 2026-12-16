#!/usr/bin/env bash
# Self-contained tests for lib/fdtune.sh (CLIENT=firebam: the kernel and the
# CPUs): no root. GRUB is a stand-in that makes grub.cfg the way grub-mkconfig does.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never
unset CLIENT

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
require_root() { :; }
said() { grep -c -- "$1" "$WORK/out"; }
CMDS="$WORK/cmds"
# run: a command is recorded, not run; update-grub makes grub.cfg from GRUB_FILE and the drop-ins, as grub-mkconfig does
run() { printf '%s\n' "$*" >>"$CMDS"; if [[ "$1" == update-grub ]]; then mkconfig; fi; return 0; }
mkconfig() {
    local GRUB_CMDLINE_LINUX="" GRUB_CMDLINE_LINUX_DEFAULT="" GRUB_DEFAULT=0 f
    # shellcheck disable=SC1090
    source "$GRUB_FILE"
    # shellcheck disable=SC1090
    for f in "$GRUB_D_DIR"/*.cfg; do if [[ -e "$f" ]]; then source "$f"; fi; done
    { printf 'set default="%s"\n' "$GRUB_DEFAULT"
      printf "menuentry 'Ubuntu' {\n\tlinux\t/vmlinuz-6.8.0-155-generic root=UUID=x ro %s %s \$vt_handoff\n}\n" "$GRUB_CMDLINE_LINUX" "$GRUB_CMDLINE_LINUX_DEFAULT"
      printf "menuentry 'Ubuntu (recovery mode)' {\n\tlinux\t/vmlinuz-6.8.0-155-generic root=UUID=x ro recovery nomodeset %s\n}\n" "$GRUB_CMDLINE_LINUX"; } >"$WORK/grub.cfg"
}
GRUB_FILE="$WORK/grub"; GRUB_D_DIR="$WORK/grub.d"; GRUB_CFG_CANDIDATES=("$WORK/grub.cfg")
CPU_SYSFS_ROOT="$WORK/cpu"; PROC_CPUINFO="$WORK/cpuinfo"
topo() {                                          # <cores> <far|near|none>: the siblings n and n+cores, or 2n and 2n+1, or no SMT
    local c n=$1 sib k=2; [[ "$2" == none ]] && k=1
    rm -rf "$CPU_SYSFS_ROOT"; mkdir -p "$CPU_SYSFS_ROOT"; printf '0-%d\n' $((n * k - 1)) >"$CPU_SYSFS_ROOT/online"
    for ((c = 0; c < n * k; c++)); do
        mkdir -p "$CPU_SYSFS_ROOT/cpu$c/topology"
        case "$2" in far) sib="$((c % n)),$((c % n + n))" ;; near) sib="$((c / 2 * 2))-$((c / 2 * 2 + 1))" ;; none) sib=$c ;; esac
        printf '%s\n' "$sib" >"$CPU_SYSFS_ROOT/cpu$c/topology/thread_siblings_list"
    done
}
vendor() { printf 'processor\t: 0\nvendor_id\t: %s\n' "$1" >"$PROC_CPUINFO"; }
BOOTED=""; _install_read_cmdline() { printf 'BOOT_IMAGE=/vmlinuz root=UUID=x ro %s\n' "$BOOTED"; }
grub-editenv() { echo "grub-editenv $*"; }; ENV_READ=$(_fd_grub_env)
ENV=""; _fd_grub_env() { printf '%s\n' "$ENV"; }
# box <GRUB_CMDLINE_LINUX_DEFAULT> [a further line of the grub file]: a fresh box before this step of phase 6
box() {
    rm -rf "${DEEPLOY_STATE_DIR:?}/state.d" "$GRUB_D_DIR" "$WORK/grub.cfg"; mkdir -p "$DEEPLOY_STATE_DIR/state.d" "$GRUB_D_DIR"; : >"$CMDS"; ENV="" BOOTED=""
    printf 'GRUB_DEFAULT=0\nGRUB_TIMEOUT=5\nGRUB_CMDLINE_LINUX_DEFAULT="%s"\nGRUB_CMDLINE_LINUX="console=ttyS0 token=SECRET"\n' "$1" >"$GRUB_FILE"
    if [[ -n "${2:-}" ]]; then printf '%s\n' "$2" >>"$GRUB_FILE"; fi
    state_set fd_hugepages 156; state_set fd_tile_cpus 1-23,25-41,47
    topo 24 far; vendor AuthenticAMD
}
grub() { ( fd_grub ) >"$WORK/out" 2>&1; }
line() { sed -n 's/^GRUB_CMDLINE_LINUX_DEFAULT=//p' "$GRUB_FILE"; }
armed() { printf '%s/%s' "$(state_get reboot_required -)" "$(state_get isolated_set -)"; }
WANT='isolcpus=domain,managed_irq,1-23,25-47 nohz_full=1-23,25-47 rcu_nocbs=1-23,25-47 irqaffinity=0,24 hugepagesz=1G hugepages=156 panic=30 nvme_core.default_ps_max_latency_us=0'

echo "== which CPUs =="
cpus() { topo "$@"; local hk; hk=$(_fd_hk_cpus); printf '%s for the rest, %s for the tiles' "$hk" "$(_fd_iso_cpus "$hk")"; }
check "24 cores, siblings n and n+24"   "$(cpus 24 far)"  "0,24 for the rest, 1-23,25-47 for the tiles"
check "24 cores, siblings side by side" "$(cpus 24 near)" "0-1 for the rest, 2-47 for the tiles"
check "32 cores without SMT"            "$(cpus 32 none)" "0 for the rest, 1-31 for the tiles"
topo 24 far; printf '0-9,11-47\n' >"$CPU_SYSFS_ROOT/online"
check "a CPU that is offline is in neither" "$(_fd_iso_cpus 0,24)" "1-9,11-23,25-47"

echo "== the kernel command line =="
box 'quiet splash'; grub
check "AMD: what was on the line stays, the parameters after it" "$?|$(line)" "0|\"quiet splash $WANT amd_pstate=passive\""
check "  GRUB_CMDLINE_LINUX, the provider's, is as it was"       "$(sed -n 's/^GRUB_CMDLINE_LINUX=//p' "$GRUB_FILE")" '"console=ttyS0 token=SECRET"'
check "  a reboot is armed, the isolation is recorded"           "$(armed)|$(state_get fd_iso -)|$(state_get fd_hk -)|$(state_get irqaffinity -)" "1/1-23,25-47|1-23,25-47|0,24|0,24"
check "  update-grub ran, nothing else"                          "$(tr '\n' ';' <"$CMDS")" "update-grub;"
check "  the line itself is not printed"                         "$(said 'SECRET')|$(said 'quiet splash')" "0|0"
check "  GRUB_DEFAULT=0 is no reason to warn"                    "$(said 'GRUB_DEFAULT')" "0"
check "  how much of the line stays is said"                     "$(said '2 parameter(s) that were on the line stay')" "1"
check "  GRUB's own environment is asked for"                    "$ENV_READ" "grub-editenv list"
first=$(line); BOOTED=""; grub
check "once more -> the same line"                               "$?|$([[ "$(line)" == "$first" ]] && echo same)" "0|same"
box ''; vendor GenuineIntel; grub
check "Intel: no amd_pstate"                                     "$(line)" "\"$WANT\""
check "  nothing was on the line, and nothing is said of it"     "$(said 'on the line')" "0"
box 'quiet isolcpus=1-3 hugepages=8 hugepagesz=2M panic=0 amd_pstate=active nohz_full=1-3 default_hugepagesz=2M'; vendor GenuineIntel; grub
check "what an earlier run or the provider set of these is gone, the rest stays" "$(line)" "\"quiet default_hugepagesz=2M $WANT\""
box 'quiet'; state_set fd_hugepages 153; topo 24 near; state_set fd_tile_cpus 2-47; vendor GenuineIntel; grub
check "other CPUs and pages -> other parameters"                 "$?|$(line)" '0|"quiet isolcpus=domain,managed_irq,2-47 nohz_full=2-47 rcu_nocbs=2-47 irqaffinity=0-1 hugepagesz=1G hugepages=153 panic=30 nvme_core.default_ps_max_latency_us=0"'
box 'quiet'; state_set reboot_done x; state_set reboot_pending x; grub
check "an earlier reboot does not count for the new line"        "$(state_get reboot_done -)|$(state_get reboot_pending -)|$(armed)" "-|-|1/1-23,25-47"
box 'quiet'; BOOTED="quiet $WANT amd_pstate=passive"; state_set reboot_done x; grub
check "the running kernel has it all -> no reboot is armed"      "$?|$(state_get reboot_required -)|$(state_get reboot_done -)|$(said 'no reboot is needed')" "0|-|x|1"
box 'quiet'; BOOTED="quiet ${WANT/hugepages=156/hugepages=15} amd_pstate=passive"; grub
check "the running kernel has one of them otherwise -> armed"    "$(armed)" "1/1-23,25-47"

echo "== refused, and no reboot is armed =="
refused() { check "$1" "$(grub; printf '%s' "$?")|$(said "$2")|$(armed)" "1|1|-/-"; }
box 'quiet'; printf 'GRUB_CMDLINE_LINUX_DEFAULT="console=tty1"\n' >"$GRUB_D_DIR/50-cloud.cfg"
refused "a drop-in replaces the line: the parameters are missing, the drop-in is named" 'does not carry what DeePloy wrote: isolcpus.*50-cloud.cfg'
check "  and the line is not printed"                            "$(said 'SECRET')" "0"
box 'quiet'; printf 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT console=tty1"\n' >"$GRUB_D_DIR/50-cloud.cfg"; grub
check "control: a drop-in that adds to the line -> goes on"      "$?|$(armed)" "0|1/1-23,25-47"
box 'quiet' 'GRUB_CMDLINE_LINUX="isolcpus=2-5"'
refused "a second isolcpus= in GRUB_CMDLINE_LINUX"               'carries these twice: isolcpus'
box 'quiet' 'GRUB_CMDLINE_LINUX="hugepages=64"'
refused "a second hugepages= in GRUB_CMDLINE_LINUX"              'carries these twice: hugepages'
box 'quiet'; printf 'menuentry x {\n\tlinux\t/vmlinuz hugepages=156 quiet hugepages=64\n}\n' >"$WORK/grub.cfg"; ( _fd_grub_read_back hugepages=156 ) >"$WORK/out" 2>&1
check "  the second one at the very end of the entry"            "$?|$(said 'carries these twice: hugepages')" "1|1"
box 'quiet'; ENV='next_entry=1>2'
refused "an entry for the next boot only"                        'next_entry'
check "  nothing was written"                                    "$(line)|$(cat "$CMDS")" '"quiet"|'
box 'quiet'; ENV='saved_entry=0'; grub
check "control: another grubenv variable -> goes on"             "$?" "0"
box 'quiet'; state_set fd_tile_cpus 0-23; refused "a tile on CPU 0"  'run a tile on CPU 0'
box 'quiet'; state_set fd_tile_cpus 1-23,25-40,24; refused "a tile on CPU 24" 'run a tile on CPU 24'
box 'quiet'; state_clear fd_hugepages; refused "no page count"     'is not recorded'
box 'quiet'; rm -rf "$CPU_SYSFS_ROOT"; refused "no CPUs to read"     'could not read the CPUs'
box 'quiet'; mkconfig() { :; }; refused "no grub.cfg"                 'no grub.cfg was found'
check "  and that ends it"                                       "$(said 'no entry that boots Linux')" "0"
mkconfig() { printf 'menuentry x {\n chainloader y\n}\n' >"$WORK/grub.cfg"; }; box 'quiet'
refused "a grub.cfg that boots no Linux"                         'no entry that boots Linux'
check "  and that ends it"                                       "$(said 'does not carry')" "0"

echo "== the rest =="
mkconfig() { printf '\tlinux\t/vmlinuz %s\n' "$(line | tr -d '"')" >"$WORK/grub.cfg"; }
box 'quiet'; sed -i.bak 's/^GRUB_DEFAULT=0$/GRUB_DEFAULT=saved/' "$GRUB_FILE"; grub
check "GRUB_DEFAULT is not 0 -> a warning, and it goes on"       "$?|$(said 'GRUB_DEFAULT=saved')|$(armed)" "0|1|1/1-23,25-47"
box 'quiet' 'GRUB_DEFAULT=0'; sed -i.bak '1s/.*/GRUB_DEFAULT=saved/' "$GRUB_FILE"; grub
check "  the last one in the file is the one that counts"        "$?|$(said 'GRUB_DEFAULT')" "0|0"
box 'quiet'; before=$(cat "$GRUB_FILE"); ( DRY_RUN=1; grub )
check "a dry run writes nothing"                                 "$([[ "$(cat "$GRUB_FILE")" == "$before" ]] && echo same)|$(armed)" "same|-/-"
box 'quiet'; state_clear fd_hugepages; ( DRY_RUN=1; TMPDIR="$WORK" _state_shadow_init; grub; state_get fd_hk - >"$WORK/hk" )
check "  before FireBAM is built: planned, all but how many pages" "$(cat "$CMDS")|$(said 'as many as FireBAM asks for')|$(said FAIL)|$(line)|$(cat "$WORK/hk")" 'update-grub|1|0|"quiet"|0,24'
box 'quiet'; state_set fd_hugepages many; ( DRY_RUN=1; grub ); check "  a number that is none is refused in a dry run too" "$?|$(cat "$CMDS")" "1|"
check "the Agave path's own keys are as they were"               "${TUNING_MANAGED_GRUB_KEYS[*]}" "amd_pstate nvme_core.default_ps_max_latency_us isolcpus nohz_full rcu_nocbs irqaffinity"
check "  and it leaves the operator's huge pages and panic alone" "$(_grub_strip_managed 'quiet hugepagesz=1G hugepages=4 panic=5 isolcpus=1')" "quiet hugepagesz=1G hugepages=4 panic=5"

echo "== phase 2 of a FireBAM box =="
steps2() { ( for f in fd_sysctl fd_governor fd_hk_unit tuning_grub tuning_sysctl tuning_perf tuning_limits; do eval "$f() { echo $f; }"; done; CLIENT=firebam; rm -f "$DEEPLOY_STATE_DIR/state.d/client"; info() { :; }; tuning_run ) 2>&1 | tr '\n' ' '; }
check "its own steps, none of the Agave path's, no GRUB" "$(steps2)" "fd_sysctl fd_governor fd_hk_unit "
apply_sysctl_file() { echo "sysctl $1" >>"$CMDS"; }
FD_SYSCTL_FILE="$WORK/90-firebam.conf"; : >"$CMDS"; ( fd_sysctl ) >"$WORK/out" 2>&1
check "sysctl: these four keys, applied" "$?|$(deeploy_path_mode "$FD_SYSCTL_FILE")|$(grep -vE '^(#|$)' "$FD_SYSCTL_FILE" | tr '\n' ';')|$(cat "$CMDS")" "0|644|net.core.rmem_max = 8388608;net.ipv4.tcp_rmem = 4096 131072 33554432;vm.min_free_kbytes = 262144;vm.compaction_proactiveness = 0;|sysctl $FD_SYSCTL_FILE"

CPUFREQ_DEFAULT_FILE="$WORK/cpufrequtils"; printf 'ENABLE="true"\nGOVERNOR="ondemand"\n' >"$CPUFREQ_DEFAULT_FILE"; topo 24 far
( fd_governor ) >"$WORK/out" 2>&1
check "no cpufreq driver -> one line, no failure"  "$?|$(said 'no cpufreq driver')|$(said WARN)" "0|1|0"
check "  the file of the boot script names performance, once, and keeps the rest" "$(tr '\n' ';' <"$CPUFREQ_DEFAULT_FILE")" 'ENABLE="true";GOVERNOR="performance";'
for c in 0 1 2; do mkdir -p "$CPU_SYSFS_ROOT/cpu$c/cpufreq"; echo ondemand >"$CPU_SYSFS_ROOT/cpu$c/cpufreq/scaling_governor"; done
( fd_governor ) >"$WORK/out" 2>&1
check "a driver -> every CPU on performance now"   "$?|$(cat "$CPU_SYSFS_ROOT"/cpu*/cpufreq/scaling_governor | sort | uniq -c | tr -s ' ')|$(said 'performance on 3 CPUs')" "0| 3 performance|1"
rm "$CPU_SYSFS_ROOT/cpu1/cpufreq/scaling_governor"; mkdir "$CPU_SYSFS_ROOT/cpu1/cpufreq/scaling_governor"; ( fd_governor ) >"$WORK/out" 2>&1
check "one does not take it -> a warning"          "$?|$(said '1 of 3 CPUs')" "0|1"
topo 24 far; mkdir -p "$CPU_SYSFS_ROOT/cpu0/cpufreq"; echo ondemand >"$CPU_SYSFS_ROOT/cpu0/cpufreq/scaling_governor"; ( DRY_RUN=1; fd_governor ) >"$WORK/out" 2>&1
check "a dry run leaves it"                        "$(cat "$CPU_SYSFS_ROOT/cpu0/cpufreq/scaling_governor")" "ondemand"

FD_HK_SCRIPT="$WORK/sbin/deeploy-fd-hk.sh"; FD_HK_UNIT="$WORK/deeploy-fd-hk.service"; topo 24 far; : >"$CMDS"
( fd_hk_unit ) >"$WORK/out" 2>&1
check "housekeeping: the script and the unit"      "$?|$(cmp "$ROOT/share/deeploy-fd-hk.sh" "$FD_HK_SCRIPT" && deeploy_path_mode "$FD_HK_SCRIPT")|$(deeploy_path_mode "$FD_HK_UNIT")|$(tr '\n' ';' <"$CMDS")" "0|755|644|systemctl daemon-reload;systemctl enable deeploy-fd-hk.service;"
check "  it runs for CPUs 0,24, before solana.service and without it: the whole of the unit" "$(cat "$FD_HK_UNIT")" "[Unit]
Description=Housekeeping CPUs of a FireBAM box: no slow idle state, kswapd and kcompactd on them (DeePloy)
After=systemd-modules-load.service
Before=solana.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$FD_HK_SCRIPT 0,24

[Install]
WantedBy=multi-user.target"
topo 32 none; ( fd_hk_unit ) >"$WORK/out" 2>&1
check "  a box without SMT: CPU 0"                 "$(grep -c "^ExecStart=$FD_HK_SCRIPT 0\$" "$FD_HK_UNIT")" "1"
rm -f "$FD_HK_SCRIPT"; ( FD_SHARE="$WORK/empty"; fd_hk_unit ) >"$WORK/out" 2>&1
check "  the script is missing from the checkout -> refused, no empty script on the box" "$?|$(ls "$FD_HK_SCRIPT" 2>/dev/null)|$(said 'share/deeploy-fd-hk.sh is missing')" "1||1"

echo "== the housekeeping script =="
HK="$ROOT/share/deeploy-fd-hk.sh"; mkdir -p "$WORK/bin"
# Stand-ins: pgrep names the threads of the case; taskset writes the list into the thread's status, unless it is told not to.
cat >"$WORK/bin/pgrep" <<'STUB'
#!/usr/bin/env bash
[[ "$*" == '-x kswapd[0-9]+|kcompactd[0-9]+' ]] || exit 2
for p in $THREADS; do echo "$p"; done
STUB
cat >"$WORK/bin/taskset" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == -pc && "$3" != "$STUCK" ]] || exit 1
printf 'Name:\tx\nCpus_allowed_list:\t%s\n' "$2" >"$DEEPLOY_PROC/$3/status"
STUB
chmod 755 "$WORK/bin/pgrep" "$WORK/bin/taskset"
idle() { local d="$WORK/cpu/cpu$1/cpuidle/state$2"; mkdir -p "$d"; echo "$3" >"$d/name"; echo "$4" >"$d/latency"; echo 0 >"$d/disable"; }
# hk_box [<state>:<us>]...: the idle states of CPUs 0, 1 and 24, by the kernel's tables; none named: those of Ice Lake, and one more
hk_box() { rm -rf "$WORK/cpu" "$WORK/proc"; mkdir -p "$WORK/cpu"; local c p x n; (( $# )) || set -- POLL:0 C1E:4 C6:170 C6P:210
    for c in 0 1 24; do n=0; for x in "$@"; do idle $c $n "${x%:*}" "${x#*:}"; n=$((n + 1)); done; done
    for p in 101 102; do mkdir -p "$WORK/proc/$p"; printf 'Name:\tx\nCpus_allowed_list:\t0-47\n' >"$WORK/proc/$p/status"; echo "kswapd0" >"$WORK/proc/$p/comm"; done; }
hk() { PATH="$WORK/bin:$PATH" THREADS="101 102" STUCK="${STUCK:-}" DEEPLOY_SYS_CPU="$WORK/cpu" DEEPLOY_PROC="$WORK/proc" bash "$HK" "$@" >"$WORK/out" 2>&1; }
off() { grep -lx 1 "$WORK"/cpu/cpu*/cpuidle/state*/disable 2>/dev/null | sed -E 's#.*/cpu([0-9]+)/cpuidle/state([0-9]+)/.*#\1:\2#' | tr '\n' ' '; }
lists() { awk '/Cpus_allowed_list/ {print $2}' "$WORK"/proc/*/status | tr '\n' ' '; }
hk_box; hk 0,24
check "C6 and C6P off on CPUs 0 and 24 only, both threads moved" "$?|$(off)|$(lists)|$(cat "$WORK/out")" "0|0:2 0:3 24:2 24:3 |0,24 0,24 |deeploy-fd-hk: CPUs 0,24: 4 slow idle state(s) off (C6 C6P), 2 kernel thread(s) moved here"
hk 0,24; check "once more -> the same"                  "$?|$(off)" "0|0:2 0:3 24:2 24:3 "
hk_box; hk 0-1; check "another list of CPUs"            "$?|$(off)|$(lists)" "0|0:2 0:3 1:2 1:3 |0-1 0-1 "
hk_box; rm -rf "$WORK"/cpu/cpu*/cpuidle; hk 0,24; check "a kernel without cpuidle -> no error" "$?|$(lists)|$(grep -c ': 0 slow idle state(s) off, 2 kernel' "$WORK/out")" "0|0,24 0,24 |1"
hk_states() { hk_box "$@"; hk 0,24; printf '%s|%s|%s' "$?" "$(off)" "$(sed -n 's/.* state(s) off \(([^)]*)\).*/\1/p' "$WORK/out")"; }
check "AMD: the kernel calls it C2 -> off, C1 stays"    "$(hk_states POLL:0 C1:1 C2:100)" "0|0:2 24:2 |(C2)"
check "an Intel CPU the kernel has no table for -> C2_ACPI off" "$(hk_states POLL:0 C1_ACPI:1 C2_ACPI:120)" "0|0:2 24:2 |(C2_ACPI)"
check "Haswell: C1E takes 10 us and stays, C3 takes 33 and is off" "$(hk_states POLL:0 C1:2 C1E:10 C3:33 C6:133)" "0|0:3 0:4 24:3 24:4 |(C3 C6)"
check "11 us -> off"                                    "$(hk_states POLL:0 C1E:11)" "0|0:1 24:1 |(C1E)"
check "by the time, whatever the name: a quick C6 stays" "$(hk_states POLL:0 C6:2)" "0||"
hk_box; rm "$WORK/cpu/cpu0/cpuidle/state2/latency"; hk 0,24
check "how long one takes is not there -> named, exit 1, the rest done" "$?|$(off)|$(grep -c 'CPU 0: how long C6 takes to leave could not be read' "$WORK/out")" "1|0:3 24:2 24:3 |1"
hk_box; STUCK=102 hk 0,24; check "a thread that does not move -> named, exit 1" "$?|$(lists)|$(grep -c 'kswapd0 is on CPUs 0-47' "$WORK/out")" "1|0,24 0-47 |1"
hk_box; rm "$WORK/cpu/cpu24/cpuidle/state2/disable"; mkdir "$WORK/cpu/cpu24/cpuidle/state2/disable"; hk 0,24
check "a state that stays on -> named, exit 1, the rest done" "$?|$(off)|$(grep -c 'CPU 24: C6 (170 us) is still on' "$WORK/out")" "1|0:2 0:3 24:3 |1"
for a in '' 'x' '0;reboot' '0,'; do hk_box; hk "$a"; check "'$a' is not a list of CPUs -> nothing done" "$?|$(off)|$(lists)" "$([[ -z "$a" ]] && echo 1 || echo 2)||0-47 0-47 "; done

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
