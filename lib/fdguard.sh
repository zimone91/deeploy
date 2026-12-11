#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdguard.sh   (CLIENT=firebam, phase 6: the start guard)
# deeploy-fd-guard.service runs share/deeploy-fd-guard.sh before every start of
# solana.service; what that does, and why, stands at the head of that script.
#
# How it comes before every start, systemd's own restarts too: solana.service
# wants the guard (the [Install] section), the guard is ordered before it, and a
# oneshot without RemainAfterExit is inactive again as soon as it is done. So
# every start job of solana.service starts the guard once more and waits for it.
# Wanted, never required: a guard that fails, or that is killed at its 10
# seconds, keeps nothing from starting.
#
# Requires: common.sh, config.sh (the types of the values), keys.sh and fd.sh
# sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDGUARD_SOURCED:-}" ]] && return 0
_DEEPLOY_FDGUARD_SOURCED=1

FD_GUARD_SCRIPT="${FD_GUARD_SCRIPT:-$FD_SBIN/deeploy-fd-guard.sh}"
FD_GUARD_SERVICE="${FD_GUARD_SERVICE:-$FD_UNIT_DIR/deeploy-fd-guard.service}"

# The two files as text, for the install below and for a run that only shows them.
fd_guard_text() { cat "$FD_SHARE/deeploy-fd-guard.sh"; }

# The unit gives the script its three values: the pubkey phase 5 recorded, the
# data directory and the config. Returns 1 when one of them is missing or not of
# its type.
fd_guard_unit_text() {
    local key base config bad=""
    key=$(state_get sync_pubkey "")
    base=$(state_get fd_base "${LEDGER_MOUNT:-/mnt/ledger}/firedancer")
    config=$(state_get fd_config "$(fd_config)")
    _cfg_validate_type pubkey "$key"    || bad+=" sync_pubkey"
    _cfg_validate_type path   "$base"   || bad+=" fd_base"
    _cfg_validate_type path   "$config" || bad+=" fd_config"
    if [[ -n "$bad" ]]; then warn "deeploy-fd-guard.service: missing or malformed in the state:${bad}"; return 1; fi
    cat <<EOF
# Written by DeePloy. Run before every start of solana.service, the automatic
# ones too. solana.service wants this unit and does not require it: its failure
# or its time limit never stops Firedancer's start.
[Unit]
Description=DeePloy start guard: what Firedancer needs to start again on the sync identity
Before=solana.service
# The vote history lies on a data disk mounted with nofail, which
# local-fs.target does not wait for at boot.
RequiresMountsFor=${base}
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=${FD_GUARD_SCRIPT} ${key} ${base} ${config}
TimeoutStartSec=10
TimeoutStartFailureMode=kill

[Install]
WantedBy=solana.service
EOF
}

fd_guard_install() {
    local script unit
    step "The start guard (deeploy-fd-guard.service)"
    [[ -s "$FD_SHARE/deeploy-fd-guard.sh" ]] || fail "${FD_SHARE}/deeploy-fd-guard.sh is missing: this is not a whole DeePloy checkout"
    unit=$(fd_guard_unit_text) || fail "the start guard was not written: see above"
    python3 -I -c 'import tomllib' 2>/dev/null \
        || warn "python3 here is missing or older than 3.11, and the start guard reads Firedancer's config with it: it will do nothing, and after a crash on the staked identity Firedancer will not come back by itself"
    script=$(fd_guard_text)
    write_file "$FD_GUARD_SCRIPT" "$script"$'\n' 0755
    write_file "$FD_GUARD_SERVICE" "$unit"$'\n' 0644
    run systemctl daemon-reload
    run systemctl enable deeploy-fd-guard.service
    ok "The start guard runs before every start of solana.service"
}
