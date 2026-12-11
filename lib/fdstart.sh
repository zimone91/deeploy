#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdstart.sh   (CLIENT=firebam: from the reboot to a running node)
# The gate after the install's reboot: did the box come up with what phase 6
# asked for? A line that fails names itself, and FireBAM is not started.
#
# Requires: common.sh, deeploy.sh's readers of the running kernel, fd.sh,
# fdpreflight.sh, fdtune.sh and verify.sh sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDSTART_SOURCED:-}" ]] && return 0
_DEEPLOY_FDSTART_SOURCED=1

# --- the gate ----------------------------------------------------------------
# Every way to phase 8 comes through it: the resume after the reboot, a resume by
# hand and 'install --only 8'.
_FD_GATE_BAD=0
_fd_gate_bad() { _FD_GATE_BAD=$((_FD_GATE_BAD + 1)); printf '%s  [FAIL]%s %s\n' "$C_RED" "$C_NC" "$*" >&2; _log FAIL "$*"; }

_fd_rings_now() {                                 # <interface> -> "<rx> <tx>", or nothing
    # ethtool prints the maximums, then the current settings: the last RX:/TX: win
    ethtool -g "$1" 2>/dev/null | awk '$1 == "RX:" {rx = $2} $1 == "TX:" {tx = $2}
        END {if (rx ~ /^[0-9]+$/ && tx ~ /^[0-9]+$/) print rx, tx}' || true
}
_fd_gate_rings() {                                # <interface>
    local want have; want=$(state_get fd_rings ""); have=$(_fd_rings_now "$1")
    if [[ -z "$want" ]]; then _fd_gate_bad "the rings $1 should have are not recorded: run phase 6 again"
    elif [[ "$have" != "$want" ]]; then _fd_gate_bad "the rings of $1 are ${have:-unreadable}, not ${want}: see 'systemctl status deeploy-fd-nic.service'"
    else ok "the rings of $1: ${have}"; fi
}

_fd_gate_kernel() {
    local iso hk pages line token missing="" have
    iso=$(state_get fd_iso ""); hk=$(state_get fd_hk ""); pages=$(state_get fd_hugepages "")
    if [[ -z "$iso" || -z "$hk" || -z "$pages" ]]; then _fd_gate_bad "what the kernel should have been started with is not recorded: run phase 6 again"; return 0; fi
    line=" $(_install_read_cmdline | tr '\n' ' ')"
    for token in $(_fd_grub_params "$iso" "$hk" "$pages"); do
        [[ "$line" == *" $token "* ]] || missing+=" ${token%%=*}"
    done
    if [[ -n "$missing" ]]; then _fd_gate_bad "the kernel was started without what phase 6 wrote:${missing}. Reboot; if it stays, run phase 6 again and look at what it says of grub.cfg"
    else ok "the kernel was started with every parameter of phase 6"; fi
    have=$(_install_read_isolated || true)
    if [[ "$have" == "$iso" ]]; then ok "the CPUs of FireBAM's tiles are isolated: ${have}"; else _fd_gate_bad "the isolated CPUs are '${have:-none}', not ${iso}"; fi
    have=$(cat "${HUGEPAGES_1G:-/sys/kernel/mm/hugepages/hugepages-1048576kB/nr_hugepages}" 2>/dev/null || true)
    if [[ "$have" == "$pages" ]]; then ok "${have} huge pages of 1 GiB"; else _fd_gate_bad "${have:-no} huge pages of 1 GiB, not ${pages}: the kernel could not set aside the memory"; fi
}

_fd_gate_nic() {
    local nic; nic=$(fd_nic)
    case "$(state_get nic_driver "")" in
        ice)
            if [[ -d "${MODULE_SYSFS_ROOT:-/sys/module}/irdma" ]] || compgen -G "${AUX_SYSFS_ROOT:-/sys/bus/auxiliary/devices}/ice.roce.*/driver" >/dev/null 2>&1; then
                _fd_gate_bad "irdma is loaded: while it is bound to ${nic}, Firedancer cannot set the card's channels. See ${FD_IRDMA_CONF:-/etc/modprobe.d/91-deeploy-no-irdma.conf}, then reboot — do not unload it by hand"
            else ok "irdma is not loaded"; fi
            _fd_gate_rings "$nic" ;;
        bnxt_en)
            _fd_gate_rings "$nic"
            if [[ "$(ethtool -k "$nic" 2>/dev/null | awk '$1 == "generic-receive-offload:" {print $2; exit}' || true)" == off ]]; then ok "GRO is off on ${nic}"
            else _fd_gate_bad "GRO is not off on ${nic}: see 'systemctl status deeploy-fd-nic.service'"; fi ;;
    esac
}

fd_reboot_gate() {
    step "Did the box come up with what FireBAM needs?"
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would check the kernel command line, the isolated CPUs, the huge pages and the network card"; return 0; fi
    _FD_GATE_BAD=0
    _fd_gate_kernel
    _fd_gate_nic
    # An unattended run does not repeat a first start that went badly (fd_first_start).
    if [[ "$(state_get fd_first_start "")" == armed ]] && ! is_interactive; then
        _fd_gate_bad "the first start of FireBAM did not end well last time (see 'journalctl -u solana.service'): start it at a terminal, with '${DEEPLOY_CMD} install --only 8'"
    fi
    (( _FD_GATE_BAD == 0 )) || fail "FireBAM is not started: ${_FD_GATE_BAD} of the checks above failed."
    ok "The box is as phase 6 left it"
}
