#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdbase.sh   (CLIENT=firebam, phases 1, 3 and 5)
# Phase 1 is the Agave path's, plus the user Firedancer drops its privileges to.
# Phase 3 is the Agave path's too, with two differences: no layout on the system
# volume, and Firedancer's own data directories on the data disks. Phase 5 makes the
# same unstaked identity.
#
# Requires: common.sh, base.sh, timesync.sh, disk.sh, keys.sh, fdpreflight.sh and
# fd.sh sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDBASE_SOURCED:-}" ]] && return 0
_DEEPLOY_FDBASE_SOURCED=1

# --- phase 1 -----------------------------------------------------------------
# The user of the config. Firedancer starts as root and drops to it, and it stops
# on any command with a config, 'mem' included, while the user does not exist
# (src/app/shared/fd_config.c 323 at 6805ad35). A system user: no password, no
# login, no home.
fd_user() {
    local uid
    uid=$(id -u "$FD_USER" 2>/dev/null || true)
    if [[ -z "$uid" ]]; then
        run useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$FD_USER"
        ok "user ${FD_USER} made: a system user without a login"
        return 0
    fi
    [[ "$uid" != 0 ]] || fail "Refusing: the user ${FD_USER} is root (uid 0), and Firedancer drops its privileges to that user. Rename or remove it, then run again."
    ok "user ${FD_USER} is already there"
}

# Ubuntu upgrades packages by itself every night, kernels among them: the next reboot
# would then start another kernel than the one FireBAM was installed under. Off, before
# anything else in this phase: such a run also holds apt's lock.
FD_APT_FILE="${FD_APT_FILE:-/etc/apt/apt.conf.d/99deeploy-firebam}"
fd_no_unattended_upgrades() {
    step "No unattended upgrades"
    write_file "$FD_APT_FILE" '// Written by DeePloy: on a FireBAM box packages are upgraded by hand, at a planned time.
APT::Periodic::Unattended-Upgrade "0";
' 0644
    ok "unattended upgrades are off (${FD_APT_FILE})"
}

# After a key move the staked key is in Firedancer's memory, and a core file would
# put it on the disk. apport turns core files on at every boot (it sets both values
# below), so it goes off; solana.service sets LimitCORE=0 besides.
FD_CORE_SYSCTL="${FD_CORE_SYSCTL:-/etc/sysctl.d/91-deeploy-no-core-dumps.conf}"
fd_no_core_dumps() {
    step "No core dumps"
    if systemctl cat apport.service >/dev/null 2>&1; then run systemctl disable --now apport.service; fi
    write_file "$FD_CORE_SYSCTL" '# Written by DeePloy: no core dumps. The memory of a validator holds its identity key.
kernel.core_pattern = core
fs.suid_dumpable = 0
' 0644
    apply_sysctl_file "$FD_CORE_SYSCTL"
    ok "apport is off, and core dumps of privileged processes with it"
}

fd_base_run() {
    require_root
    fd_no_unattended_upgrades
    _base_resolve_config
    base_needrestart
    # The package's boot script runs as it is installed, and sets ondemand without this file.
    _tuning_write_cpufreq_governor "${CPUFREQ_DEFAULT_FILE:-/etc/default/cpufrequtils}"
    base_packages
    base_time || true                             # it says itself what went wrong; the clock never ends the phase
    base_ssh_port
    base_firewall
    fd_no_core_dumps
    fd_user
}

# --- phase 3 -----------------------------------------------------------------
# Where FireBAM's data goes, by the layout: sets _FD_BASE (the vote history, the
# shreds, the log), _FD_SNAPSHOTS and _FD_ACCOUNTS. Returns 1 for a layout it has
# no place for. /root is closed to Firedancer's user, so nothing goes there.
_fd_data_paths() {                                # <layout>
    case "$1" in
        two-nvme)    _FD_BASE="$LEDGER_MOUNT/firedancer"; _FD_ACCOUNTS="$ACCOUNTS_MOUNT/firedancer/accounts.db" ;;
        raid-volume) _FD_BASE="$DATA_MOUNT/firedancer";   _FD_ACCOUNTS="$DATA_MOUNT/firedancer/accounts.db" ;;
        *)           return 1 ;;
    esac
    _FD_SNAPSHOTS="$_FD_BASE/snapshots"
}

# The directories, after the data disks are mounted. The snapshots one has to be
# 0700 exactly: Firedancer's configure stage refuses any other mode
# (src/app/shared/commands/configure/snapshots.c 21, configure.c 87-92 at 6805ad35).
fd_data_dirs() {
    local layout; layout=$(state_get disk_layout "")
    _fd_data_paths "$layout" || fail "Refusing: the disk layout '${layout:-none}' has no place for FireBAM's data"
    step "FireBAM's data directories"
    fd_user                                       # phase 3 may run without phase 1 (--only 3)
    run install -d -o "$FD_USER" -g "$FD_USER" -m 0750 "$_FD_BASE"
    run install -d -o "$FD_USER" -g "$FD_USER" -m 0750 "$(dirname "$_FD_ACCOUNTS")"
    run install -d -o "$FD_USER" -g "$FD_USER" -m 0700 "$_FD_SNAPSHOTS"
    state_set fd_base      "$_FD_BASE"
    state_set fd_snapshots "$_FD_SNAPSHOTS"
    state_set fd_accounts  "$_FD_ACCOUNTS"
    ok "FireBAM's data: ${_FD_BASE}, snapshots in ${_FD_SNAPSHOTS}, accounts in ${_FD_ACCOUNTS}"
}

# The size of what was picked for the accounts, before anything is erased.
_fd_disk_size_gate() {                            # <device>
    _PF_HARD=0
    _fd_accounts_disk_gate "$1"
    (( _PF_HARD == 0 )) || fail "Refusing: ${1} is too small for FireBAM's accounts database (above). Nothing was erased."
}

fd_disk_run() {
    require_root
    if ! _disk_adopt_existing_layout; then        # a re-run is a different question
        _fd_disks_possible || fail "Refusing: FireBAM's user cannot enter /root, so its data needs a volume of its own, and there are not two eligible NVMe disks or a data RAID array here. Nothing was changed. Attach the data disks and run again."
        _disk_resolve
        case "$DISK_LAYOUT" in
            two-nvme)
                _fd_disk_size_gate "$ACCOUNTS_DISK"
                _disk_two_nvme ;;
            raid-volume)
                [[ -n "${_DISK_RAID_MOUNT:-}" ]] || fail "Refusing: /dev/${_DISK_RAID_MD} carries the system, and FireBAM's data needs a volume of its own. Nothing was changed."
                _fd_disk_size_gate "/dev/${_DISK_RAID_MD}"
                _disk_raid_volume ;;
            *)  fail "Refusing: the layout '${DISK_LAYOUT}' puts the data on the system volume, and FireBAM's user cannot enter /root. Nothing was changed." ;;
        esac
    fi
    fd_data_dirs
}

# --- phase 5 -----------------------------------------------------------------
# The Agave path's: the unstaked sync identity, made by solana-keygen as root, in a
# root-owned 0600 file. Not by 'firedancer keys new': as root it drops to FD_USER
# first, which cannot write under /root. Firedancer reads the file while it is still
# root. Its pubkey is recorded: the start guard goes by it.
fd_keys_run() {
    local pubkey
    require_root
    keys_resolve_config
    keys_config_cli
    keys_generate
    keys_validate
    pubkey=$(_keys_pubkey "$SYNC_IDENTITY")
    if is_dry_run && [[ -z "$pubkey" ]]; then pubkey=11111111111111111111111111111111; fi      # no key is made in a dry run, and phase 6 goes by its pubkey
    state_set sync_pubkey "$pubkey"
    if declare -F dz_keypair_check_soft >/dev/null 2>&1; then dz_keypair_check_soft; fi
    step "The staked key"
    fd_print_key_move
}
