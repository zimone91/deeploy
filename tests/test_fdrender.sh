#!/usr/bin/env bash
# Self-contained tests for lib/fdrender.sh (CLIENT=firebam: 'render'): no root, no
# FireBAM. The whole of deeploy.sh runs, in a process of its own, on a box made of
# fixtures; every command that could change a box is a stand-in that only writes down
# that it was called.
#
# shellcheck disable=SC2329,SC2034,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unset CLIENT FIREBAM_TAG DZ_ENABLED MEV_MODE GOSSIP_PORT RPC_PORT COMMISSION_BPS FD_TELEMETRY

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }

# --- the box -----------------------------------------------------------------
# B: its file system. What render writes is under OUT, which is not in B.
B="$WORK/box"; OUT="$WORK/out"; CALLS="$WORK/calls"; BIN="$WORK/bin"
export B CALLS
mkdir -p "$BIN"
for c in systemctl sysctl ethtool modprobe rmmod update-grub apt-get apt ufw useradd chronyc install ip findmnt grub-editenv sshd journalctl solana-keygen uname systemd-detect-virt dmesg reboot mkfs.xfs mount umount; do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"$CALLS"\n[[ ! -f "$B/answers/%s" ]] || . "$B/answers/%s"\n' "$c" "$c" "$c" >"$BIN/$c"
done
chmod 755 "$BIN"/*
export PATH="$BIN:$PATH"
export DEEPLOY_STATE_DIR="$B/opt/deeploy/state" DEEPLOY_BACKUP_DIR="$B/opt/deeploy/backups" DEEPLOY_LOG_DIR="$B/opt/deeploy/logs" DEEPLOY_DEFAULT_CONF="$B/opt/deeploy/deeploy.conf"
export GRUB_FILE="$B/etc/default/grub" GRUB_D_DIR="$B/etc/default/grub.d" CPUFREQ_DEFAULT_FILE="$B/etc/default/cpufrequtils" SSHD_CONFIG="$B/etc/ssh/sshd_config"
export CPU_SYSFS_ROOT="$B/sys/cpu" NODE_SYSFS_ROOT="$B/sys/node" NET_SYSFS_ROOT="$B/sys/net" AUX_SYSFS_ROOT="$B/sys/aux" MODULE_SYSFS_ROOT="$B/sys/module"
export PROC_CPUINFO="$B/proc/cpuinfo" PROC_MEMINFO="$B/proc/meminfo" PROC_ROOT="$B/proc" PROC_SYS="$B/proc/sys" PROC_MDSTAT="$B/proc/mdstat" PROC_CMDLINE="$B/proc/cmdline" OS_RELEASE_FILE="$B/etc/os-release"
export FD_ROOT="$B/opt/firebam" FD_UNIT_DIR="$B/etc/systemd/system" FD_SBIN="$B/usr/local/sbin" LOGROTATE_FILE="$B/etc/logrotate.d/solana" NEEDRESTART_DIR="$B/etc/needrestart"
export FD_SYSCTL_FILE="$B/etc/sysctl.d/90-deeploy-firebam.conf" FD_CORE_SYSCTL="$B/etc/sysctl.d/91-deeploy-no-core-dumps.conf" FD_APT_FILE="$B/etc/apt/99deeploy-firebam" FD_IRDMA_CONF="$B/etc/modprobe.d/91-deeploy-no-irdma.conf"
export XFS_SYSCTL_FILE="$B/etc/sysctl.d/22-agave-xfs.conf" XFS_MODLOAD_FILE="$B/etc/modules-load.d/deeploy-xfs.conf" CHRONY_SOURCES="$B/etc/chrony/sources.d/deeploy.sources" CHRONY_CONF="$B/etc/chrony/chrony.conf"
export FAIL2BAN_JAIL_DROPIN="$B/etc/fail2ban/jail.d/deeploy-sshd.local" DZ_OVERRIDE_CONF="$B/etc/systemd/system/doublezerod.service.d/override.conf"
export SOLANA_BIN="$BIN" NONINTERACTIVE=1 DEEPLOY_COLOR=never DEEPLOY_CMD=deeploy.sh HOST_RESOLV_CONF="$B/etc/resolv.conf"

answer() { mkdir -p "$B/answers"; printf '%s\n' "$2" >"$B/answers/$1"; }
state() { mkdir -p "$DEEPLOY_STATE_DIR/state.d"; printf '%s' "$2" >"$DEEPLOY_STATE_DIR/state.d/$1"; }
conf() { mkdir -p "$(dirname "$DEEPLOY_DEFAULT_CONF")"; printf '%s\n' "$@" >>"$DEEPLOY_DEFAULT_CONF"; }
# A box that runs FireBAM and that DeePloy knows nothing of: 24 cores with SMT, AMD Zen 4, 377 GiB
box() {                                           # <driver>
    local c
    rm -rf "$B" "$OUT"; : >"$CALLS"
    mkdir -p "$B"/etc/{default,ssh,needrestart,chrony,logrotate.d,systemd/system} "$B"/proc/sys/{net/core,net/ipv4,vm,kernel,fs} "$B/sys/node/node0" "$B/sys/drivers/$1" "$B/sys/net/enp1s0/device" "$B/opt" "$B/tmp"
    ln -s "$B/sys/drivers/$1" "$B/sys/net/enp1s0/device/driver"
    printf '0-47\n' >"$CPU_SYSFS_ROOT.online"; mkdir -p "$CPU_SYSFS_ROOT"; mv "$CPU_SYSFS_ROOT.online" "$CPU_SYSFS_ROOT/online"
    for ((c = 0; c < 48; c++)); do mkdir -p "$CPU_SYSFS_ROOT/cpu$c/topology"; printf '%d,%d\n' $((c % 24)) $((c % 24 + 24)) >"$CPU_SYSFS_ROOT/cpu$c/topology/thread_siblings_list"; done
    printf 'processor\t: 0\nvendor_id\t: AuthenticAMD\ncpu family\t: 25\nmodel\t\t: 17\nmodel name\t: a CPU\nflags\t\t: %s\n' "$ISA" >"$PROC_CPUINFO"
    printf 'MemTotal:       395000000 kB\n' >"$PROC_MEMINFO"
    printf 'BOOT_IMAGE=/vmlinuz root=UUID=x ro token=SECRET isolcpus=domain,managed_irq,1-23,25-47 nohz_full=1-23,25-47 rcu_nocbs=1-23,25-47 irqaffinity=0,24 hugepagesz=1G hugepages=155 panic=30 amd_pstate=passive nohz=on\n' >"$PROC_CMDLINE"
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE_FILE"
    printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet token=SECRET"\n' >"$GRUB_FILE"
    printf 'Port 22\n' >"$SSHD_CONFIG"
    printf 'nameserver 203.0.113.53\noptions edns0 trust-ad\n' >"$HOST_RESOLV_CONF"   # not systemd-resolved's stub: stub() makes it that
    printf '8388608\n' >"$PROC_SYS/net/core/rmem_max"; printf '4096\t131072\t33554432\n' >"$PROC_SYS/net/ipv4/tcp_rmem"; printf '45056\n' >"$PROC_SYS/vm/min_free_kbytes"; printf 'core\n' >"$PROC_SYS/kernel/core_pattern"
    answer uname 'case "$1" in -m) echo x86_64 ;; -r) echo 6.8.0-155-generic ;; *) echo Linux ;; esac'
    answer ip 'case "$*" in *route*) echo "default via 203.0.113.1 dev enp1s0 proto static" ;; *addr*) echo "2: enp1s0    inet 198.18.0.5/24 scope global enp1s0" ;; esac'
    answer findmnt 'case "$*" in *"/mnt/ledger"|*"/mnt/accounts") echo "${!#}" ;; esac'
    answer solana-keygen '[[ "$1" != pubkey || "$2" != /root/solana/unstaked-identity.json ]] || echo Sync1111111111111111111111111111111111111111'
    answer sshd 'echo "port 2222"'
    answer ethtool 'case "$1" in -g) printf "Pre-set maximums:\nRX:\t\t8160\nTX:\t\t8160\nCurrent hardware settings:\nRX:\t\t2048\nTX:\t\t256\n" ;; -k) printf "rx-gro-hw: off\nlarge-receive-offload: off\n" ;; esac'
    conf 'CLIENT="firebam"' 'VOTE_ACCOUNT_PUBKEY="Vote111111111111111111111111111111111111111"' 'BAM_URL="http://example.bam.invalid"' 'BLOCK_ENGINE_URL="https://example.block-engine.invalid"' 'SHRED_RECEIVER_ADDRESS="203.0.113.7:1002"'
}
stub() { printf 'nameserver 127.0.0.53\noptions edns0 trust-ad\nsearch .\n' >"$HOST_RESOLV_CONF"; }
# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
ISA=$(source "$ROOT/deeploy.sh"; printf '%s' "$FD_ISA_ZEN4")

# render [arguments]: prints its rc; what it said is in $WORK/said
render() {
    local rc=0
    ( cd "$WORK" && TMPDIR="$B/tmp" bash -c 'ROOT=$1; shift; source "$ROOT/deeploy.sh"; require_root() { :; }; _install_read_cmdline() { cat "$PROC_CMDLINE"; }; main render "$@"' _ "$ROOT" "$@" ) >"$WORK/said" 2>&1 </dev/null || rc=$?
    echo "$rc"
}
said() { grep -c -- "$1" "$WORK/said"; }
cmp_line() { grep -cxF -- "$1" "$OUT/compare.txt"; }
# Everything of the box but the stand-ins' answers: kinds, modes, times and contents
snapshot() { ( cd "$B" && find . -path ./answers -prune -o -printf '%p %y %m %T@ %l\n' | sort; find . -path ./answers -prune -o -type f -print0 | sort -z | xargs -0 sha256sum ) 2>&1; }

echo "== what it needs =="
box mlx5_core
check "no --out"                          "$(render)|$(said 'FAIL.*render needs a directory')" "1|1"
echo x >"$WORK/file"; check "a directory that cannot be made" "$(render --out "$WORK/file/out")|$(said 'FAIL.*it could not be made')" "1|1"
check "--out without a name"              "$(render --out)|$(said '--out requires a directory')" "1|1"
check "a path with a space"               "$(render --out "$WORK/a b")|$(said 'letters, digits')|$([[ -e "$WORK/a b" ]] && echo made)" "1|1|"
mkdir "$OUT"; touch "$OUT/mine"
check "a directory that is there already" "$(render --out "$OUT")|$(said 'it is there already')|$(ls -A "$OUT")" "1|1|mine"
box mlx5_core; sed -i.was 's/firebam/jito/' "$DEEPLOY_DEFAULT_CONF"
check "an Agave box"                      "$(render --out "$OUT")|$(said 'render is for a FireBAM box')|$([[ -e "$OUT" ]] && echo left)" "1|1|"
box mlx5_core; state client jito
check "a box set up as an Agave one"      "$(render --out "$OUT")|$(said 'was set up with CLIENT=jito')|$([[ -e "$OUT" ]] && echo left)" "1|1|"
box mlx5_core; sed -i.was '/VOTE/d' "$DEEPLOY_DEFAULT_CONF"
check "no vote account"                   "$(render --out "$OUT")|$(said 'the vote account is not known')|$([[ -e "$OUT" ]] && echo left)" "1|1|"
box mlx5_core; answer findmnt ''
check "nothing is mounted"                "$(render --out "$OUT")|$(said 'FAIL.*nothing is mounted on /mnt/ledger')|$([[ -e "$OUT" ]] && echo left)" "1|1|"
check "  and install is not offered"      "$(said 'install --resume')" "0"
box mlx5_core; answer findmnt 'case "$*" in *"/mnt/ledger") echo x ;; esac'
check "one of the two disks only"         "$(render --out "$OUT")|$(said 'FAIL.*nothing is mounted on /mnt/ledger')" "1|1"

box mlx5_core; state client firebam; state disk_layout emergency
check "a layout with no place for the data" "$(render --out "$OUT")|$(said 'FAIL.*the disk layout emergency has no place')|$([[ -e "$OUT" ]] && echo left)" "1|1|"

echo "== the box stays as it is =="
for d in mlx5_core ice bnxt_en i40e "mlx5_core DoubleZero" "i40e systemd-resolved"; do
    box "${d% *}"; if [[ "$d" == *DoubleZero ]]; then conf 'DZ_ENABLED=true'; fi; if [[ "$d" == *resolved ]]; then stub; fi; snapshot >"$WORK/before"
    check "$d: rc, and no error is printed" "$(render --out "$OUT")|$(grep -E 'FAIL|[Nn]o such file' "$WORK/said")" "0|"
    snapshot >"$WORK/after"
    check "$d: not a byte, a mode or a time of it is another" "$(diff "$WORK/before" "$WORK/after")" ""
    check "$d: nothing was run that changes anything" \
        "$(grep -vxE 'uname -[mr]|ip route show default|ip -4 -o addr show dev enp1s0|ip link show doublezero[01]|findmnt -no TARGET [a-z/]+|solana-keygen pubkey /root/solana/unstaked-identity.json|sshd -T|ethtool -[gik] enp1s0|systemctl cat apport.service|systemd-detect-virt *|journalctl -k -b --no-pager -q|grub-editenv list' "$CALLS")" ""
    if [[ "$d" != *DoubleZero ]]; then check "$d: the config is the one an install writes" "$(diff "$HERE/golden/firebam-${d% *}.toml" "$OUT/files$FD_ROOT/v26.11.4/config.toml")" ""; fi
    check "$d: no temporary file is left" "$(find "$OUT" -name '.*' -mindepth 1)" ""
    check "$d: only root reads it"        "$(stat -c %a "$OUT")" "700"
done

echo "== what it writes =="
FILES='/etc/apt/99deeploy-firebam
/etc/chrony/sources.d/deeploy.sources
/etc/default/cpufrequtils
/etc/fail2ban/jail.d/deeploy-sshd.local
/etc/logrotate.d/solana
/etc/modules-load.d/deeploy-xfs.conf
/etc/needrestart/conf.d/90-deeploy-solana.conf
/etc/sysctl.d/22-agave-xfs.conf
/etc/sysctl.d/90-deeploy-firebam.conf
/etc/sysctl.d/91-deeploy-no-core-dumps.conf
/etc/systemd/system/deeploy-fd-guard.service
/etc/systemd/system/deeploy-fd-hk.service
/etc/systemd/system/deeploy-fd-irqpin.service
/etc/systemd/system/solana.service
/opt/firebam/v26.11.4/config.toml
/usr/local/sbin/deeploy-fd-guard.sh
/usr/local/sbin/deeploy-fd-hk.sh
/usr/local/sbin/deeploy-fd-irqpin.sh'
files() { ( cd "$OUT/files$B" && find . -type f | sed 's/^\.//' | sort ); }
more() { { printf '%s\n' "$FILES"; printf '%s\n' "$@"; } | sort; }
box mlx5_core; render --out "$OUT" >/dev/null
check "mlx5_core: the files"              "$(files)" "$FILES"
check "nothing outside them"              "$(find "$OUT/files" -type f | grep -vc "^$OUT/files$B/")|$(find "$OUT" -maxdepth 1 -type f | sed 's|.*/||' | sort | tr '\n' ' ')" "0|commands.txt compare.txt log.txt preflight.txt ufw.txt "
check "GRUB's file is not among them"     "$(grep -rl SECRET "$OUT")" ""
check "the firewall's commands"           "$(cat "$OUT/ufw.txt")" "$(printf '%s\n' 'ufw default deny incoming' 'ufw default allow outgoing' 'ufw limit 2222/tcp comment SSH' 'ufw allow 8001/tcp comment gossip' 'ufw allow 8001/udp comment gossip' 'ufw allow 8900:9000/udp comment solana-dynamic' 'ufw --force enable')"
check "the other commands are written down" "$(grep -cxE 'update-grub|systemctl enable deeploy-fd-(hk|guard|irqpin).service' "$OUT/commands.txt")" "4"
check "the unit is the phase's"           "$(cat "$OUT/files$FD_UNIT_DIR/solana.service")" "$(source "$ROOT/deeploy.sh"; DRY_RUN=0 common_init >/dev/null; state_get() { case "$1" in disk_layout) echo two-nvme ;; *) echo "${2:-}" ;; esac; }; fd_unit_text)"
check "the guard has the sync identity"   "$(grep -c '^ExecStart=.*/deeploy-fd-guard.sh Sync1111111111111111111111111111111111111111 /mnt/ledger/firedancer ' "$OUT/files$FD_UNIT_DIR/deeploy-fd-guard.service")" "1"
check "what phase 0 says"                 "$(grep -cE 'Architecture: x86_64|Ubuntu 24.04|kernel 6.8.0-155-generic|one NUMA node|24 cores, 48 threads|AMD Zen 4|RAM 376 GiB|enp1s0, driver mlx5_core' "$OUT/preflight.txt")|$(tail -n 1 "$OUT/preflight.txt")" "8|  0 warning(s), 1 blocking issue(s); hardware tier 1"
box ice; render --out "$OUT" >/dev/null
check "ice: the card's unit and irdma's"  "$(files)" "$(more /etc/modprobe.d/91-deeploy-no-irdma.conf /etc/systemd/system/deeploy-fd-nic.service)"
check "  with the rings"                  "$(grep -c '^ExecStart=/usr/sbin/ethtool -G enp1s0 rx 4096 tx 2048$' "$OUT/files$FD_UNIT_DIR/deeploy-fd-nic.service")" "1"
check "  and they are compared"           "$(cmp_line 'RINGS     enp1s0: rx and tx 4096 2048   live: 2048 256')" "1"
box bnxt_en; conf 'DZ_ENABLED=true'; render --out "$OUT" >/dev/null
check "bnxt_en, with DoubleZero"          "$(files)" "$(more /etc/systemd/system/deeploy-fd-nic.service /etc/systemd/system/doublezerod.service.d/{10-private-socket,override}.conf)"
check "  its group is in the config"      "$(grep -c '"233.84.178.1:7733"' "$OUT/files$FD_ROOT/v26.11.4/config.toml")" "1"
check "  its rules are in the firewall"   "$(grep -c 'doublezero0' "$OUT/ufw.txt")" "4"
box mlx5_core; ( cd "$WORK" && rm -rf rel ); render --out rel/ated >/dev/null
check "--out from here"                   "$(find "$WORK/rel/ated" -mindepth 1 -maxdepth 1 | sed 's|.*/||' | sort | tr '\n' ' ')" "commands.txt compare.txt files log.txt preflight.txt ufw.txt "
check "  it made rel, the parent that was missing, and put nothing else in it" "$(find "$WORK/rel" -mindepth 1 -maxdepth 1 | sed 's|.*/||' | tr '\n' ' ')" "ated "
check "  and its comments say so; none says that nothing outside --out is written" "$(grep -cxF -e '# now. For a box that runs FireBAM already, one set up by hand say. It makes that' -e '# directory, and any of its parents that are missing, and writes only under it;' "$ROOT/lib/fdrender.sh")|$(grep -cxF -e '# render does not ask: it makes its --out <dir>, and any parents of it that are' -e '# missing, and writes only under it.' "$ROOT/lib/fdunit.sh")|$(cat "$ROOT/lib/fdrender.sh" "$ROOT/lib/fdunit.sh" | grep -c -e 'Nothing outside' -e 'writes under --out only')" "2|2|0"

echo "== what DeePloy recorded comes first =="
box mlx5_core; state client firebam; state disk_layout raid-volume; state fd_nic enp9s9; state nic_driver i40e; state vote_account_pubkey Vote222222222222222222222222222222222222222
check "rc"                                "$(render --out "$OUT")" "0"
C="$OUT/files$FD_ROOT/v26.11.4/config.toml"
check "the layout, the card, the vote account" "$(grep -cE '^    (base = "/mnt/data/firedancer"|vote_account = "Vote2222.*"|interface = "enp9s9")$' "$C")" "3"
check "and it is still the same record"   "$(cat "$DEEPLOY_STATE_DIR"/state.d/* | tr -d '\n')" "firebamraid-volumeenp9s9i40eVote222222222222222222222222222222222222222"
box mlx5_core; answer findmnt 'case "$*" in *"/mnt/data") echo "${!#}" ;; esac'; render --out "$OUT" >/dev/null
check "a data array that is mounted"      "$(grep -c '^    base = "/mnt/data/firedancer"$' "$C")" "1"
box mlx5_core; conf 'UNSTAKED_KEYPAIR="/root/keys/k.json"'; render --out "$OUT" >/dev/null
check "the conf's sync identity"          "$(grep -c '^    identity_key = "/root/keys/k.json"$' "$C")" "1"
check "  a key nobody can read: the guard is not rendered" "$(grep -c '^NOT RENDERED the start guard: ' "$OUT/compare.txt")|$(said 'not rendered: the start guard')" "1|1"

box mlx5_core; state client firebam; state sync_pubkey Rec11111111111111111111111111111111111111111; render --out "$OUT" >/dev/null
check "the sync identity's pubkey: no key file is read" "$(grep -c '^ExecStart=.*/deeploy-fd-guard.sh Rec11111111111111111111111111111111111111111 ' "$OUT/files$FD_UNIT_DIR/deeploy-fd-guard.service")|$(grep -c solana-keygen "$CALLS")" "1|0"

echo "== one that refuses ends nothing but itself =="
box mlx5_core; sed -i.was '/BAM_URL/d' "$DEEPLOY_DEFAULT_CONF"
check "no BAM node: rc"                   "$(render --out "$OUT")" "1"
check "  it is said, and why"             "$(grep -c '^NOT RENDERED FireBAM.s config: MEV endpoints unset (BAM_URL)' "$OUT/compare.txt")|$(said 'some of it could not be rendered')" "1|1"
check "  everything else is there"        "$(files)" "$(grep -v config.toml <<<"$FILES")"
check "  install is not offered"          "$(said 'install --resume')" "0"

echo "== the huge pages =="
mem() { mkdir -p "$FD_ROOT/v26.11.4/bin"; printf '#!/usr/bin/env bash\ncp "$3" "$WORKDIR/fdsaw"\n%s\n' "$1" >"$FD_ROOT/v26.11.4/bin/firedancer"; chmod 755 "$FD_ROOT/v26.11.4/bin/firedancer"; }
export WORKDIR="$WORK"
MEM='printf "  Required Gigantic Pages  151\n  Required Huge Pages      3532\n── Tiles (2) ──\n    1     1.4 GiB  net               0   107     1     0  in=[]\n    2     1.4 GiB  net               1   107     2     0  in=[]\n"'
box mlx5_core; render --out "$OUT" >/dev/null
check "no binary: the running kernel's"   "$(cmp_line "MEM       SKIPPED (there is no $FD_ROOT/v26.11.4/bin/firedancer): 155 huge pages, LIVE, from the running kernel's command line")" "1"
box mlx5_core; mem "$MEM"; check "the binary says it: rc" "$(render --out "$OUT")" "0"
check "  how many, with the spare ones"   "$(cmp_line "MEM       151 huge pages of 1 GiB and 3532 of 2 MiB, says $FD_ROOT/v26.11.4/bin/firedancer; 156 of 1 GiB with the spare ones")" "1"
check "  the kernel's line has them"      "$(cmp_line '  - hugepages=156')|$(cmp_line '  + hugepages=155')" "1|1"
check "  its log goes into the directory" "$(diff "$C" "$WORK/fdsaw" | grep '^>')" ">     path = \"$OUT/.tmp/firedancer.log\""
box mlx5_core; mem "${MEM/   107     2 /   107    24 }"; render --out "$OUT" >/dev/null
check "  a tile on a housekeeping CPU"    "$(grep -c "^NOT RENDERED the kernel's command line: Refusing: FireBAM would run a tile on CPU 24" "$OUT/compare.txt")" "1"
box mlx5_core; mem "$MEM"; mkdir -p "$B/proc/77"; ln -s /opt/any/bin/firedancer "$B/proc/77/exe"; rm -f "$WORK/fdsaw"; render --out "$OUT" >/dev/null
check "Firedancer runs: it is not asked"  "$(cmp_line "MEM       SKIPPED (FD running): 155 huge pages, LIVE, from the running kernel's command line")|$([[ -e "$WORK/fdsaw" ]] && echo asked)" "1|"
box mlx5_core; mem "$MEM"; mkdir -p "$B/proc/78"; ln -s /usr/bin/bash "$B/proc/78/exe"; render --out "$OUT" >/dev/null
check "another process: it is"            "$(grep -c '^MEM       151 ' "$OUT/compare.txt")" "1"
check "  a kernel's own thread, whose program cannot be read, is no failure" "$(box mlx5_core; mkdir -p "$B/proc/2"; echo x >"$B/proc/2/exe"; render --out "$OUT"; grep -c 'FAIL' "$OUT/log.txt")" "$(printf '0\n0')"
box mlx5_core; mem 'echo "ERR     12-11 01:00:00.1 0 cfg.c(3): no such key" >&2; exit 1'; render --out "$OUT" >/dev/null
check "it refuses the config"             "$(grep -cF "MEM       SKIPPED ($FD_ROOT/v26.11.4/bin/firedancer refused the config: ERR: cfg.c(3): no such key): 155 huge pages, LIVE" "$OUT/compare.txt")" "1"

echo "== against what the box has =="
# The same box by hand: a service of another name, a binary in another place, a config of its own.
byhand() {
    box mlx5_core; render --out "$OUT" >/dev/null; mv "$OUT" "$WORK/first"; : >"$CALLS"
    mkdir -p "$FD_UNIT_DIR/firebam.service.d" "$B/opt/fd" "$B/etc/sysctl.d" "$FD_SBIN"
    sed -e 's#/bin/firedancer#/firedancer#' -e "s#--config [^ ]*#--config $B/opt/fd/c.toml#" -e 's/^TimeoutStopSec=120$/TimeoutStopSec=60/' "$WORK/first/files$FD_UNIT_DIR/solana.service" >"$FD_UNIT_DIR/firebam.service"
    printf '# a note\n[Service]\nCPUAffinity=0 24\n' >"$FD_UNIT_DIR/firebam.service.d/10.conf"
    sed -e 's/^    port = 8001$/    port = 8002/' -e '/^    max_retry_abort/d' -e 's/^    vote_account = .*/    vote_account = "Vote222222222222222222222222222222222222222"/' -e 's/^name = .*/&\nextra = [1, 2]/' "$WORK/first/files$FD_ROOT/v26.11.4/config.toml" >"$B/opt/fd/c.toml"
    sed 's/solana/firebam/; s/rotate 7/rotate 3/' "$WORK/first/files$LOGROTATE_FILE" >"$(dirname "$LOGROTATE_FILE")/firebam"
    { echo '# by hand'; cat "$WORK/first/files$FD_SYSCTL_FILE"; } >"$FD_SYSCTL_FILE"
    rm -rf "$WORK/first"
}
byhand; check "rc" "$(render --out "$OUT")" "0"
check "the same but for the comments"     "$(cmp_line "SAME      $FD_SYSCTL_FILE, here $FD_SYSCTL_FILE")" "1"
check "a file it does not have"           "$(cmp_line "NOT HERE  $FD_UNIT_DIR/deeploy-fd-guard.service")" "1"
check "the service by its ExecStart, its drop-in too" "$(sed -n "/^DIFFERS   .*solana.service, here/,/^[A-Z]/p" "$OUT/compare.txt" | sed '1d;$d' | grep -v '[-]-config')" "$(printf '  %s\n' '-TimeoutStopSec=120' '+TimeoutStopSec=60' '+[Service]' '+CPUAffinity=0 24')"
check "  the line names both"             "$(cmp_line "DIFFERS   $FD_UNIT_DIR/solana.service, here $FD_UNIT_DIR/firebam.service")" "1"
check "the rotation by the log's name"    "$(cmp_line "DIFFERS   $LOGROTATE_FILE, here $(dirname "$LOGROTATE_FILE")/firebam")|$(cmp_line '  +    rotate 3')" "1|1"
check "the config, key by key"            "$(sed -n '/^CONFIG /,/^[A-Z][A-Z]/p' "$OUT/compare.txt" | sed '$d')" "$(printf '%s\n' "CONFIG    $FD_ROOT/v26.11.4/config.toml, here $B/opt/fd/c.toml" "  ! paths.vote_account = 'Vote..'   live: 'Vote..'" '  ! gossip.port = 8001   live: 8002' '  - snapshots.max_retry_abort = 10' '  + extra = [1, 2]' "  $(grep -cE '^ *[a-z_]+ = ' "$OUT/files$FD_ROOT/v26.11.4/config.toml" | awk '{print $1 - 3}') keys are the same")"
sed "s#Sync1*#Vote222222222222222222222222222222222222222#" "$OUT/files$FD_UNIT_DIR/deeploy-fd-guard.service" >"$FD_UNIT_DIR/deeploy-fd-guard.service"; rm -rf "$OUT"; render --out "$OUT" >/dev/null
check "keys are cut to four characters"   "$(sed -n "/^DIFFERS   .*deeploy-fd-guard.service/,/^[A-Z]/p" "$OUT/compare.txt" | grep -oE '^  [-+]ExecStart=.*guard.sh [^ ]*' | sed 's#=.*sh #= #')" "$(printf '%s\n' '  -ExecStart= Sync..' '  +ExecStart= Vote..')"
check "no key is whole in it"             "$(grep -cE '[1-9A-HJ-NP-Za-km-z]{32,}' "$OUT/compare.txt")" "0"
check "what it is, first"                 "$(head -n 2 "$OUT/compare.txt" | sed -E 's/[0-9]{4}(-[0-9]{2}){2} ([0-9]{2}:){2}[0-9]{2}Z/WHEN/')" "$(printf '%s\n' "# $("$ROOT/deeploy.sh" --version) for FireBAM v26.11.4, WHEN" '# - DeePloy has it, this box does not; + the other way round; ! another value; = the same')"
check "the kernel's parameters"           "$(sed -n '/^KERNEL /,/other parameter/p' "$OUT/compare.txt")" "$(printf '%s\n' "KERNEL    the running kernel's command line" '  = isolcpus=domain,managed_irq,1-23,25-47' '  = nohz_full=1-23,25-47' '  = rcu_nocbs=1-23,25-47' '  = irqaffinity=0,24' '  = hugepagesz=1G' '  = hugepages=155' '  = panic=30' '  - nvme_core.default_ps_max_latency_us=0' '  = amd_pstate=passive' '  5 other parameter(s), which would stay')"
check "the sysctl keys"                   "$(sed -n '/^SYSCTL /,/^  . vm.compaction/p' "$OUT/compare.txt")" "$(printf '%s\n' "SYSCTL    the kernel's values now" '  = net.core.rmem_max = 8388608' '  = net.ipv4.tcp_rmem = 4096 131072 33554432' '  ! vm.min_free_kbytes = 262144   live: 45056' '  ! vm.compaction_proactiveness = 0   live: unknown')"
check "the count at the end"              "$(said '18 files in .*: 1 as they are here, 4 to compare, 13 not here$')" "1"
check "a config that is not TOML"         "$(byhand; echo 'x = = 1' >"$B/opt/fd/c.toml"; render --out "$OUT"; cmp_line '  could not be compared')" "$(printf '0\n1')"
byhand; mkdir -p "$FD_ROOT/v26.11.4" "$B/opt/fd2"; cp "$B/opt/fd/c.toml" "$B/opt/fd2/c.toml"; echo 'x = 1' >"$FD_ROOT/v26.11.4/config.toml"
printf '[Service]\nExecStart=\nExecStart=/opt/fd2/firedancer run --config %s\n' "$B/opt/fd2/c.toml" >"$FD_UNIT_DIR/firebam.service.d/20.conf"; render --out "$OUT" >/dev/null
check "the config the service runs with, its last drop-in's" "$(cmp_line "CONFIG    $FD_ROOT/v26.11.4/config.toml, here $B/opt/fd2/c.toml")" "1"
box mlx5_core; mkdir -p "$FD_ROOT/v26.11.4"; echo 'x = 1' >"$FD_ROOT/v26.11.4/config.toml"; render --out "$OUT" >/dev/null
check "no service that runs it: the config of that name" "$(cmp_line "CONFIG    $FD_ROOT/v26.11.4/config.toml, here $FD_ROOT/v26.11.4/config.toml")" "1"

echo "== FireBAM's own resolv.conf =="
R="$FD_ROOT/v26.11.4/resolv.conf"; U="$FD_UNIT_DIR/solana.service"
box mlx5_core; stub; check "systemd-resolved's stub: rc" "$(render --out "$OUT")" "0"
check "  one file more"                   "$(files)" "$(more /opt/firebam/v26.11.4/resolv.conf)"
check "  FireBAM's copy"                  "$(sed 1d "$OUT/files$R")" "$(printf '%s\n' 'nameserver 127.0.0.53' 'options edns0 trust-ad timeout:15 attempts:3')"
check "  the unit binds it, and configure runs through nsenter" "$(grep -cxF "BindReadOnlyPaths=$R:/etc/resolv.conf" "$OUT/files$U")|$(grep -c "^ExecStartPre=+/usr/bin/nsenter --mount=/proc/1/ns/mnt -- $FD_ROOT/v26.11.4/bin/firedancer configure init " "$OUT/files$U")" "1|1"
check "  a box without it: not here"      "$(cmp_line "NOT HERE  $R")" "1"
box mlx5_core; stub; check "  no nsenter here: the unit is rendered all the same, naming it (only phase 6 asks)" "$(export FD_NSENTER="$WORK/none"; render --out "$OUT")|$(grep -c 'not rendered: solana.service' "$WORK/said")|$(grep -c "^ExecStartPre=+$WORK/none --mount=/proc/1/ns/mnt -- " "$OUT/files$U")" "0|0|1"
box mlx5_core; render --out "$OUT" >/dev/null; cp "$OUT/files$U" "$U"; rm -rf "$OUT"; stub; render --out "$OUT" >/dev/null
check "  the unit of an install before it: it differs, and how" "$(cmp_line "DIFFERS   $U, here $U")|$(grep -cE '^  -ExecStartPre=\+/usr/bin/nsenter --mount=/proc/1/ns/mnt -- .*/firedancer configure init ' "$OUT/compare.txt")|$(grep -cE '^  \+ExecStartPre=[^+].*/firedancer configure init ' "$OUT/compare.txt")|$(cmp_line "  -BindReadOnlyPaths=$R:/etc/resolv.conf")" "1|1|1|1"
box mlx5_core; stub; mkdir -p "$(dirname "$R")"; printf '%s\n' '# by hand' 'nameserver 127.0.0.53' 'options edns0 trust-ad' >"$R"; render --out "$OUT" >/dev/null
check "  one of the box's own: it differs, and how" "$(cmp_line "DIFFERS   $R, here $R")|$(cmp_line '  -options edns0 trust-ad timeout:15 attempts:3')|$(cmp_line '  +options edns0 trust-ad')" "1|1|1"
cp "$OUT/files$R" "$R"; rm -rf "$OUT"; render --out "$OUT" >/dev/null
check "  the copy it would write: the same" "$(cmp_line "SAME      $R, here $R")" "1"
box mlx5_core; mkdir -p "$(dirname "$R")"; printf 'nameserver 127.0.0.53\n' >"$R"; render --out "$OUT" >/dev/null
check "no stub: neither rendered nor compared" "$(grep -c 'resolv' "$OUT/compare.txt")|$(find "$OUT/files" -name resolv.conf | wc -l | tr -d ' ')" "0|0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
