#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fd.sh   (CLIENT=firebam: what a FireBAM box does in each phase)
# The function that starts a phase begins with one line,
#     client_is_fd && { fd_<phase>_run; return; }
# and below that line the Agave path knows nothing of FireBAM
# (tests/test_agave_golden.sh). The other end of those lines is here.
#
# Requires: common.sh sourced.
# ============================================================================

# The names below are for the other FireBAM modules, which the linter does not see
# from here:
# shellcheck disable=SC2034
[[ -n "${_DEEPLOY_FD_SOURCED:-}" ]] && return 0
_DEEPLOY_FD_SOURCED=1

# --- names every FireBAM module uses ------------------------------------------
FD_USER="firedancer"                              # the user Firedancer drops its privileges to
FD_ROOT="${FD_ROOT:-/opt/firebam}"                # under it: <tag>/bin/firedancer and <tag>/config.toml
FD_SHARE="${DEEPLOY_SHARE_DIR:-${DEEPLOY_DIR:-.}/share}"   # scripts that go on the box as they are
FD_SBIN="${FD_SBIN:-/usr/local/sbin}"             # where they go
FD_UNIT_DIR="${FD_UNIT_DIR:-/etc/systemd/system}"

fd_tag()    { state_get firebam_tag "${FIREBAM_TAG:-$DEEPLOY_PIN_FIREBAM_TAG}"; }   # the one phase 4 built, once it has
fd_dir()    { printf '%s/%s' "$FD_ROOT" "$(fd_tag)"; }
fd_bin()    { printf '%s/bin/firedancer' "$(fd_dir)"; }
fd_config() { printf '%s/config.toml' "$(fd_dir)"; }
fd_nic()    { state_get fd_nic ""; }              # the card the default route goes out of (phase 0)

_fd_not_yet() { fail "CLIENT=firebam: ${1} is not written yet"; }

fd_base_run()         { _fd_not_yet "phase 1 (Base)"; }
fd_tuning_run()       { _fd_not_yet "phase 2 (Tuning)"; }
fd_disk_run()         { _fd_not_yet "phase 3 (Disk)"; }
fd_keys_run()         { _fd_not_yet "phase 5 (Keys)"; }
fd_validatorcfg_run() { _fd_not_yet "phase 6 (ValidatorConfig)"; }
fd_nic_run()          { _fd_not_yet "phase 6 (the NIC)"; }
fd_start_run()        { _fd_not_yet "phase 8 (Start)"; }
fd_verify_run()       { _fd_not_yet "verify"; }
fd_upgrade_run()      { _fd_not_yet "upgrade"; }
