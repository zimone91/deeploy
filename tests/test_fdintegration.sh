#!/usr/bin/env bash
# ============================================================================
# DeePloy — CLIENT=firebam from phase 0 to 8: the seams between the phases.
# The pair of test_integration.sh. A simulated box (24 cores with SMT, 377 GiB, two
# NVMe, one of the three cards FireBAM has run on), every path of it in a sandbox and
# every command that changes a box mocked, goes through
#   1. 'install --dry-run', untouched, as the operator runs it
#   2. the install, up to its reboot
#   3. a reboot that brought nothing, and one that brought it all: the resume
#   4. 'verify' after the key move
# under main's own shell flags: a command that fails ends the run, as it does on a box.
#
# Mocks shadow real commands and are invoked indirectly.
# shellcheck disable=SC2329,SC2034,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

# A process for each card: DeePloy's paths are set once, as it is sourced.
if (( $# == 0 )); then
    p=0 f=0
    for card in mlx5_core ice bnxt_en; do
        out=$(bash "${BASH_SOURCE[0]}" "$card" 2>&1)
        result=$(sed -n 's/^RESULT: \([0-9]*\) passed, \([0-9]*\) failed$/\1 \2/p' <<<"$out")
        grep -v '^RESULT' <<<"$out"
        [[ -n "$result" ]] || { printf '  FAIL %s: it died\n' "$card"; result="0 1"; }
        p=$((p + ${result% *})) f=$((f + ${result#* }))
    done
    printf 'RESULT: %d passed, %d failed\n' "$p" "$f"
    [[ "$f" -eq 0 ]]; exit
fi
CARD=$1

# --- the sandbox -------------------------------------------------------------
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
E="$WORK/etc"
unset JITO_TAG FIREBAM_TAG FD_TELEMETRY MEV_MODE BAM_URL BLOCK_ENGINE_URL SHRED_RECEIVER_ADDRESS COMMISSION_BPS GOSSIP_PORT RPC_PORT
export CLIENT=firebam SSH_PORT=2222 DZ_ENABLED=false VOTE_ACCOUNT_PUBKEY=Vote111111111111111111111111111111111111111 ASSUME_YES=1 NONINTERACTIVE=1
export DEEPLOY_COLOR=never DEEPLOY_CMD=deeploy.sh DEEPLOY_DEFAULT_CONF="$WORK/absent.conf" DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export GRUB_FILE="$E/default/grub" GRUB_D_DIR="$E/default/grub.d" CPUFREQ_DEFAULT_FILE="$E/default/cpufrequtils" FSTAB_FILE="$E/fstab" OS_RELEASE_FILE="$E/os-release" SSHD_CONFIG="$E/ssh/sshd_config"
export NEEDRESTART_DIR="$E/needrestart" FAIL2BAN_JAIL_DROPIN="$E/fail2ban/jail.d/deeploy-sshd.local" LOGROTATE_FILE="$E/logrotate.d/solana" CHRONY_CONF="$E/chrony/chrony.conf" CHRONY_SOURCES="$E/chrony/sources.d/deeploy.sources"
export XFS_SYSCTL_FILE="$E/sysctl.d/22-agave-xfs.conf" XFS_MODLOAD_FILE="$E/modules-load.d/deeploy-xfs.conf" FD_SYSCTL_FILE="$E/sysctl.d/90-deeploy-firebam.conf" FD_CORE_SYSCTL="$E/sysctl.d/91-deeploy-no-core-dumps.conf"
export FD_APT_FILE="$E/apt/99deeploy-firebam" FD_IRDMA_CONF="$E/modprobe.d/91-deeploy-no-irdma.conf" FD_UNIT_DIR="$E/systemd/system" SOLANA_SERVICE="$E/systemd/system/solana.service" RESUME_SERVICE_FILE="$E/systemd/system/deeploy-resume.service"
export FD_ROOT="$WORK/opt/firebam" FD_SBIN="$WORK/usr/local/sbin" SOLANA_BIN="$WORK/bin" SOLANA_LINK="$WORK/root/solana" SWAPFILE="$WORK/swapfile" LEDGER_MOUNT="$WORK/mnt/ledger" ACCOUNTS_MOUNT="$WORK/mnt/accounts" DATA_MOUNT="$WORK/mnt/data"
export PROC_ROOT="$WORK/proc" PROC_CPUINFO="$WORK/proc/cpuinfo" PROC_MEMINFO="$WORK/proc/meminfo" PROC_MDSTAT="$WORK/proc/mdstat" HUGEPAGES_1G="$WORK/sys/nr_hugepages" FD_CGROUP="$WORK/sys/cgroup"
export CPU_SYSFS_ROOT="$WORK/sys/cpu" NODE_SYSFS_ROOT="$WORK/sys/node" NET_SYSFS_ROOT="$WORK/sys/net" AUX_SYSFS_ROOT="$WORK/sys/aux" MODULE_SYSFS_ROOT="$WORK/sys/module"
export HOST_RESOLV_CONF="$E/resolv.conf"
# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }

# --- the box -----------------------------------------------------------------
mkdir -p "$E"/{default,ssh,needrestart,chrony,systemd/system} "$WORK"/{proc,bin,root,opt,usr/local/sbin} "$CPU_SYSFS_ROOT" "$NODE_SYSFS_ROOT/node0" "$NET_SYSFS_ROOT/enp1s0"/{device,statistics} "$AUX_SYSFS_ROOT" "$MODULE_SYSFS_ROOT" "$WORK/sys/drivers/$CARD"
ln -s "$WORK/sys/drivers/$CARD" "$NET_SYSFS_ROOT/enp1s0/device/driver"
for c in rx_dropped rx_missed_errors rx_fifo_errors rx_packets; do echo 5 >"$NET_SYSFS_ROOT/enp1s0/statistics/$c"; done
echo 0-47 >"$CPU_SYSFS_ROOT/online"; echo 0 >"$HUGEPAGES_1G"; : >"$PROC_MDSTAT"
for ((c = 0; c < 48; c++)); do mkdir -p "$CPU_SYSFS_ROOT/cpu$c/topology"; echo "$((c % 24)),$((c % 24 + 24))" >"$CPU_SYSFS_ROOT/cpu$c/topology/thread_siblings_list"; done
printf 'processor\t: 0\nvendor_id\t: AuthenticAMD\ncpu family\t: 25\nmodel\t\t: 17\nmodel name\t: a CPU\nflags\t\t: fpu %s\n' "$FD_ISA_ZEN4" >"$PROC_CPUINFO"
printf 'MemTotal:       395264000 kB\n' >"$PROC_MEMINFO"
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE_FILE"
printf '#Port 22\nPermitRootLogin yes\n' >"$SSHD_CONFIG"
printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet console=tty0"\n' >"$GRUB_FILE"
printf 'nameserver 127.0.0.53\noptions edns0 trust-ad\nsearch .\n' >"$HOST_RESOLV_CONF"   # systemd-resolved's stub, as on Ubuntu 24.04
printf 'sourcedir /etc/chrony/sources.d\n' >"$CHRONY_CONF"; : >"$FSTAB_FILE"
BOOTED="quiet console=tty0" ISOLATED="" RINGS="1024 1024" GRO=on
case "$CARD" in ice) MAXIMA="8160 8160" ;; bnxt_en) MAXIMA="2047 2047" ;; *) MAXIMA="8192 8192" ;; esac

# --- what the box answers ----------------------------------------------------
require_root() { :; }
require_yes()  { return 0; }                      # the typed 'yes' to the erasing of the disks
deeploy_root_surface_unsafe_reason() { return 0; }; deeploy_not_executable_reason() { return 0; }
uname()       { case "${1:-}" in -r) echo 6.8.0-155-generic ;; -n) echo thisbox ;; *) echo x86_64 ;; esac; }
ip()          { case "$*" in *"route show default"*) echo "default via 100.1.2.1 dev enp1s0" ;; *"addr show dev enp1s0"*) echo "2: enp1s0    inet 100.1.2.3/24 scope global enp1s0" ;; *"link show doublezero"*) return 1 ;; *) echo "enp1s0 UP" ;; esac; }
ethtool()     { case "$1" in
        -g) printf 'Pre-set maximums:\nRX:\t%s\nTX:\t%s\nCurrent hardware settings:\nRX:\t%s\nTX:\t%s\n' "${MAXIMA% *}" "${MAXIMA#* }" "${RINGS% *}" "${RINGS#* }" ;;
        -k) printf 'generic-receive-offload: %s\nrx-gro-hw: %s\nlarge-receive-offload: off\n' "$GRO" "$GRO" ;;
        -i) printf 'driver: %s\nfirmware-version: 1.2\n' "$CARD" ;;
        *) echo "ethtool $*" >>"$CALLS" ;; esac; }
journalctl()  { echo "ice device: The DDP package was successfully loaded"; }
dmesg()       { :; }; systemd-analyze() { :; }; grub-editenv() { echo "saved_entry=0"; }; sshd() { return 1; }; mountpoint() { return 1; }
timedatectl() { echo yes; }
ss()          { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:*\n'; }
df()          { printf 'FS 1G Used Avail Use Mounted\n/dev/x 1800G 10G 1790G 1%% /m\n'; }
ping()        { case "${!#}" in *frankfurt*) printf '%s\n' "0% packet loss" "rtt min/avg/max/mdev = 7/8.0/9/0.3 ms" ;; *) echo "100% packet loss"; return 1 ;; esac; }
blkid()       { echo "UUID-${!#}" | sed 's|/dev/||'; }
lsblk()       { case "$*" in
        *"NAME,SIZE,TYPE,ROTA,MODEL"*) printf '%s\n' "nvme0n1 1920383410176 disk 0 SAMSUNG" "nvme1n1 1920383410176 disk 0 SAMSUNG" "sda 256060514304 disk 0 BOOT" ;;
        *"-b -o SIZE"*) echo 1920383410176 ;; *"-o MODEL"*) echo SAMSUNG ;; *"-nr -o MOUNTPOINT"*) case "${!#}" in */sda) echo / ;; *) echo "" ;; esac ;; *) echo "" ;; esac; }
findmnt()     { case "$*" in                      # the data disks are mounted by phase 3's 'mount -a', from fstab; / always is
        *"$ACCOUNTS_MOUNT"|*"$LEDGER_MOUNT") grep -q '^mount -a' "$CALLS" || return 1
            case "$*" in *SOURCE*) awk -v m="${!#}" '$2 == m {sub(/^UUID=UUID-/, "/dev/", $1); print $1}' "$FSTAB_FILE" ;; *) echo "${!#}" ;; esac ;;
        *SOURCE*) echo /dev/sda2 ;; *) echo / ;; esac; }
curl()        { case "$*" in
        *getGenesisHash*) printf '{"result":"5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d"}' ;;
        *getSlot*)        printf '{"jsonrpc":"2.0","result":480000000,"id":1}' ;;
        *getIdentity*)    printf '{"jsonrpc":"2.0","result":{"identity":"%s"},"id":1}' "$IDENTITY" ;;
        *http_code*)      echo "curl $*" >>"$CALLS"; printf 200 ;;
        *7999/metrics*)   printf 'accdb_account_used{k="a"} 1239208970\naccdb_account_capacity{k="a"} 1600000000\nbam_is_keepalive_rtt_valid{k="a"} 1\nbam_keepalive_rtt_smoothed_nanos{k="a"} 8123456\n' ;; esac; }
id()          { if [[ "$*" == "-u firedancer" ]]; then if [[ -e "$WORK/user" ]]; then echo 990; fi; else command id "$@"; fi; }
sleep()       { :; }
date()        { if [[ "$*" == +%s ]]; then echo 30 >>"$WORK/clock"; awk '{s += $1} END {print 1000000 + s}' "$WORK/clock"; else command date "$@"; fi; }   # each look is 30 s later
_install_read_cmdline()  { printf 'BOOT_IMAGE=/vmlinuz %s\n' "$BOOTED"; }
_install_read_isolated() { printf '%s\n' "$ISOLATED"; }
_vf_isolated()   { printf '%s\n' "$ISOLATED"; }
_vf_sysctl()     { sed -n "s/^$1 = //p" "$FD_SYSCTL_FILE"; }
_fd_tcp()        { return 0; }
_fd_xdp_mode()   { case "$CARD" in mlx5_core) echo 1 ;; *) echo 2 ;; esac; }   # on ice Firedancer chooses, and it takes the kernel's
_fdv_exe()       { fd_bin; }
_fdv_journal()   { echo 'NOTICE  12-11 started'; }
SYNC=Sync1111111111111111111111111111111111111111 STAKED=Stake111111111111111111111111111111111111111 IDENTITY=$SYNC

# --- what would change it: written down, and what comes of it applied --------
CALLS="$WORK/calls"; : >"$CALLS"
for c in apt-mark ufw blkdiscard mkfs.xfs mount umount swapoff mdadm sysctl sync; do eval "$c() { echo \"$c \$*\" >>\"\$CALLS\"; }"; done
apt-get()     { echo "apt-get $*" >>"$CALLS"; case "$*" in *" chrony") echo chrony >"$WORK/timed" ;; esac; }
chronyc()     { echo "chronyc $*" >>"$CALLS"; case "$*" in "-c -n tracking") echo 'C0000201,192.0.2.1,3,1,0,0,0,0,0,0,0,0,64.5,Normal' ;; "-c -n sources") echo '^,*,192.0.2.1,2,6,17,23,0,0,0' ;; esac; }
useradd()     { echo "useradd $*" >>"$CALLS"; : >"$WORK/user"; }
git()         { echo "git $*" >>"$CALLS"; case "$*" in *ls-remote*) printf '%s\trefs/tags/%s\n' "$DEEPLOY_PIN_FIREBAM_COMMIT" "$DEEPLOY_PIN_FIREBAM_TAG" ;; esac; }
install()     { echo "install $*" >>"$CALLS"; local -a a=("$@"); case "$1" in -d) command mkdir -p "${!#}" ;; *) command cp "${a[-2]}" "${a[-1]}" && command chmod 755 "${a[-1]}" ;; esac; }
GRUB_CFG_CANDIDATES=("$WORK/grub.cfg")
update-grub() { echo update-grub >>"$CALLS"; sed -n 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"$/menuentry Ubuntu {\n\tlinux\t\/vmlinuz root=UUID=x ro \1\n}/p' "$GRUB_FILE" >"${GRUB_CFG_CANDIDATES[0]}"; }
systemd-run() { echo "systemd-run $*" >>"$CALLS"; : >"$WORK/armed"; }
systemctl() {
    echo "systemctl $*" >>"$CALLS"
    case "$*" in
        "is-active --quiet solana.service"|"is-active --quiet solana") [[ -e "$WORK/running" ]] ;;
        "is-active --quiet "*)                      [[ "$(cat "$WORK/timed" 2>/dev/null || echo systemd-timesyncd)" == "${!#}" ]] ;;
        "is-enabled --quiet solana.service")        [[ -e "$WORK/enabled" ]] ;;
        "is-enabled "*)                             echo enabled ;;
        "is-failed "*|"cat apport.service")         return 1 ;;
        "start solana.service")                     : >"$WORK/running" ;;
        "enable solana.service")                    : >"$WORK/enabled" ;;
        "stop deeploy-fd-deadman.timer")            rm -f "$WORK/armed" ;;
        "show -p ActiveState --value deeploy-fd-deadman.timer") if [[ -e "$WORK/armed" ]]; then echo active; else echo inactive; fi ;;
        "show -p ActiveState --value solana.service") echo active ;;
        "show -p LoadState --value solana.service") echo loaded ;;
        "show -p RequiresMountsFor --value solana.service") echo "/ $LEDGER_MOUNT $ACCOUNTS_MOUNT" ;;
        "show -p NRestarts --value solana.service") echo 0 ;;
        "show -p MainPID --value solana.service")   echo 4242 ;;
        "show -p InvocationID --value solana.service") echo abc ;;
    esac
}
# The build, which has a suite of its own; its binary answers 'mem' as the real one did.
printf '#!/usr/bin/env bash\ncase "$1" in mem) cat "%s" ;; version) echo "26.11.4 (%s)" ;; esac\n' "$HERE/fixtures/fd-mem-24c48t.txt" "$DEEPLOY_PIN_FIREBAM_COMMIT" >"$WORK/built"; chmod 755 "$WORK/built"
fd_build_deps() { :; }; fd_fetch_source() { _FD_HEAD=$DEEPLOY_PIN_FIREBAM_COMMIT; }; _fd_check_isa() { :; }
fd_anza_cli() { state_set solana_bin "$SOLANA_BIN"; }
fd_compile()  { _FD_BUILT="$WORK/built"; _FD_BUILT_SHA=$(sha256sum "$_FD_BUILT" | awk '{print $1}'); }
printf '#!/usr/bin/env bash\ncase "$1" in new) for a in "$@"; do if [[ "$p" == -o ]]; then echo key >"$a"; fi; p=$a; done ;; pubkey) if [[ -s "$2" ]]; then echo %s; else exit 1; fi ;; esac\n' "$SYNC" >"$SOLANA_BIN/solana-keygen"
printf '#!/usr/bin/env bash\nexit 0\n' >"$SOLANA_BIN/solana"; chmod 755 "$SOLANA_BIN"/*

# --- helpers -----------------------------------------------------------------
DRY_RUN=0 common_init; rm -rf "$WORK/backups" "$WORK/logs" "$WORK/state"      # the dry run finds a box DeePloy was never on
said()   { grep -c -- "$1" "$WORK/out"; }
sget()   { state_get "$1" '<unset>'; }
phases() { grep -oE '^━━━ Phase [0-9]' "$WORK/out" | grep -oE '[0-9]' | tr '\n' ' '; }
# Every file of the sandbox with its contents, but what only this suite writes
snapshot() { ( cd "$WORK" && find . \( -path ./tmp -o -path ./calls -o -path ./out -o -path ./clock -o -path ./before \) -prune -o -type f -print0 | sort -z | xargs -0 cksum; find . -path ./tmp -prune -o -type d -print | sort ); }
# deploy <what main would set> : the phases under main's own flags and traps; its rc
deploy() { ( set -Eeuo pipefail; deeploy_init_traps; deeploy_client_check; eval "$1"; install_run ) >"$WORK/out" 2>&1 </dev/null; printf '%s' "$?"; }

echo "== ${CARD}: install --dry-run on the untouched box, with DoubleZero =="
mkdir "$WORK/tmp"; : >"$WORK/before"; : >"$WORK/out"; snapshot >"$WORK/before"
( DZ_ENABLED=true TMPDIR="$WORK/tmp" main install --dry-run ) >"$WORK/out" 2>&1 </dev/null
check "it ends well"                             "$?|$(said '\[FAIL\]')" "0|0"
check "it stops where the install reboots"       "$(phases)|$(said 'dry-run\] systemctl reboot')" "0 1 2 3 4 5 6 7 |1"
check "the kernel command line is planned"       "$(said 'dry-run\] update-grub')|$(said "would update $GRUB_FILE")|$(said 'CPUs 1-23,25-47')|$(said 'as many as FireBAM asks for')" "1|1|1|1"
check "and what comes after it in phase 6"       "$(said "would update $E/systemd/system/deeploy-fd-guard.service")|$(said "would update $E/systemd/system/deeploy-fd-irqpin.service")" "1|1"
check "nothing of the box is changed"            "$(snapshot | diff "$WORK/before" -)|$(cat "$CALLS" | grep -vE '^(systemctl (is-|cat|show)|git ls-remote|curl )')" "|"
check "no temporary file is left"                "$(find "$WORK/tmp" -mindepth 1)" ""

echo "== ${CARD}: the install, up to its reboot =="
: >"$CALLS"; mkdir -p "$DEEPLOY_STATE_DIR/state.d" "$BACKUP_DIR" "$LOG_DIR"
check "it ends well"                             "$(deploy :)|$(said '\[FAIL\]')" "0|0"
check "phases 0 to 7, and then the reboot"       "$(phases)|$(said 'Reboot required')|$(grep -c '^systemctl reboot$' "$CALLS")|$(grep -c '^ExecStart=.* install --resume --post-reboot$' "$RESUME_SERVICE_FILE")" "0 1 2 3 4 5 6 7 |1|1|1"
check "FireBAM was neither started nor enabled"  "$(grep -cE '^systemctl (start|enable|restart)( --now)? solana' "$CALLS")" "0"
check "the release is checked before a disk is erased" "$(awk '/^git ls-remote / {g = NR} /^curl .*release.anza.xyz/ {a = NR} /^(blkdiscard|mkfs.xfs) / && !e {e = NR} END {print (g && a && e && g < e && a < e) ? "before" : "git " g ", anza " a ", erased " e}' "$CALLS")" "before"
check "0 -> 4: the target, the tier"             "$(sget fd_target)|$(sget fd_tier)" "linux_gcc_zen4|1"
check "0 -> 6: the card"                         "$(sget fd_nic)|$(sget nic_driver)|$(grep -c '^    interface = "enp1s0"$' "$FD_ROOT/v26.11.4/config.toml")" "enp1s0|$CARD|1"
check "0 -> 6: the BAM node near the box"        "$(grep -c '^    url = "http://frankfurt.mainnet.bam.jito.wtf:50055"$' "$FD_ROOT/v26.11.4/config.toml")" "1"
check "3 -> 6: the data directories"             "$(grep -c "^    base = \"$LEDGER_MOUNT/firedancer\"$" "$FD_ROOT/v26.11.4/config.toml")|$(grep '^RequiresMountsFor=' "$SOLANA_SERVICE")" "1|RequiresMountsFor=$LEDGER_MOUNT $ACCOUNTS_MOUNT"
check "4 -> 6: the binary that was built"        "$(sget fd_bin)|$(grep -c "^ExecStart=$FD_ROOT/v26.11.4/bin/firedancer run --config $FD_ROOT/v26.11.4/config.toml$" "$SOLANA_SERVICE")" "$FD_ROOT/v26.11.4/bin/firedancer|1"
check "5 -> 6: the sync identity, in the config and the guard" "$(grep -c "^    identity_key = \"$(sget sync_identity)\"$" "$FD_ROOT/v26.11.4/config.toml")|$(grep -c "^ExecStart=.*/deeploy-fd-guard.sh $SYNC " "$FD_UNIT_DIR/deeploy-fd-guard.service")" "1|1"
check "6: the pages its binary asked for, and 5 more"   "$(sget fd_hugepages)|$(grep -c '^GRUB_CMDLINE_LINUX_DEFAULT="quiet console=tty0 isolcpus=domain,managed_irq,1-23,25-47 .* hugepagesz=1G hugepages=156 ' "$GRUB_FILE")" "156|1"
check "6: the housekeeping CPUs, in the interrupts' unit" "$(grep -c "^ExecStart=.*/deeploy-fd-irqpin.sh enp1s0 $CARD 0,24$" "$FD_UNIT_DIR/deeploy-fd-irqpin.service")" "1"
check "6: systemd-resolved's stub -> FireBAM's own resolv.conf, bound in its unit, configure through nsenter" "$(tail -n 1 "$FD_ROOT/v26.11.4/resolv.conf")|$(grep -cxF "BindReadOnlyPaths=$FD_ROOT/v26.11.4/resolv.conf:/etc/resolv.conf" "$SOLANA_SERVICE")|$(grep -c "^ExecStartPre=+/usr/bin/nsenter --mount=/proc/1/ns/mnt -- $FD_ROOT/v26.11.4/bin/firedancer configure init " "$SOLANA_SERVICE")" "options edns0 trust-ad timeout:15 attempts:3|1|1"
case "$CARD" in ice) want="4096 2048|1" ;; bnxt_en) want="8191 2047|0" ;; *) want="<unset>|0" ;; esac
check "6: the card's rings, and irdma"           "$(sget fd_rings)|$([[ -e "$FD_IRDMA_CONF" ]] && echo 1 || echo 0)" "$want"
check "the Agave path's own files are not there" "$(find "$WORK" -name 'validator.sh' -o -name '21-agave-validator.conf' -o -name 'performance-tweaks*' | wc -l | tr -d ' ')" "0"

echo "== ${CARD}: the box comes back without the new kernel command line =="
: >"$CALLS"
check "the resume stops, and says why"           "$(deploy 'POST_REBOOT=1')|$(said 'FireBAM is not started')|$(said 'hugepages=\|isolated CPUs are')" "1|1|1"
check "FireBAM is not started"                   "$(grep -cE '^systemctl (start|enable) solana' "$CALLS")|$(sget reboot_done)" "0|<unset>"

echo "== ${CARD}: it comes back with it =="
BOOTED=$(sed -n 's/^\tlinux\t//p' "$WORK/grub.cfg") ISOLATED=$(sget fd_iso) GRO=off
sget fd_hugepages >"$HUGEPAGES_1G"; if [[ "$(sget fd_rings)" != "<unset>" ]]; then RINGS=$(sget fd_rings); fi
: >"$CALLS"
check "the resume goes to the end"               "$(deploy 'POST_REBOOT=1')|$(said '\[FAIL\]')|$(said 'DEPLOYMENT COMPLETE')|$(said ' 0 failure(s)')" "0|0|1|1"
check "FireBAM is started under an armed reboot, and enabled when it is well" "$(grep -E '^(sync|systemd-run|systemctl (start|stop|enable|disable) (solana|deeploy-fd-deadman|deeploy-resume))' "$CALLS" | sed 's/^\(sync\|systemd-run\).*/\1/' | tr '\n' ';')" \
    "sync;systemctl stop deeploy-fd-deadman.timer;systemd-run;systemctl start solana.service;systemctl stop deeploy-fd-deadman.timer;systemctl enable solana.service;systemctl disable deeploy-resume.service;"
check "that start is recorded as a good one"     "$(sget fd_first_start)|$(state_has reboot_done && echo rebooted)" "ok|rebooted"
check "the key move is printed, with this box's paths" "$(said "$FD_ROOT/v26.11.4/bin/firedancer set-identity .* --vote-history-file .* --config $FD_ROOT/v26.11.4/config.toml\$")" "1"

echo "== ${CARD}: verify, after the key move =="
IDENTITY=$STAKED
check "file mode, the staked key came after phase 5" "$(sget staked_pubkey)|$( ( set -Eeuo pipefail; verify_run ) >"$WORK/out" 2>&1; echo "$?")|$(said ' 0 failure(s)')" "<unset>|0|1"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
