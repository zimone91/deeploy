#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdunit.sh   (CLIENT=firebam, phase 6: the unit and its log)
# solana.service, the name both clients have: needrestart's override, the start
# guard and everything that starts or asks after the validator go by it. Phase 6
# writes it and does not enable it. Phase 8 does that, after a first start that
# kept the network up.
#
# Requires: common.sh, disk.sh (the mounts) and fd.sh sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDUNIT_SOURCED:-}" ]] && return 0
_DEEPLOY_FDUNIT_SOURCED=1

# What Firedancer sets up on the box at every start, in its own order. Not "cpuset":
# it is for a box without isolcpus.
FD_CONFIGURE_STAGES="hugetlbfs sysctl ethtool-channels ethtool-offloads ethtool-loopback irq-balance irq-affinity kworkers nohz-full rcu-nocbs console snapshots"

fd_unit_file()      { printf '%s' "${SOLANA_SERVICE:-$FD_UNIT_DIR/solana.service}"; }
fd_logrotate_file() { printf '%s' "${LOGROTATE_FILE:-/etc/logrotate.d/solana}"; }

# The mounts FireBAM's data is on.
fd_mounts() {
    case "$(state_get disk_layout "")" in
        two-nvme)    printf '%s %s' "$LEDGER_MOUNT" "$ACCOUNTS_MOUNT" ;;
        raid-volume) printf '%s' "$DATA_MOUNT" ;;
    esac
}

# No User=: Firedancer needs root for what it sets up, and drops to its user by
# itself. No Nice=, no capabilities, no limits for the same reason. A start reads a
# snapshot for minutes, so a failed one is not repeated at once, and after three in
# an hour a person has to look.
fd_unit_text() {
    local FIREDANCER config
    FIREDANCER=$(fd_bin); config=$(fd_config)
    cat <<EOT
[Unit]
Description=FireBAM $(fd_tag), Solana mainnet validator (DeePloy)
Wants=network-online.target
After=network-online.target
RequiresMountsFor=$(fd_mounts)
StartLimitIntervalSec=3600
StartLimitBurst=3

[Service]
Type=simple
WorkingDirectory=/
ExecStartPre=${FIREDANCER} configure init ${FD_CONFIGURE_STAGES} --config ${config}
ExecStart=${FIREDANCER} run --config ${config}
Restart=on-failure
RestartSec=30
TimeoutStartSec=600
TimeoutStopSec=120
# No core files: the validator's memory holds its identity key.
LimitCORE=0

[Install]
WantedBy=multi-user.target
EOT
}

# Firedancer keeps its log open and appends to it, so the copy is taken and the file
# cut in place. It needs no signal, and ignores the one Agave's rotation sends.
fd_logrotate_text() {
    cat <<EOT
$(state_get fd_base "")/firedancer.log {
    daily
    rotate 7
    copytruncate
    compress
    delaycompress
    missingok
    notifempty
}
EOT
}

# What systemd made of the unit, drop-ins of others included: it has to be loaded, and
# to wait for the data mounts. systemd adds "/" for WorkingDirectory=.
_fd_unit_show() { systemctl show -p "$1" --value solana.service 2>/dev/null || true; }   # mockable
_fd_unit_read_back() {
    local want got
    [[ "$(_fd_unit_show LoadState)" == loaded ]] || fail "systemd did not load $(fd_unit_file): see 'systemctl status solana.service'"
    want=$( { echo /; fd_mounts | tr ' ' '\n'; } | grep . | sort -u | tr '\n' ' ')
    got=$( { echo /; _fd_unit_show RequiresMountsFor | tr ' ' '\n'; } | grep . | sort -u | tr '\n' ' ')
    [[ "$got" == "$want" ]] || fail "solana.service waits for the mounts ${got}, not for ${want}— something besides $(fd_unit_file) sets RequiresMountsFor"
}

fd_unit_install() {
    local unit; unit=$(fd_unit_file)
    step "solana.service: FireBAM"
    [[ -n "$(fd_mounts)" && -n "$(state_get fd_base "")" ]] || fail "FireBAM's data directories are not recorded (run phase 3 first)"
    write_file "$unit" "$(fd_unit_text)"$'\n' 0644
    write_file "$(fd_logrotate_file)" "$(fd_logrotate_text)"$'\n' 0644
    run systemctl daemon-reload
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would read the unit back from systemd"; return 0; fi
    _fd_unit_read_back
    ok "${unit} is written. It does not start at boot yet: phase 8 enables it, after a first start that went well."
    if systemctl is-active --quiet solana.service 2>/dev/null; then
        info "FireBAM is running, with what it was started with. The new unit and config count from its next start — a staked node: move the stake to the standby first."
    fi
}
