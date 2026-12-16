#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdpreflight.sh   (CLIENT=firebam, phase 0)
# Can this box run FireBAM, and has anyone run it on such a box? Read-only, like
# lib/preflight.sh. Each item of the hardware is in one of three tiers:
#   1  FireBAM has run on it under stake: nothing is asked.
#   2  Firedancer supports it, but nobody who wrote this has run it there: a
#      warning for each item, then one typed 'yes' for all of them.
#   3  refused: below Firedancer's documented minimum, or a layout DeePloy's
#      arithmetic does not cover.
#
# Requires: common.sh, constants.sh, preflight.sh, tuning.sh (the topology), disk.sh
# (the disks) and region.sh sourced. Every path it reads can be pointed at a fixture.
# ============================================================================

[[ -n "${_DEEPLOY_FDPREFLIGHT_SOURCED:-}" ]] && return 0
_DEEPLOY_FDPREFLIGHT_SOURCED=1

# The instruction sets each build target's -march turns on in gcc 13, as /proc/cpuinfo
# names them. A binary built for a set this CPU lacks dies of an illegal instruction;
# Firedancer itself only warns of the opposite (src/app/shared/commands/run/run.c
# 1007-1018 at 6805ad35: a CPU with AVX-512 and a binary without it). Phase 4 asks the
# compiler itself once the source is there.
FD_ISA_X86_64="sse4_2 avx avx2 fma f16c bmi1 bmi2 abm popcnt movbe pclmulqdq rdrand"
FD_ISA_ZEN2="$FD_ISA_X86_64 adx aes sha_ni rdseed clflushopt clwb xsavec"
FD_ISA_ZEN3="$FD_ISA_ZEN2 vaes vpclmulqdq"
FD_ISA_ICELAKE="$FD_ISA_ZEN3 gfni avx512f avx512cd avx512bw avx512dq avx512vl avx512_vnni avx512vbmi avx512_vbmi2 avx512_bitalg avx512_vpopcntdq avx512ifma"
FD_ISA_ZEN4="$FD_ISA_ICELAKE avx512_bf16"

# Network drivers: run under stake here; and in Firedancer's list of well-tested
# ones (its book, getting-started.md) but not run here.
FD_NIC_PROVEN=(ice mlx5_core bnxt_en)
FD_NIC_TESTED=(i40e ixgbe)

FD_MIN_CORES=24                   # Firedancer's documented minimum, in physical cores
FD_PROVEN_RAM_GIB=251             # the smallest box FireBAM has run on
# What 'firedancer mem' asked for on every box so far, with the config phase 6
# writes: 151 pages of 1 GiB and 3532 of 2 MiB. Phase 6 asks it again and decides.
FD_USUAL_PAGES_1G=151
FD_USUAL_PAGES_2M=3532
FD_MIN_NORMAL_GIB=64              # memory left outside the huge pages: below it, refused
FD_MIN_ACCOUNTS_GB=700            # the accounts database took 618 GB on one mainnet validator (2026-12-11); below this, refused
FD_LOW_ACCOUNTS_GB=1000           # below this, a warning
FD_BAM_RTT_WARN_MS=28             # BAM checks a limit of 30 ms at every login
FD_KERNEL_SERIES="6.8.0"          # Ubuntu 24.04's own kernel
FD_KERNEL_ABI=151

# --- tiers -------------------------------------------------------------------
_FD_TIER=1
_FD_TIER2=()                      # what is in tier 2, for the question
_fd_tier1() { pf_ok "$* (tier 1: FireBAM has run under stake on such a box)"; }
_fd_tier2() { if (( _FD_TIER < 2 )); then _FD_TIER=2; fi; _FD_TIER2+=("$*"); pf_warn "$* (tier 2: Firedancer supports it, but we have not run FireBAM on it)"; }
_fd_tier3() { _FD_TIER=3; pf_bad "$* (tier 3: refused)"; }

# --- an Agave box? -----------------------------------------------------------
# The record says which client this box has (deeploy_client_check); a box set up by
# hand has no record, so solana.service is read too.
_fd_pf_no_agave() {
    local unit="${SOLANA_SERVICE:-/etc/systemd/system/solana.service}" script
    [[ -f "$unit" ]] || return 0
    script=$(awk -F= '$1 == "ExecStart" {sub(/^[^=]*=/, ""); sub(/ .*/, ""); print; exit}' "$unit" 2>/dev/null || true)
    if [[ -n "$script" ]] && { [[ "$script" == */agave-validator ]] || grep -qsI 'agave-validator' "$script"; }; then
        pf_bad "${unit} starts agave-validator: this box runs Agave. DeePloy does not move a box from one client to the other — reinstall the OS for FireBAM."
    fi
    return 0
}

# --- deeploy.conf ------------------------------------------------------------
# FireBAM takes its blocks from BAM. Why this MEV_MODE is not for it; nothing when it is.
# Asked here, before phase 3 erases a disk, and again by phase 6, which writes the config:
# deeploy.conf can change between the two.
fd_mev_problem() {
    [[ "${MEV_MODE:-bam}" == bam ]] || printf '%s' "MEV_MODE=${MEV_MODE} is not for a FireBAM box: FireBAM works with BAM. Set MEV_MODE=\"bam\"."
}
_fd_pf_mev() {
    local why; why=$(fd_mev_problem)
    if [[ -n "$why" ]]; then pf_bad "$why"; fi
}

# --- kernel ------------------------------------------------------------------
_fd_pf_kernel() {
    local k abi=""
    k=$(uname -r 2>/dev/null || true)
    [[ "$k" =~ ^${FD_KERNEL_SERIES//./\\.}-([0-9]+)- ]] && abi="${BASH_REMATCH[1]}"
    if [[ -z "$abi" ]]; then pf_warn "kernel ${k:-unknown}: FireBAM has run here on Ubuntu 24.04's ${FD_KERNEL_SERIES} kernels"
    elif (( 10#$abi < FD_KERNEL_ABI )); then pf_warn "kernel ${k} is older than ${FD_KERNEL_SERIES}-${FD_KERNEL_ABI}, and lacks security fixes: update it"
    else pf_ok "kernel ${k}"; fi
}

# --- CPU ---------------------------------------------------------------------
_fd_cpuinfo() { awk -F': *' -v k="$1" '{n = $1; gsub(/[ \t]+$/, "", n)} n == k {print $2; exit}' "${PROC_CPUINFO:-/proc/cpuinfo}" 2>/dev/null || true; }
_fd_isa_missing() {                               # <flags wanted> -> the ones this CPU lacks, space-separated
    local have f out=""
    have=" $(_fd_cpuinfo flags) "
    for f in $1; do [[ "$have" == *" $f "* ]] || out="${out:+$out }$f"; done
    printf '%s' "$out"
}
# Which build this CPU takes: sets _FD_TARGET (empty: none), _FD_TARGET_ISA and
# _FD_TARGET_TIER, _FD_TARGET_WHY.
_fd_cpu_target() {
    local vendor family model
    vendor=$(_fd_cpuinfo vendor_id); family=$(_fd_cpuinfo 'cpu family'); model=$(_fd_cpuinfo model)
    _FD_TARGET=""; _FD_TARGET_ISA=""; _FD_TARGET_TIER=3; _FD_TARGET_WHY="no FireBAM build target for this CPU (${vendor:-unknown vendor}, family ${family:-?}, model ${model:-?})"
    case "$vendor" in
        GenuineIntel)
            if [[ -z "$(_fd_isa_missing "$FD_ISA_ICELAKE")" ]]; then
                _FD_TARGET=linux_gcc_icelake _FD_TARGET_ISA=$FD_ISA_ICELAKE _FD_TARGET_TIER=1 _FD_TARGET_WHY="Intel with Ice Lake server's AVX-512"
            else
                _FD_TARGET=linux_gcc_x86_64 _FD_TARGET_ISA=$FD_ISA_X86_64 _FD_TARGET_TIER=2 _FD_TARGET_WHY="Intel without Ice Lake server's AVX-512"
            fi ;;
        AuthenticAMD)
            case "$family" in
                26) _FD_TARGET=linux_gcc_zen4 _FD_TARGET_ISA=$FD_ISA_ZEN4 _FD_TARGET_TIER=2 _FD_TARGET_WHY="AMD Zen 5, built for Zen 4 (the Zen 5 target needs gcc 15; Ubuntu 24.04 has 13)" ;;
                25) if [[ -z "$(_fd_isa_missing avx512f)" ]]; then _FD_TARGET=linux_gcc_zen4 _FD_TARGET_ISA=$FD_ISA_ZEN4 _FD_TARGET_TIER=1 _FD_TARGET_WHY="AMD Zen 4"
                    else _FD_TARGET=linux_gcc_zen3 _FD_TARGET_ISA=$FD_ISA_ZEN3 _FD_TARGET_TIER=2 _FD_TARGET_WHY="AMD Zen 3"; fi ;;
                23) if [[ "$model" =~ ^[0-9]+$ ]] && (( model >= 48 )); then _FD_TARGET=linux_gcc_zen2 _FD_TARGET_ISA=$FD_ISA_ZEN2 _FD_TARGET_TIER=2 _FD_TARGET_WHY="AMD Zen 2"; fi ;;
            esac ;;
    esac
    return 0
}
# The CPUs: sets _FD_CORES (physical), _FD_THREADS (online), _FD_SMT (yes when every
# core n below _FD_CORES has the siblings n and n+_FD_CORES).
_fd_topology() {
    local online c sib
    online=$(cat "${CPU_SYSFS_ROOT:-/sys/devices/system/cpu}/online" 2>/dev/null || true)
    _FD_CORES=0; _FD_THREADS=0; _FD_SMT=no
    for c in $(_expand_list "$online"); do
        _FD_THREADS=$((_FD_THREADS + 1))
        if [[ "$(_cpu_primary "$c")" == "$c" ]]; then _FD_CORES=$((_FD_CORES + 1)); fi
    done
    (( _FD_CORES > 0 && _FD_THREADS == 2 * _FD_CORES )) || return 0
    for ((c = 0; c < _FD_CORES; c++)); do
        sib=$(_expand_list "$(_cpu_siblings "$c")" | sort -n | tr '\n' ' ')
        [[ "$sib" == "$c $((c + _FD_CORES)) " ]] || return 0
    done
    _FD_SMT=yes
}
_fd_pf_cpu() {
    local nodes missing name
    nodes=$(find "${NODE_SYSFS_ROOT:-/sys/devices/system/node}" -maxdepth 1 -name 'node[0-9]*' 2>/dev/null | wc -l | tr -d ' ')
    name=$(_fd_cpuinfo 'model name')
    info "CPU: ${name:-unknown}"
    if (( nodes == 0 )); then pf_warn "the NUMA nodes could not be counted: DeePloy counts huge pages and isolates CPUs for one"
    elif (( nodes > 1 )); then _fd_tier3 "${nodes} NUMA nodes: DeePloy counts huge pages and isolates CPUs for one"
    else _fd_tier1 "one NUMA node"; fi

    _fd_topology
    if (( _FD_CORES < FD_MIN_CORES )); then _fd_tier3 "${_FD_CORES} physical cores: Firedancer's documented minimum is ${FD_MIN_CORES}"
    elif (( _FD_CORES == 24 )) && [[ "$_FD_SMT" == yes ]]; then _fd_tier1 "24 cores, 48 threads, core n with n+24"
    else _fd_tier2 "${_FD_CORES} cores, ${_FD_THREADS} threads"; fi

    _fd_cpu_target
    if [[ -z "$_FD_TARGET" ]]; then _fd_tier3 "$_FD_TARGET_WHY"; return 0; fi
    missing=$(_fd_isa_missing "$_FD_TARGET_ISA")
    if [[ -n "$missing" ]]; then _fd_tier3 "${_FD_TARGET_WHY}: the target ${_FD_TARGET} needs instructions this CPU does not have: ${missing}"; return 0; fi
    state_set fd_target "$_FD_TARGET"
    "_fd_tier${_FD_TARGET_TIER}" "${_FD_TARGET_WHY}: the target is ${_FD_TARGET}"
}

# --- memory ------------------------------------------------------------------
# FireBAM keeps its state in huge pages reserved at boot; what is left is for the
# kernel, the page cache and everything else. An estimate: phase 6 asks the binary.
_fd_spare_pages() { if (( $1 < 300 )); then echo 2; else echo 5; fi; }      # <RAM in GiB> -> spare 1 GiB pages
_fd_normal_gib()  { echo $(( ($1 * 1024 - ($2 + $(_fd_spare_pages "$1")) * 1024 - $3 * 2) / 1024 )); }   # <RAM in GiB> <1 GiB pages> <2 MiB pages>
_fd_pf_memory() {
    local kb gib normal
    kb=$(awk '/^MemTotal:/{print $2; exit}' "${PROC_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)
    gib=$(( ${kb:-0} / 1048576 ))
    normal=$(_fd_normal_gib "$gib" "$FD_USUAL_PAGES_1G" "$FD_USUAL_PAGES_2M")
    if (( gib >= FD_PROVEN_RAM_GIB )); then _fd_tier1 "RAM ${gib} GiB"
    elif (( normal >= FD_MIN_NORMAL_GIB )); then _fd_tier2 "RAM ${gib} GiB, about ${normal} GiB of it outside the huge pages"
    else _fd_tier3 "RAM ${gib} GiB: FireBAM's huge pages would leave about ${normal} GiB for everything else, and it needs ${FD_MIN_NORMAL_GIB}"; fi
}

# --- disks -------------------------------------------------------------------
# FireBAM's user cannot enter /root, so its data cannot live on the system volume.
_fd_disks_possible() {                            # 0: the data can have a volume of its own
    if _disk_is_mounted "$ACCOUNTS_MOUNT" && _disk_is_mounted "$LEDGER_MOUNT"; then return 0; fi
    _disk_scan_raid
    _disk_classify
    (( ${#_DISK_ELIGIBLE[@]} >= 2 )) && return 0
    [[ -n "$_DISK_DATA_ARRAY" || "$_DISK_RAID0_VOL" == *" 0" ]]
}
# The size of the device the accounts go to: <device> -> refuses, warns or says ok.
# Phase 3 asks it again about the disk that was picked, before it erases anything.
_fd_accounts_disk_gate() {
    local dev=$1 bytes gb
    bytes=$(_disk_size_bytes "$dev" | tr -d ' ')
    [[ "$bytes" =~ ^[0-9]+$ ]] || { pf_warn "the size of ${dev} could not be read: FireBAM's accounts database needs ${FD_MIN_ACCOUNTS_GB} GB"; return 0; }
    gb=$(( bytes / 1000000000 ))
    if (( gb < FD_MIN_ACCOUNTS_GB )); then pf_bad "${dev} has ${gb} GB: FireBAM's accounts database needs ${FD_MIN_ACCOUNTS_GB} GB (on one mainnet validator it took 618 GB)"
    elif (( gb < FD_LOW_ACCOUNTS_GB )); then pf_warn "${dev} has ${gb} GB: enough for FireBAM's accounts database today (618 GB on one mainnet validator), without much room"
    else pf_ok "${dev} has ${gb} GB for the accounts"; fi
}
_fd_pf_disks() {
    local d best="" b max=0
    if ! _fd_disks_possible; then
        _fd_tier3 "no data disks: FireBAM needs two NVMe, or a data RAID array, apart from the system"
        return 0
    fi
    if [[ -n "${ACCOUNTS_DISK:-}" ]]; then _fd_accounts_disk_gate "$ACCOUNTS_DISK"; return 0; fi
    # None is picked yet, so the largest is asked about: if that one is too small, every one is.
    for d in ${_DISK_ELIGIBLE[@]+"${_DISK_ELIGIBLE[@]}"}; do
        b=$(_disk_size_bytes "/dev/$d" | tr -d ' ')
        if [[ "$b" =~ ^[0-9]+$ ]] && (( b > max )); then max=$b; best="/dev/$d"; fi
    done
    if [[ -n "$best" ]]; then _fd_accounts_disk_gate "$best"; fi
    return 0
}

# --- network -----------------------------------------------------------------
_fd_default_nic() { ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true; }
_fd_nic_driver()  { local l; l=$(readlink -f "${NET_SYSFS_ROOT:-/sys/class/net}/$1/device/driver" 2>/dev/null || true); printf '%s' "${l##*/}"; }
# The ranges Firedancer will not listen on on a live cluster (fd_ip4_addr_is_public,
# src/util/net/fd_ip4.h 244-264 at 6805ad35).
_fd_ip4_public() {
    local a b c d
    IFS=. read -r a b c d <<<"$1"
    [[ "$a$b$c$d" =~ ^[0-9]+$ ]] || return 1
    case "$a" in
        0|10|127) return 1 ;;
        100) (( b >= 64 && b <= 127 )) && return 1 ;;
        169) (( b == 254 )) && return 1 ;;
        172) (( b >= 16 && b <= 31 )) && return 1 ;;
        192) case "$b.$c" in 0.0|0.2|88.99|168.*) return 1 ;; esac ;;
        198) case "$b" in 18|19) return 1 ;; 51) (( c == 100 )) && return 1 ;; esac ;;
        203) [[ "$b.$c" == 0.113 ]] && return 1 ;;
    esac
    (( a < 240 ))
}
_fd_kernel_log() { journalctl -k -b --no-pager -q 2>/dev/null || dmesg 2>/dev/null || true; }
# ice without its DDP package runs in Safe Mode: one queue, and no channels to set.
_fd_pf_ice() {                                    # <interface>
    local bus log fw
    bus=$(readlink -f "${NET_SYSFS_ROOT:-/sys/class/net}/$1/device" 2>/dev/null || true); bus=${bus##*/}
    fw=$(ethtool -i "$1" 2>/dev/null | sed -n 's/^firmware-version: *//p' || true)
    info "$1: ice, firmware ${fw:-unknown}"
    log=$(_fd_kernel_log | grep -F "ice ${bus}" || true)
    if grep -qi 'safe mode' <<<"$log"; then
        pf_bad "$1: ice runs in Safe Mode, without its DDP package: one queue, and Firedancer cannot set the channels. Install linux-firmware and reboot."
    elif grep -q 'The DDP package was successfully loaded' <<<"$log"; then
        pf_ok "$1: ice has its DDP package"
    else
        pf_warn "$1: the kernel log does not say whether ice loaded its DDP package. Without it the card runs in Safe Mode and FireBAM does not start."
    fi
    # Bound to a RoCE device of the card, irdma keeps ice from changing its channels.
    if compgen -G "${AUX_SYSFS_ROOT:-/sys/bus/auxiliary/devices}/ice.roce.*/driver" >/dev/null 2>&1; then
        info "irdma is bound to the card's RoCE device: phase 6 blacklists it, and it goes away at the install's reboot"
    fi
    return 0
}
_fd_pf_nic() {
    local nic drv addr root="${NET_SYSFS_ROOT:-/sys/class/net}"
    nic=$(_fd_default_nic)
    if [[ -z "$nic" ]]; then _fd_tier3 "no interface carries the default route"; return 0; fi
    drv=$(_fd_nic_driver "$nic")
    state_set nic_driver "$drv"
    state_set fd_nic "$nic"
    if [[ -d "$root/$nic/bonding" || -e "$root/$nic/master" ]]; then _fd_tier3 "$nic is part of a bond"; return 0; fi
    if _disk_in_list "$drv" "${FD_NIC_PROVEN[@]}"; then _fd_tier1 "$nic, driver $drv"
    elif _disk_in_list "$drv" "${FD_NIC_TESTED[@]}"; then _fd_tier2 "$nic, driver $drv"
    else _fd_tier3 "$nic, driver ${drv:-unknown}: not one Firedancer lists as well-tested"; fi
    addr=$(ip -4 -o addr show dev "$nic" 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4; exit}' || true)
    if [[ -z "$addr" ]]; then pf_bad "$nic has no IPv4 address, and Firedancer needs one"
    elif ! _fd_ip4_public "$addr"; then pf_bad "$nic has a private IPv4 address: Firedancer refuses to start on one"
    else pf_ok "$nic has a public IPv4 address"; fi
    if [[ "$drv" == ice ]]; then _fd_pf_ice "$nic"; fi
    return 0
}

# --- the way to BAM ----------------------------------------------------------
_fd_pf_bam() {
    local url host rtt
    url="${BAM_URL:-$(state_get suggested_bam_url "")}"
    [[ -n "$url" ]] || { info "no BAM node is chosen yet, so the way to it was not measured"; return 0; }
    host=${url#*://}; host=${host%%[:/]*}
    rtt=$(region_ping "$host" | cut -d'|' -f2)
    if [[ "$rtt" == "$REGION_TIMEOUT_SENTINEL" ]]; then pf_warn "the BAM node ${host} did not answer a ping: BAM refuses a validator farther than 30 ms"
    elif (( ${rtt%%.*} >= FD_BAM_RTT_WARN_MS )); then pf_warn "the BAM node ${host} is ${rtt} ms away: BAM checks a limit of 30 ms at every login, and a validator 31 ms away was refused 13 times of 20. Another node may be closer."
    else pf_ok "the BAM node ${host} is ${rtt} ms away"; fi
}

# --- orchestrator ------------------------------------------------------------
fd_preflight_run() {
    require_root
    _PF_HARD=0; _PF_WARN=0; _FD_TIER=1; _FD_TIER2=()
    _pf_check_checkout
    _pf_check_self_executable
    _pf_check_tools
    _pf_check_platform
    _pf_check_grub_dropins
    _fd_pf_no_agave
    _fd_pf_mev
    _fd_pf_kernel
    _fd_pf_cpu
    _fd_pf_memory
    _pf_check_storage
    _fd_pf_disks
    _fd_pf_nic
    _pf_check_time
    _pf_check_cluster
    _pf_check_region
    _fd_pf_bam
    _pf_check_ports
    _pf_check_bandwidth
    _pf_check_existing
    echo ""
    info "Preflight: ${_PF_WARN} warning(s), ${_PF_HARD} blocking issue(s); hardware tier ${_FD_TIER}"
    if (( _PF_HARD > 0 )); then
        fail "Preflight found ${_PF_HARD} blocking issue(s) above — resolve and re-run"
    fi
    if (( _FD_TIER == 2 )); then
        warn "Firedancer supports this hardware, but FireBAM has not run on it under stake here:"
        local t; for t in "${_FD_TIER2[@]}"; do warn "  $t"; done
        require_yes "Install FireBAM on it all the same?" \
            || fail "Declined (or no terminal to ask on): FireBAM is not installed on hardware it has not run on without a typed 'yes'. Nothing was changed."
    fi
    state_set fd_tier "$_FD_TIER"
    state_set client firebam
    ok "Preflight passed"
}
