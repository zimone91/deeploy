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

[[ -n "${_DEEPLOY_FD_SOURCED:-}" ]] && return 0
_DEEPLOY_FD_SOURCED=1

_fd_not_yet() { fail "CLIENT=firebam: ${1} is not written yet"; }

fd_preflight_run()    { _fd_not_yet "phase 0 (Preflight)"; }
fd_base_run()         { _fd_not_yet "phase 1 (Base)"; }
fd_tuning_run()       { _fd_not_yet "phase 2 (Tuning)"; }
fd_check_tag()        { _fd_not_yet "the check of the FireBAM tag before the disks are erased"; }
fd_disk_run()         { _fd_not_yet "phase 3 (Disk)"; }
fd_toolchain_run()    { _fd_not_yet "phase 4 (Toolchain)"; }
fd_keys_run()         { _fd_not_yet "phase 5 (Keys)"; }
fd_validatorcfg_run() { _fd_not_yet "phase 6 (ValidatorConfig)"; }
fd_nic_run()          { _fd_not_yet "phase 6 (the NIC)"; }
fd_start_run()        { _fd_not_yet "phase 8 (Start)"; }
fd_verify_run()       { _fd_not_yet "verify"; }
fd_upgrade_run()      { _fd_not_yet "upgrade"; }
