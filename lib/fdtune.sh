#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdtune.sh   (CLIENT=firebam: the kernel and the CPUs)
# Phase 2: sysctl, the governor, the housekeeping CPUs. And in phase 6 the kernel
# command line: which CPUs Firedancer's tiles have to themselves, and the huge
# pages it needs. On the Agave path phase 2 writes it;
# here it waits until the binary has said how many pages (fdcfg.sh).
#
# Requires: common.sh, tuning.sh (the topology and the GRUB helpers), fd.sh and
# fdpreflight.sh sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDTUNE_SOURCED:-}" ]] && return 0
_DEEPLOY_FDTUNE_SOURCED=1

FD_PANIC_SECONDS=30               # a kernel panic reboots the box after this long; Ubuntu's 0 leaves it hanging

# --- which CPUs --------------------------------------------------------------
# CPU 0 and its SMT sibling are for everything but the tiles: Firedancer's own
# default keeps them off that core ([layout] blocklist_cores = "0h"). All the
# others are isolated, those no tile runs on included. Isolating only the CPUs
# with a tile would leave the idle sibling of a busy tile open, and Firedancer
# puts its floating tiles on the CPUs that are neither isolated nor a tile's
# (src/disco/topo/fd_cpu_topo.c 227-262 at 6805ad35).
_fd_hk_cpus() { _expand_list "$(_cpu_siblings 0)" | sort -n | _compress_ranges; }
_fd_iso_cpus() {                                  # <the housekeeping CPUs> -> every other CPU online
    local c hk; hk=" $(_expand_list "$1" | tr '\n' ' ')"
    for c in $(_expand_list "$(cat "${CPU_SYSFS_ROOT:-/sys/devices/system/cpu}/online" 2>/dev/null || true)"); do
        [[ "$hk" == *" $c "* ]] || echo "$c"
    done | sort -n | _compress_ranges
}

# --- the kernel command line -------------------------------------------------
# The keys above the Agave path's (TUNING_MANAGED_GRUB_KEYS) that a FireBAM box's
# line is cleared of before they go on again. There they may be the operator's own.
FD_GRUB_KEYS=(hugepagesz hugepages panic)

_fd_grub_params() {                               # <isolated> <housekeeping> <1 GiB pages>
    printf 'isolcpus=domain,managed_irq,%s nohz_full=%s rcu_nocbs=%s irqaffinity=%s hugepagesz=1G hugepages=%s panic=%s nvme_core.default_ps_max_latency_us=0' \
        "$1" "$1" "$1" "$2" "$3" "$FD_PANIC_SECONDS"
    if [[ "$(_fd_cpuinfo vendor_id)" == AuthenticAMD ]]; then printf ' amd_pstate=passive'; fi
}

_fd_grub_strip() {                                # <cmdline> -> without what DeePloy manages on a FireBAM box
    local token out=""
    for token in $(_grub_strip_managed "$1"); do
        _disk_in_list "${token%%=*}" "${FD_GRUB_KEYS[@]}" || out="${out:+$out }$token"
    done
    printf '%s' "$out"
}

_fd_grub_env() { grub-editenv list 2>/dev/null || true; }      # mockable

# An entry chosen for one boot only would boot instead of the line about to be written.
# DeePloy never sets one: with /boot on a software RAID, GRUB cannot clear it, and it
# stays for every boot after.
_fd_grub_gate() {                                 # <grub file>
    local def
    if _fd_grub_env | grep '^next_entry=.' >/dev/null; then
        fail "Refusing: GRUB has an entry set for the next boot only (next_entry), which would boot instead of the one this phase writes. Clear it with 'grub-editenv - unset next_entry', then run again."
    fi
    def=$(sed -n 's/^GRUB_DEFAULT=//p' "$1" 2>/dev/null | tail -n 1 | tr -d "\"'" || true)
    if [[ -n "$def" && "$def" != 0 ]]; then warn "GRUB_DEFAULT=${def}: the next boot may take another entry than the first. The check after the reboot will tell, and FireBAM does not start without these parameters."; fi
}

# What grub-mkconfig made of it: the entry that boots is the first one of grub.cfg.
# It has to hold every parameter, and each key once: GRUB_CMDLINE_LINUX, or a drop-in
# of grub.d, can put a second isolcpus= beside ours. Prints the names of the
# parameters, never the line: a provider's token can be on it.
_fd_grub_read_back() {                            # <parameters>
    local cfg line token missing="" twice=""
    cfg=$(_grub_generated_cfg) || fail "Refusing: update-grub ran, but no grub.cfg was found (in /boot/grub, /boot/grub2 or the ESP), so what the next boot will get is not known."
    line=$(awk '$1 == "linux" || $1 == "linuxefi" {print; exit}' "$cfg" 2>/dev/null || true)
    [[ -n "$line" ]] || fail "Refusing: ${cfg} has no entry that boots Linux, so what the next boot will get is not known."
    for token in $1; do
        [[ " $line " == *" $token "* ]] || missing+=" ${token%%=*}"
        [[ "$(awk -v k="${token%%=*}=" '{n = 0; for (i = 1; i <= NF; i++) if (index($i, k) == 1) n++; print n}' <<<"$line")" -le 1 ]] || twice+=" ${token%%=*}"
    done
    [[ -z "$missing" ]] || fail "Refusing: the first entry of ${cfg} does not carry what DeePloy wrote:${missing}. $(_grub_clobber_hint) Not rebooting without them."
    [[ -z "$twice" ]] || fail "Refusing: the first entry of ${cfg} carries these twice:${twice}. Something besides GRUB_CMDLINE_LINUX_DEFAULT sets them too — look in GRUB_CMDLINE_LINUX and ${GRUB_D_DIR:-/etc/default/grub.d}. Not rebooting on a line that contradicts itself."
    ok "Verified in ${cfg}: the first entry carries every parameter"
}

# Does the running kernel have them already?
_fd_grub_live() {                                 # <parameters>
    local token line; line=" $(_install_read_cmdline | tr '\n' ' ')"
    for token in $1; do [[ "$line" == *" $token "* ]] || return 1; done
}

fd_grub() {
    local grub="${GRUB_FILE:-/etc/default/grub}" hk hk_list iso pages params kept c
    step "The kernel command line: CPUs and huge pages"
    hk=$(_fd_hk_cpus); iso=$(_fd_iso_cpus "$hk"); pages=$(state_get fd_hugepages "")
    if is_dry_run && [[ -z "$pages" ]]; then info "${C_DIM}[dry-run]${C_NC} would write the kernel command line once FireBAM has said how many huge pages it needs"; return 0; fi
    [[ -n "$hk" && -n "$iso" ]] || fail "could not read the CPUs, so none can be set aside"
    [[ "$pages" =~ ^[0-9]+$ ]]  || fail "how many huge pages FireBAM needs is not recorded"
    hk_list=" $(_expand_list "$hk" | tr '\n' ' ')"
    for c in $(_expand_list "$(state_get fd_tile_cpus "")"); do
        if [[ "$hk_list" == *" $c "* ]]; then
            fail "Refusing: FireBAM would run a tile on CPU ${c}, one of those left for everything else (${hk}). This is not a layout DeePloy knows."
        fi
    done
    params=$(_fd_grub_params "$iso" "$hk" "$pages")
    info "for FireBAM's tiles alone:   CPUs ${iso}"
    info "for everything else:         CPUs ${hk}"
    info "1 GiB huge pages:            ${pages}"

    _fd_grub_gate "$grub"
    backup_file "$grub"
    kept=$(_fd_grub_strip "$(_grub_current_cmdline "$grub")")
    if [[ -n "$kept" ]]; then info "$(wc -w <<<"$kept" | tr -d ' ') parameter(s) that were on the line stay"; fi
    _grub_write_cmdline "$grub" "GRUB_CMDLINE_LINUX_DEFAULT=\"${kept:+$kept }$params\""
    run update-grub
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would read the generated grub.cfg back"; else _fd_grub_read_back "$params"; fi

    state_set fd_hk        "$hk"
    state_set fd_iso       "$iso"
    state_set isolated_set "$iso"                 # what the check after the reboot compares with
    state_set irqaffinity  "$hk"
    if _fd_grub_live "$params"; then
        ok "The running kernel has these parameters already: no reboot is needed for them"
        return 0
    fi
    state_set reboot_required 1
    state_clear reboot_done                       # an earlier reboot was for another line
    state_clear reboot_pending
    ok "GRUB updated — reboot required to apply the kernel parameters"
}

# --- phase 2 -----------------------------------------------------------------
FD_SYSCTL_FILE="${FD_SYSCTL_FILE:-/etc/sysctl.d/90-deeploy-firebam.conf}"
FD_HK_SCRIPT="${FD_HK_SCRIPT:-$FD_SBIN/deeploy-fd-hk.sh}"
FD_HK_UNIT="${FD_HK_UNIT:-$FD_UNIT_DIR/deeploy-fd-hk.service}"

# These four and no other. What Firedancer's own configure stages set (the sysctl one,
# and hugetlbfs) is theirs.
fd_sysctl_text() {
    cat <<'EOT'
# Written by DeePloy for FireBAM. What Firedancer sets itself at every start is not here.

# The connections to BAM and the block engine ask for large receive buffers, and the
# kernel cuts them down to this without a word.
net.core.rmem_max = 8388608
# A snapshot comes over one connection: with Ubuntu's own window, a round trip of 64 ms
# held it at 32 MB a second.
net.ipv4.tcp_rmem = 4096 131072 33554432
# Memory for packets is taken inside an interrupt, where there is no waiting for it.
vm.min_free_kbytes = 262144
# No compaction in the background: it would run on the few CPUs left for everything
# but Firedancer's tiles, and Firedancer compacts the memory itself when it starts.
vm.compaction_proactiveness = 0
EOT
}
fd_sysctl() {
    step "sysctl for FireBAM"
    write_file "$FD_SYSCTL_FILE" "$(fd_sysctl_text)"$'\n' 0644
    apply_sysctl_file "$FD_SYSCTL_FILE"
    ok "sysctl applied (${FD_SYSCTL_FILE})"
}

# The governor: at every boot the cpufrequtils script sets the one its file names;
# now, here. A box can show no cpufreq driver at all: its firmware sets the clock.
fd_governor() {
    local f n=0 bad=0
    step "CPU governor: performance"
    _tuning_write_cpufreq_governor "${CPUFREQ_DEFAULT_FILE:-/etc/default/cpufrequtils}"
    for f in "${CPU_SYSFS_ROOT:-/sys/devices/system/cpu}"/cpu[0-9]*/cpufreq/scaling_governor; do
        [[ -e "$f" ]] || continue
        n=$((n + 1))
        is_dry_run && continue
        echo performance >"$f" 2>/dev/null || true
        if [[ "$(cat "$f" 2>/dev/null || true)" != performance ]]; then bad=$((bad + 1)); fi
    done
    if (( n == 0 )); then info "the kernel shows no cpufreq driver here: there is no governor to set"
    elif (( bad > 0 )); then warn "${bad} of ${n} CPUs did not take the governor performance"
    else ok "governor performance on ${n} CPUs, now and at every boot"; fi
}

# The housekeeping CPUs at boot (share/deeploy-fd-hk.sh). solana.service does not
# require it: if it fails, FireBAM still starts.
fd_hk_unit_text() {                               # <the housekeeping CPUs>
    cat <<EOT
[Unit]
Description=Housekeeping CPUs of a FireBAM box: no C6, kswapd and kcompactd on them (DeePloy)
After=systemd-modules-load.service
Before=solana.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=${FD_HK_SCRIPT} ${1}

[Install]
WantedBy=multi-user.target
EOT
}
fd_hk_unit() {
    local hk; hk=$(_fd_hk_cpus)
    step "Housekeeping CPUs ${hk}"
    [[ -n "$hk" ]] || fail "could not read the CPUs, so none can be set aside"
    fd_share deeploy-fd-hk.sh
    write_file "$FD_HK_SCRIPT" "$_FD_SCRIPT" 0755
    write_file "$FD_HK_UNIT" "$(fd_hk_unit_text "$hk")"$'\n' 0644
    run systemctl daemon-reload
    run systemctl enable deeploy-fd-hk.service
    ok "deeploy-fd-hk.service will run at every boot, before FireBAM"
}

fd_tuning_run() {
    require_root
    fd_sysctl
    fd_governor
    fd_hk_unit
    info "The kernel command line is written in phase 6, when FireBAM has said how many huge pages it needs."
}
