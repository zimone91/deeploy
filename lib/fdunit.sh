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

# What the unit starts: its command, and the release in that, by the path. Nothing when there
# is no unit; no release when it starts something else.
_fd_unit_exec() { sed -n 's/^ExecStart *= *//p' "$(fd_unit_file)" 2>/dev/null | tail -n 1 || true; }
_fd_unit_tag() {
    local bin; bin=$(_fd_unit_exec); bin=${bin%% *}
    if [[ "$bin" == "$FD_ROOT"/*/bin/firedancer ]]; then bin=${bin#"$FD_ROOT/"}; printf '%s' "${bin%/bin/firedancer}"; fi
}

# --- FireBAM's own resolv.conf -----------------------------------------------
# Where /etc/resolv.conf has the standalone line `nameserver 127.0.0.53`
# (systemd-resolved's stub; _fd_resolv_stub), FireBAM gets a file of its own that waits
# longer than FireBAM's default of 5 s: the host's nameserver lines, and one options
# line, the host's options with FD_RESOLV_OPTIONS in place of their timeout and
# attempts; no search line. Its unit binds that file over /etc/resolv.conf for FireBAM
# alone, and says why (_fd_resolv_unit_lines); the system's resolver stays as it is.
# The file is beside FireBAM's config, in the release's directory, which phase 4 makes
# root's and 0755 (lib/fdbuild.sh:259): FireBAM's own user cannot change it.
# Without that line phase 6 writes FireBAM no file of its own, and writes the unit
# without the bind and without nsenter; a file an earlier run wrote stays where it is,
# and the new unit does not bind it. FireBAM then sends to the nameservers itself, and
# again after timeout/attempts, 2.5 s by default (src/waltz/resolv/fd_adns.c:112-122 of
# FireBAM v26.11.4). The gaps measured were 0.6-1.1 s long (the unit says where), so
# that second send comes after them. That is the one box measured, not every host.
FD_RESOLV_OPTIONS="timeout:15 attempts:3"        # 3 attempts, 5 s apart
fd_resolv_file()  { printf '%s' "${FD_RESOLV_FILE:-$(fd_dir)/resolv.conf}"; }
fd_host_resolv()  { printf '%s' "${HOST_RESOLV_CONF:-/etc/resolv.conf}"; }
_fd_resolv_stub() { grep -qE '^[[:space:]]*nameserver[[:space:]]+127\.0\.0\.53[[:space:]]*$' "$(fd_host_resolv)" 2>/dev/null; }
# The host's own timeout and attempts are left out of the options: FireBAM takes the
# first of each on the line (src/waltz/resolv/fd_resolvconf.c:53-63).
fd_resolv_text() {
    local host opts
    host=$(fd_host_resolv)
    echo "# FireBAM's own, written by DeePloy from ${host}; solana.service says why"
    sed -nE 's/^[[:space:]]*(nameserver[[:space:]].*[^[:space:]])[[:space:]]*$/\1/p' "$host"
    opts=$(sed -nE 's/^[[:space:]]*options[[:space:]]+//p' "$host" | tr -s '[:blank:]' '\n' | grep -vE '^(timeout|attempts):' | grep . | awk '!seen[$0]++' | tr '\n' ' ' || true)
    echo "options ${opts}${FD_RESOLV_OPTIONS}"
}
# What the unit gets on such a host. The nsenter on ExecStartPre comes with it
# (fd_unit_text), and the comment says why. nsenter is util-linux's: Essential on
# Ubuntu 24.04. Phase 6 asks fd_nsenter_gate first, before it records a choice or
# writes a file of its own (fd_validatorcfg_run); the run has recorded its version and
# the current phase by then. Below the refusal DeePloy's exit handler prints its Resume
# line, install --resume with no options (_deeploy_on_exit), and the way back goes by
# phase 6's mark. On a first pass --resume runs phase 6, so the refusal points to that
# line; --only 6 would run phase 6 alone and then say the install is complete
# (deeploy.sh:291). In a re-run phase 6 stays marked done after a refusal and --resume
# would skip it (deeploy.sh:271), so the refusal names --only 6 and says so. Either way
# it says to keep --config, with the same path, and --dry-run, and names no other
# option: with --only the Resume line would run one phase, with --force every one again
# (deeploy.sh:266-274). The path of DeePloy in it is quoted (deeploy_cmd).
# render does not ask: it makes its --out <dir>, and any parents of it that are
# missing, and writes only under it.
FD_NSENTER="${FD_NSENTER:-/usr/bin/nsenter}"
fd_nsenter_gate() {
    _fd_resolv_stub || return 0
    [[ -f "$FD_NSENTER" && -x "$FD_NSENTER" ]] && return 0
    local keep="keep --config <path> with the same path, and --dry-run, if the run that refused had them"
    local back="run the Resume line below; ${keep}."
    is_phase_done 6 && back="run phase 6 alone: $(deeploy_cmd) install --only 6; ${keep}. The Resume line below would skip phase 6."
    fail "Refusing: $(fd_host_resolv) has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub), so FireBAM's unit runs its configure through ${FD_NSENTER}, and that is not a file that can be run here (/usr/bin/nsenter comes with util-linux). No file of phase 6 was changed. Once nsenter is there, ${back}"
}
_fd_resolv_unit_lines() {
    cat <<EOT
# FireBAM takes its resolver's nameservers and options from /etc/resolv.conf alone
# (src/waltz/resolv/fd_netdb_open_fds.c:18, FireBAM v26.11.4): a name gets
# timeout/attempts from there, 5 s over 2 attempts by default
# (src/waltz/resolv/fd_adns.c:112-122), and a failed peer lookup can end the tile
# before its 90 s deadline (src/disco/topo/fd_dns_resolve.c:14,161). It reads
# /etc/hosts too, for local names (fd_netdb_open_fds.c:24, fd_adns.c:197-205),
# and the bind below leaves that file as it is.
# Measured 2026-12-20 on an EPYC 9354P with an X710 (i40e), FireBAM v26.11.4, on a
# host whose /etc/resolv.conf has the standalone line nameserver 127.0.0.53
# (systemd-resolved's stub), as this one does: pings to the gateway every 0.1 s went
# unanswered for 0.6-1.1 s at each attach and detach of XDP;
# of 292 queries to systemd-resolved, one every 0.5 s, 4 took 5.08-5.29 s, and all
# four began in a gap. With this host's own file, DNS ended the first attempt at 4 of
# 5 starts of FireBAM there on 2026-12-19 and -20. Here it reads a file of its own:
# this host's nameserver lines, and one options line with its options and
# timeout:15 attempts:3 (no search line), so a name gets 15 s, 5 s for each of 3
# attempts.
# The bind gives each command of the unit a mount namespace of its own, and what
# ExecStartPre mounts in its own is gone when it exits (systemd.exec(5),
# PrivateMounts=). FireBAM's configure mounts hugetlbfs
# (src/app/shared/commands/configure/hugetlbfs.c:174), and run refuses to start
# without it (src/app/shared/commands/run/run.c:1024).
# Measured 2026-12-20 on that box, systemd 255.4, with this bind: a tmpfs that
# ExecStartPre mounted was seen neither by ExecStart nor by the host, with a + or
# without; without the bind both saw it; mounted through nsenter into PID 1's mount
# namespace, both saw it, with a + or without, and ExecStart still read the bound
# file. With the + alone on configure, FireBAM did not start after a reboot: run
# refused 3 times ("Huge pages are not configured"), then systemd's start limit
# stopped it. So configure runs through nsenter, in the namespace it ran in before
# the bind, and the + keeps its full privileges should the unit be hardened. Mounts
# left by an earlier start can hide this until a reboot.
BindReadOnlyPaths=$(fd_resolv_file):/etc/resolv.conf
EOT
}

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
    local FIREDANCER config pre="" resolv=""
    FIREDANCER=$(fd_bin); config=$(fd_config)
    if _fd_resolv_stub; then
        pre="+${FD_NSENTER} --mount=/proc/1/ns/mnt -- "
        resolv="$(_fd_resolv_unit_lines)"$'\n'
    fi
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
ExecStartPre=${pre}${FIREDANCER} configure init ${FD_CONFIGURE_STAGES} --config ${config}
ExecStart=${FIREDANCER} run --config ${config}
Restart=on-failure
RestartSec=30
TimeoutStartSec=600
TimeoutStopSec=120
# No core files: the validator's memory holds its identity key. FireBAM's sandbox sets the
# core limit to 0 and clears the dumpable bit by itself; LimitCORE=0 covers what runs before
# that, and configure, which runs outside it. Phase 1 points core_pattern at a file and sets
# fs.suid_dumpable=0 (fd_no_core_dumps). Should a pipe come back there (apport), the kernel
# hands it the core whatever the limit: CoredumpFilter=elf-headers keeps the memory out.
LimitCORE=0
CoredumpFilter=elf-headers
${resolv}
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
    if _fd_resolv_stub; then
        write_file "$(fd_resolv_file)" "$(fd_resolv_text)"$'\n' 0644
        info "$(fd_host_resolv) has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub): FireBAM gets $(fd_resolv_file), which waits ${FD_RESOLV_OPTIONS}"
    fi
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
