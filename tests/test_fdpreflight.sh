#!/usr/bin/env bash
# Self-contained tests for lib/fdpreflight.sh (CLIENT=firebam, phase 0): no root,
# no network, no such hardware. Every probe is a mock or a fixture.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never
unset CLIENT ACCOUNTS_DISK BAM_URL

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
# run <function> [arg]... — its counters and tier: "hard/warn/tier"; what it said is in $WORK/out
run_pf() { _PF_HARD=0; _PF_WARN=0; _FD_TIER=1; _FD_TIER2=(); "$@" >"$WORK/out" 2>&1; printf '%s/%s/%s' "$_PF_HARD" "$_PF_WARN" "$_FD_TIER"; }
said() { grep -c -- "$1" "$WORK/out"; }

echo "== the CPU: which build it takes =="
ICE="fpu $FD_ISA_ICELAKE avx512_fp16 amx_tile"
ZEN4="fpu $FD_ISA_ZEN4 sse4a"
cpu() {                                           # <vendor> <family> <model> <flags>: the CPU fixture
    printf 'processor\t: 0\nvendor_id\t: %s\ncpu family\t: %s\nmodel\t\t: %s\nmodel name\t: A CPU\nflags\t\t: %s\n\nprocessor\t: 1\nvendor_id\t: Other\ncpu family\t: 1\nmodel\t\t: 1\n' "$@" >"$WORK/cpuinfo"
    PROC_CPUINFO="$WORK/cpuinfo"
}
without() { local f kept=""; for f in $2; do [[ "$f" == "$1" ]] || kept="$kept $f"; done; printf '%s' "$kept"; }
target() { cpu "$@"; _fd_cpu_target; printf '%s tier %s, missing [%s]' "${_FD_TARGET:-none}" "$_FD_TARGET_TIER" "$(_fd_isa_missing "$_FD_TARGET_ISA")"; }
check "Intel with the whole Ice Lake set -> icelake, proven"      "$(target GenuineIntel 6 173 "$ICE")" "linux_gcc_icelake tier 1, missing []"
check "Intel without avx512ifma -> x86_64, not run here"          "$(target GenuineIntel 6 106 "$(without avx512ifma "$ICE")")" "linux_gcc_x86_64 tier 2, missing []"
check "Intel without avx2 -> x86_64, and avx2 is missing"         "$(target GenuineIntel 6 62 "$(without avx2 "fpu $FD_ISA_X86_64")")" "linux_gcc_x86_64 tier 2, missing [avx2]"
check "AMD family 25 with avx512f -> zen4, proven"                "$(target AuthenticAMD 25 17 "$ZEN4")" "linux_gcc_zen4 tier 1, missing []"
check "AMD family 25 with avx512f but no avx512_bf16 -> missing"  "$(target AuthenticAMD 25 17 "$(without avx512_bf16 "$ZEN4")")" "linux_gcc_zen4 tier 1, missing [avx512_bf16]"
check "AMD family 25 without avx512f -> zen3, not run here"       "$(target AuthenticAMD 25 1 "fpu $FD_ISA_ZEN3")" "linux_gcc_zen3 tier 2, missing []"
check "AMD family 26 (Zen 5) -> zen4, not run here"               "$(target AuthenticAMD 26 2 "$ZEN4 avx_vnni")" "linux_gcc_zen4 tier 2, missing []"
check "AMD family 23 model 49 (Zen 2) -> zen2, not run here"      "$(target AuthenticAMD 23 49 "fpu $FD_ISA_ZEN2")" "linux_gcc_zen2 tier 2, missing []"
check "  model 48 is the first of them"                           "$(target AuthenticAMD 23 48 "fpu $FD_ISA_ZEN2")" "linux_gcc_zen2 tier 2, missing []"
check "AMD family 23 model 47 (Zen+ and before) -> none"         "$(target AuthenticAMD 23 47 "fpu $FD_ISA_ZEN2")" "none tier 3, missing []"
check "another vendor -> none"                                    "$(target HygonGenuine 24 2 "$ZEN4")" "none tier 3, missing []"
check "the instruction lists: 12, 19, 21, 33 and 34 names" \
    "$(for l in "$FD_ISA_X86_64" "$FD_ISA_ZEN2" "$FD_ISA_ZEN3" "$FD_ISA_ICELAKE" "$FD_ISA_ZEN4"; do tr ' ' '\n' <<<"$l" | sort -u | grep -c .; done | tr '\n' ' ')" "12 19 21 33 34 "

echo "== the CPU: cores, threads, NUMA =="
topo() {                                          # <dir> <cores> <threads per core> <layout: far|near>
    local d="$WORK/$1" c t n=$2 k=$3 sib; rm -rf "$d"; mkdir -p "$d"
    printf '0-%d\n' $((n * k - 1)) >"$d/online"
    for ((c = 0; c < n * k; c++)); do
        mkdir -p "$d/cpu$c/topology"
        if (( k == 1 )); then sib=$c
        elif [[ "$4" == far ]]; then sib="$((c % n)),$((c % n + n))"; else sib="$((c / 2 * 2))-$((c / 2 * 2 + 1))"; fi
        printf '%s\n' "$sib" >"$d/cpu$c/topology/thread_siblings_list"
    done
    CPU_SYSFS_ROOT="$d"
}
nodes() { rm -rf "$WORK/node"; mkdir -p "$WORK/node"; local i; for ((i = 0; i < $1; i++)); do mkdir "$WORK/node/node$i"; done; NODE_SYSFS_ROOT="$WORK/node"; }
shape() { topo "$@"; _fd_topology; printf '%s/%s/%s' "$_FD_CORES" "$_FD_THREADS" "$_FD_SMT"; }
check "24 cores, siblings n and n+24"       "$(shape t24 24 2 far)" "24/48/yes"
check "24 cores, siblings side by side"     "$(shape t24n 24 2 near)" "24/48/no"
check "32 cores, siblings n and n+32"       "$(shape t32 32 2 far)" "32/64/yes"
check "24 cores, no SMT"                    "$(shape t24s 24 1 far)" "24/24/no"
check "no list of online CPUs"              "$(CPU_SYSFS_ROOT="$WORK/none"; _fd_topology; printf '%s/%s/%s' "$_FD_CORES" "$_FD_THREADS" "$_FD_SMT")" "0/0/no"
cpu AuthenticAMD 25 17 "$ZEN4"
pf_cpu() { nodes "$1"; topo tt "$2" "$3" "$4"; run_pf _fd_pf_cpu; }          # <nodes> <cores> <threads per core> <layout>
check "one node, 24 cores n/n+24, Zen 4 -> tier 1, nothing to say"  "$(pf_cpu 1 24 2 far)" "0/0/1"
check "  the target is recorded"                                   "$(state_get fd_target '<none>')" "linux_gcc_zen4"
check "24 cores numbered side by side -> tier 2"                    "$(pf_cpu 1 24 2 near)" "0/1/2"
check "32 cores -> tier 2"                                          "$(pf_cpu 1 32 2 far)" "0/1/2"
check "24 cores without SMT -> tier 2"                              "$(pf_cpu 1 24 1 far)" "0/1/2"
check "16 cores -> tier 3"                                          "$(pf_cpu 1 16 2 far)|$(said '16 physical cores')" "1/0/3|1"
check "two NUMA nodes -> tier 3"                                    "$(pf_cpu 2 24 2 far)|$(said '2 NUMA nodes')" "1/0/3|1"
check "no NUMA nodes to count -> a warning"                         "$(pf_cpu 0 24 2 far)" "0/1/1"
cpu AuthenticAMD 25 17 "$(without gfni "$ZEN4")"
check "Zen 4 without gfni -> tier 3, and it names gfni"             "$(pf_cpu 1 24 2 far)|$(said 'does not have: gfni ')" "1/0/3|1"
cpu GenuineIntel 6 62 "fpu avx"
check "no AVX2 -> tier 3"                                           "$(pf_cpu 1 24 2 far)" "1/0/3"
cpu HygonGenuine 24 2 "$ZEN4"
check "a CPU with no target -> tier 3"                              "$(pf_cpu 1 24 2 far)|$(said 'no FireBAM build target for this CPU (HygonGenuine, family 24, model 2)')" "1/0/3|1"
cpu AuthenticAMD 26 2 "$ZEN4"
check "Zen 5 and 32 cores -> tier 2, both for the question"         "$(pf_cpu 1 32 2 far)" "0/2/2"

echo "== memory =="
mem() { printf 'MemTotal:       %d kB\n' $(($1 * 1048576 + 1000)) >"$WORK/meminfo"; PROC_MEMINFO="$WORK/meminfo" run_pf _fd_pf_memory; }
check "377 GiB -> tier 1"           "$(mem 377)" "0/0/1"
check "251 GiB -> tier 1"           "$(mem 251)" "0/0/1"
check "250 GiB -> tier 2: 90 left"  "$(mem 250)|$(said 'about 90 GiB of it outside')" "0/1/2|1"
check "224 GiB -> tier 2: 64 left"  "$(mem 224)|$(said 'about 64 GiB of it outside')" "0/1/2|1"
check "223 GiB -> tier 3: 63 left"  "$(mem 223)|$(said 'about 63 GiB for everything else')" "1/0/3|1"
check "no MemTotal -> tier 3"       "$(PROC_MEMINFO="$WORK/nothing" run_pf _fd_pf_memory)" "1/0/3"
check "spare pages: 2 below 300 GiB, 5 from there" "$(_fd_spare_pages 299)|$(_fd_spare_pages 300)" "2|5"

echo "== disks =="
ACCOUNTS_MOUNT=/mnt/accounts LEDGER_MOUNT=/mnt/ledger
MOUNTED=""; _disk_is_mounted() { [[ " $MOUNTED " == *" $1 "* ]]; }
_disk_scan_raid() { _DISK_DATA_ARRAY=$ARRAY; _DISK_RAID0_VOL=$RAID0; }
_disk_classify()  { _DISK_ELIGIBLE=(); local d; for d in $ELIGIBLE; do _DISK_ELIGIBLE+=("$d"); done; }
_disk_size_bytes() { case "$1" in */nvme0n1) echo "$SIZE0" ;; */nvme1n1) echo "$SIZE1" ;; */odd) echo "" ;; *) echo 100000000000 ;; esac; }
ARRAY="" RAID0="" ELIGIBLE="nvme0n1 nvme1n1" SIZE0=1920383410176 SIZE1=1920383410176
check "two NVMe of 1.9 TB"                              "$(run_pf _fd_pf_disks)|$(said '1920 GB for the accounts')" "0/0/1|1"
ELIGIBLE="nvme0n1"
check "one NVMe -> tier 3"                              "$(run_pf _fd_pf_disks)" "1/0/3"
ARRAY="md0 raid0 nvme0n1 nvme1n1"; check "a data RAID of NVMe -> goes on" "$(run_pf _fd_pf_disks)" "0/0/1"; ARRAY=""
RAID0="md0 0";  check "a RAID0 volume apart from the system -> goes on"   "$(run_pf _fd_pf_disks)" "0/0/1"
RAID0="md0 1";  check "the RAID0 volume carries / -> tier 3"              "$(run_pf _fd_pf_disks)" "1/0/3"; RAID0=""
MOUNTED="/mnt/accounts /mnt/ledger"; ELIGIBLE=""
check "no free disk, both data mounts there (a re-run) -> goes on"        "$(run_pf _fd_pf_disks)" "0/0/1"
MOUNTED="/mnt/accounts"; check "one data mount only -> tier 3"            "$(run_pf _fd_pf_disks)" "1/0/3"; MOUNTED=""
ELIGIBLE="nvme0n1 nvme1n1"
for s in 699:1/0/1 700:0/1/1 999:0/1/1 1000:0/0/1; do
    SIZE0=$(( ${s%%:*} * 1000000000 )) SIZE1=500000000000
    check "the larger disk has ${s%%:*} GB"  "$(run_pf _fd_pf_disks)" "${s#*:}"
done
SIZE0=1920383410176 SIZE1=600000000000
check "ACCOUNTS_DISK names the small one -> refused"    "$(ACCOUNTS_DISK=/dev/nvme1n1 run_pf _fd_pf_disks)|$(said '/dev/nvme1n1 has 600 GB')" "1/0/1|1"
check "ACCOUNTS_DISK names the large one -> goes on"    "$(ACCOUNTS_DISK=/dev/nvme0n1 run_pf _fd_pf_disks)" "0/0/1"
check "a size that cannot be read -> a warning"         "$(run_pf _fd_accounts_disk_gate /dev/odd)" "0/1/1"

echo "== network =="
NET_SYSFS_ROOT="$WORK/net"; AUX_SYSFS_ROOT="$WORK/aux"
ip() { case "$*" in *"route show default"*) [[ -n "$NIC" ]] && echo "default via 192.0.2.1 dev $NIC proto static" ;; *"addr show dev $NIC") [[ -n "$ADDR" ]] && echo "2: $NIC    inet $ADDR/24 brd 1.2.3.255 scope global $NIC" ;; esac; return 0; }
ethtool() { printf 'driver: x\nfirmware-version: 4.20 0x8001a1b2\n'; }
nic() {                                           # <driver>: a card in the fixture
    NIC=enp1s0; rm -rf "$WORK/net" "$WORK/drivers" "$WORK/aux"; mkdir -p "$WORK/net/$NIC" "$WORK/drivers/$1" "$WORK/pci/0000:17:00.0" "$WORK/aux"
    rm -f "$WORK/pci/0000:17:00.0/driver"; ln -s "$WORK/drivers/$1" "$WORK/pci/0000:17:00.0/driver"; ln -s "$WORK/pci/0000:17:00.0" "$WORK/net/$NIC/device"
}
ADDR=1.2.3.4; LOG=""; _fd_kernel_log() { printf '%s\n' "$LOG"; }
for d in mlx5_core bnxt_en; do nic $d; check "driver $d -> tier 1" "$(run_pf _fd_pf_nic)|$(state_get nic_driver)|$(state_get fd_nic)" "0/0/1|$d|enp1s0"; done
for d in i40e ixgbe;        do nic $d; check "driver $d -> tier 2" "$(run_pf _fd_pf_nic)" "0/1/2"; done
for d in virtio_net e1000e tg3; do nic $d; check "driver $d -> tier 3" "$(run_pf _fd_pf_nic)" "1/0/3"; done
nic mlx5_core; rm "$WORK/net/$NIC/device"; check "a driver that cannot be read -> tier 3" "$(run_pf _fd_pf_nic)|$(said 'driver unknown')" "1/0/3|1"
nic mlx5_core; mkdir "$WORK/net/$NIC/bonding"; check "a bond -> tier 3"        "$(run_pf _fd_pf_nic)|$(said 'part of a bond')" "1/0/3|1"
nic mlx5_core; ln -s ../bond0 "$WORK/net/$NIC/master"; mkdir "$WORK/net/bond0"; check "a card in a bond -> tier 3" "$(run_pf _fd_pf_nic)" "1/0/3"
nic mlx5_core; NIC=""; check "no default route -> tier 3"                      "$(run_pf _fd_pf_nic)" "1/0/3"
nic mlx5_core; ADDR="";          check "no IPv4 address -> refused"            "$(run_pf _fd_pf_nic)|$(said 'no IPv4')" "1/0/1|1"
nic mlx5_core; ADDR=10.1.2.3;    check "a private IPv4 address -> refused"     "$(run_pf _fd_pf_nic)|$(said 'private IPv4')" "1/0/1|1"
check "  and no address is printed"                                           "$(said '10\.1\.2\.3')" "0"
ADDR=1.2.3.4
pub() { _fd_ip4_public "$1" && echo public || echo private; }
for a in 1.2.3.4 100.63.255.1 100.128.0.1 169.253.1.1 172.15.0.1 172.32.0.1 192.167.1.1 192.0.1.1 198.17.0.1 198.20.0.1 203.0.112.1 239.255.255.255; do check "$a is public" "$(pub $a)" "public"; done
for a in 0.1.2.3 10.0.0.1 127.0.0.1 100.64.0.1 100.127.255.254 169.254.1.1 172.16.0.1 172.31.255.1 192.168.1.1 192.0.2.1 192.0.0.1 192.88.99.1 198.18.0.1 198.19.255.1 198.51.100.1 203.0.113.7 240.0.0.1 nonsense ""; do check "'$a' is not" "$(pub "$a")" "private"; done
nic ice
LOG="ice 0000:17:00.0: The DDP package was successfully loaded: ICE OS Default Package version 1.3.36.0"
check "ice with its DDP package -> tier 1"              "$(run_pf _fd_pf_nic)|$(said 'firmware 4.20 0x8001a1b2')|$(said 'ice has its DDP package')" "0/0/1|1|1"
LOG="ice 0000:17:00.0: Package download failed. Advanced features disabled - Device now in Safe Mode"
check "ice in Safe Mode -> refused"                     "$(run_pf _fd_pf_nic)" "1/0/1"
LOG="ice 0000:98:00.0: Package download failed. Advanced features disabled - Device now in Safe Mode"
check "another card in Safe Mode -> this one is unknown: a warning" "$(run_pf _fd_pf_nic)" "0/1/1"
LOG=""; check "the log says nothing -> a warning"       "$(run_pf _fd_pf_nic)" "0/1/1"
LOG="ice 0000:17:00.0: The DDP package was successfully loaded"
check "no irdma: not a word of it"                      "$(run_pf _fd_pf_nic)|$(said irdma)" "0/0/1|0"
mkdir -p "$WORK/aux/ice.roce.0/driver"
check "irdma bound: it says phase 6 blacklists it"      "$(run_pf _fd_pf_nic)|$(said 'phase 6 blacklists it')" "0/0/1|1"

echo "== kernel =="
for k in 6.8.0-151-generic:0/0/1 6.8.0-155-generic:0/0/1 6.8.0-150-generic:0/1/1 6.8.0-87-generic:0/1/1 6.11.0-155-generic:0/1/1 6.8.10-155-generic:0/1/1 :0/1/1; do
    eval "uname() { echo '${k%%:*}'; }"; check "kernel '${k%%:*}'" "$(run_pf _fd_pf_kernel)" "${k#*:}"
done

echo "== the way to BAM =="
region_ping() { printf '0%%|%s|0.1' "$RTT"; printf '%s\n' "$1" >"$WORK/pinged"; }
state_clear suggested_bam_url
RTT=8.0; check "no BAM node yet -> not measured"        "$(run_pf _fd_pf_bam)|$(said 'was not measured')" "0/0/1|1"
state_set suggested_bam_url http://near.example.invalid
for r in 8.0:0/0/1 27.9:0/0/1 28.0:0/1/1 31.2:0/1/1 999999:0/1/1; do RTT=${r%%:*}; check "$RTT ms" "$(run_pf _fd_pf_bam)" "${r#*:}"; done
check "the host that was pinged"                        "$(cat "$WORK/pinged")" "near.example.invalid"
RTT=8.0; BAM_URL=http://far.example.invalid:50055 run_pf _fd_pf_bam >/dev/null
check "BAM_URL wins, its port is not part of the host"  "$(cat "$WORK/pinged")" "far.example.invalid"

echo "== an Agave box is refused =="
SOLANA_SERVICE="$WORK/solana.service"; rm -f "$SOLANA_SERVICE"
check "no unit -> goes on"                              "$(run_pf _fd_pf_no_agave)" "0/0/1"
printf '[Service]\nExecStart=%s\n' "$WORK/validator.sh" >"$SOLANA_SERVICE"; printf '#!/bin/bash\nexec agave-validator --identity x\n' >"$WORK/validator.sh"
check "its script starts agave-validator -> refused"    "$(run_pf _fd_pf_no_agave)" "1/0/1"
printf '[Service]\nExecStart=/root/bin/agave-validator --identity x\n' >"$SOLANA_SERVICE"
check "it starts agave-validator itself -> refused"     "$(run_pf _fd_pf_no_agave)" "1/0/1"
printf '[Service]\nExecStart=/opt/firebam/v26.11.3/bin/firedancer run --config x\n' >"$SOLANA_SERVICE"
check "a FireBAM unit (a re-run) -> goes on"            "$(run_pf _fd_pf_no_agave)" "0/0/1"

echo "== phase 0 as a whole =="
# Every check it makes is stubbed, the list taken from the function itself; then one at a time says what the case needs.
stubs=$(sed -n '/^fd_preflight_run()/,/^}/p' "$ROOT/lib/fdpreflight.sh" | grep -oE '^    _(fd_pf|pf_check)_[a-z_]+' | tr -d ' ')
check "its checks, in this order" "$(tr '\n' ' ' <<<"$stubs")" "_pf_check_checkout _pf_check_self_executable _pf_check_tools _pf_check_platform _pf_check_grub_dropins _fd_pf_no_agave _fd_pf_mev _fd_pf_kernel _fd_pf_cpu _fd_pf_memory _pf_check_storage _fd_pf_disks _fd_pf_nic _pf_check_time _pf_check_cluster _pf_check_region _fd_pf_bam _pf_check_ports _pf_check_bandwidth _pf_check_existing "
REAL_MEV=$(declare -f _fd_pf_mev)
for f in $stubs; do eval "${f}() { :; }"; done
require_root() { :; }
REPLY_YES=1; ASKED="$WORK/asked"; require_yes() { printf '%s\n' "$1" >>"$ASKED"; return $((1 - REPLY_YES)); }
phase0() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; : >"$ASKED"; ( CLIENT=firebam _PF_HARD=7 _FD_TIER=3; preflight_run ) >"$WORK/out" 2>&1; printf '%s|asked %s|client %s|tier %s' "$?" "$(grep -c . "$ASKED")" "$(state_get client -)" "$(state_get fd_tier -)"; }
check "all in tier 1 -> no question, recorded"          "$(phase0)" "0|asked 0|client firebam|tier 1"
eval "$REAL_MEV"
NOT_MEV='is not for a FireBAM box: FireBAM works with BAM. Set MEV_MODE="bam".'
check "MEV_MODE=relayer -> refused here, before a disk is erased" "$(MEV_MODE=relayer phase0)|$(said "\[FAIL\] MEV_MODE=relayer $NOT_MEV\$")|$(said 'found 1 blocking issue')" "1|asked 0|client -|tier -|1|1"
check "  and anything else that is not bam"             "$(MEV_MODE=BAM phase0)|$(said "\[FAIL\] MEV_MODE=BAM $NOT_MEV\$")" "1|asked 0|client -|tier -|1"
check "  bam -> goes on"                                "$(MEV_MODE=bam phase0)|$(said MEV_MODE)" "0|asked 0|client firebam|tier 1|0"
check "  empty -> goes on: bam is the default"          "$(MEV_MODE='' phase0)|$(said MEV_MODE)" "0|asked 0|client firebam|tier 1|0"
check "  a dry run refuses it too"                      "$( (DRY_RUN=1; MEV_MODE=relayer phase0) )|$(said "\[FAIL\] MEV_MODE=relayer")" "1|asked 0|client -|tier -|1"
_fd_pf_nic() { _fd_tier2 "enp1s0, driver i40e"; }
check "one in tier 2, 'yes' -> recorded"                "$(phase0)|$(said 'enp1s0, driver i40e$')" "0|asked 1|client firebam|tier 2|1"
REPLY_YES=0
check "one in tier 2, not 'yes' -> stops, nothing recorded" "$(phase0)" "1|asked 1|client -|tier -"
REPLY_YES=1; _fd_pf_memory() { _fd_tier3 "RAM 128 GiB"; }
check "one in tier 3 -> stops, no question"             "$(phase0)" "1|asked 0|client -|tier -"
check "an Agave box's phase 0 makes none of these checks" "$( ( CLIENT=jito; fd_preflight_run() { echo FD; }; _pf_check_checkout() { echo AGAVE; exit 0; }; rm -f "$DEEPLOY_STATE_DIR"/state.d/*; preflight_run ) 2>&1)" "AGAVE"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
