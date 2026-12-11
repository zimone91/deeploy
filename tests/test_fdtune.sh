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
first=$(line); BOOTED=""; grub
check "once more -> the same line"                               "$?|$([[ "$(line)" == "$first" ]] && echo same)" "0|same"
box ''; vendor GenuineIntel; grub
check "Intel: no amd_pstate"                                     "$(line)" "\"$WANT\""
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
mkconfig() { printf 'menuentry x {\n chainloader y\n}\n' >"$WORK/grub.cfg"; }; box 'quiet'
refused "a grub.cfg that boots no Linux"                         'no entry that boots Linux'

echo "== the rest =="
mkconfig() { printf '\tlinux\t/vmlinuz %s\n' "$(line | tr -d '"')" >"$WORK/grub.cfg"; }
box 'quiet'; sed -i.bak 's/^GRUB_DEFAULT=0$/GRUB_DEFAULT=saved/' "$GRUB_FILE"; grub
check "GRUB_DEFAULT is not 0 -> a warning, and it goes on"       "$?|$(said 'GRUB_DEFAULT=saved')|$(armed)" "0|1|1/1-23,25-47"
box 'quiet'; before=$(cat "$GRUB_FILE"); ( DRY_RUN=1; grub )
check "a dry run writes nothing"                                 "$([[ "$(cat "$GRUB_FILE")" == "$before" ]] && echo same)|$(armed)" "same|-/-"
check "the Agave path's own keys are as they were"               "${TUNING_MANAGED_GRUB_KEYS[*]}" "amd_pstate nvme_core.default_ps_max_latency_us isolcpus nohz_full rcu_nocbs irqaffinity"
check "  and it leaves the operator's huge pages and panic alone" "$(_grub_strip_managed 'quiet hugepagesz=1G hugepages=4 panic=5 isolcpus=1')" "quiet hugepagesz=1G hugepages=4 panic=5"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
