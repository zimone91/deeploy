#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fd.sh   (CLIENT=firebam: what a FireBAM box does in each phase)
# The function that starts a phase begins with one line,
#     client_is_fd && { fd_<phase>_run; return; }
# and below that line the Agave path knows nothing of FireBAM
# (tests/test_agave_golden.sh). The other ends of those lines are in lib/fd*.sh;
# here are the names they share.
#
# Requires: common.sh sourced.
# ============================================================================

# shellcheck disable=SC2034  # the names below are read by the other lib/fd*.sh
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

# The text of a script of share/, into _FD_SCRIPT. Not printed: inside $( ) the
# refusal would be lost, and an empty file would go on the box.
fd_share() {                                      # <name>
    [[ -s "$FD_SHARE/$1" ]] || fail "share/${1} is missing from this copy of DeePloy — unpack it again"
    _FD_SCRIPT=$(cat "$FD_SHARE/$1")$'\n'
}

_fd_not_yet() { fail "CLIENT=firebam: ${1} is not written yet"; }

fd_nic_run()          { _fd_not_yet "phase 6 (the NIC)"; }
fd_start_run()        { _fd_not_yet "phase 8 (Start)"; }
fd_verify_run()       { _fd_not_yet "verify"; }
fd_upgrade_run()      { _fd_not_yet "upgrade"; }
