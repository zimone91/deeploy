#!/usr/bin/env bash
# ============================================================================
# DeePloy — entrypoint / dispatcher
# Subcommands: install | upgrade | verify | export | import | dz-connect
# The load-bearing part is the phased install with a reboot-resume across the
# CPU-isolation reboot. See install_run() and _install_reboot_boundary().
#
# Source-safe: defining functions has no side effects; main() (which sets
# `set -Eeuo pipefail`) runs only when the file is executed, so tests can source
# this file and drive the dispatch logic directly.
# ============================================================================

DEEPLOY_SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
DEEPLOY_DIR="$(dirname "$DEEPLOY_SELF")"
LIB="${DEEPLOY_LIB_DIR:-$DEEPLOY_DIR/lib}"

# shellcheck source=lib/common.sh
source "$LIB/common.sh"
for _m in constants region preflight base timesync tuning disk toolchain keys validatorcfg nic doublezero start verify config upgrade fd fdpreflight fdbase fdbuild fdcfg fdtune fdnic fdunit fdguard fdstart fdverify fdrender; do
    # shellcheck disable=SC1090
    source "$LIB/${_m}.sh"
done
unset _m

RESUME_SERVICE_NAME="deeploy-resume.service"
RESUME_SERVICE_FILE="${RESUME_SERVICE_FILE:-/etc/systemd/system/${RESUME_SERVICE_NAME}}"

# Ordered install phases.
DEEPLOY_PHASES=(0 1 2 3 4 5 6 7 8)
phase_name() {
    case "$1" in
        0) echo "Preflight" ;; 1) echo "Base" ;; 2) echo "Tuning" ;; 3) echo "Disk" ;;
        4) echo "Toolchain" ;; 5) echo "Keys" ;; 6) echo "ValidatorConfig" ;;
        7) echo "DoubleZero" ;; 8) echo "Start" ;; *) echo "?" ;;
    esac
}
# Phases 0-7 are interactive; 8 is non-interactive (safe to run unattended post-reboot).
_phase_is_interactive() { [[ "$1" -lt 8 ]]; }

run_phase() {
    local n=$1
    # A FireBAM box goes by what phase 0 recorded. And a box where a phase is done
    # and no client recorded is taken for an Agave one (deeploy_client_check).
    if [[ "$n" != 0 ]] && client_is_fd && [[ -z "$(state_get client "")" ]]; then
        fail "Refusing: phase ${n} of a FireBAM install goes by what phase 0 records, and phase 0 has not passed on this box. Run phase 0 first: $(deeploy_cmd) install --only 0"
    fi
    phase_begin "$n" "$(phase_name "$n")"
    # Phase 3 erases disks and phase 4 builds the tag: while that build is still
    # ahead, the tag is checked first. Kept out of the case below, whose
    # "N) function" lines tests/test_toolgate.sh reads as the phase map.
    if [[ "$n" == 3 ]] && { ! is_phase_done 4 || [[ "${FORCE:-0}" == "1" ]]; }; then toolchain_check_tag; fi
    case "$n" in
        0) preflight_run ;;
        1) base_run ;;
        2) tuning_run ;;
        3) disk_run ;;
        4) toolchain_build ;;
        5) keys_run ;;
        6) validatorcfg_run; nic_run ;;
        7) # DZ prepare (install/env/ufw) already happened in Phase 1. Phase 7 is
           # just a pointer to the manual post-swap 'deeploy dz-connect'. Enable
           # decision was made/recorded in Phase 1.
           if [[ "$(state_get dz_enabled false)" == "true" ]]; then doublezero_run
           else info "DoubleZero not enabled — skipping (answer 'y' at the Phase 1 prompt or set DZ_ENABLED=true)"; fi ;;
        8) start_run ;;
    esac
    phase_end "$n"
}

# --- reboot-resume across the CPU-isolation reboot ---------------------------
_install_read_isolated() { cat /sys/devices/system/cpu/isolated 2>/dev/null; }   # mockable
_install_read_cmdline()  { cat /proc/cmdline 2>/dev/null; }                       # mockable

# Verify GRUB CPU isolation actually took effect after the reboot. A node up
# WITHOUT the isolation phase 2 recorded runs other work on the cores reserved
# for XDP retransmit — so on mismatch we log FAIL and refuse to start the
# validator. No XDP cores means no recorded set, and nothing to verify.
_install_verify_isolation() {
    client_is_fd && { fd_reboot_gate; return; }
    local want actual cmdline cmd_isol count
    want="$(state_get isolated_set "")"
    [[ -z "$want" ]] && { info "No isolated set recorded — skipping isolation verification"; return 0; }
    actual="$(_install_read_isolated)"
    if [[ "$actual" != "$want" ]]; then
        count=$(( $(state_get isolation_mismatch_count 0) + 1 ))
        state_set isolation_mismatch_count "$count"
        cmd_isol="$(grep -o 'isolcpus=[^ ]*' <<<"$(_install_read_cmdline)" || echo '<none>')"
        _log FAIL "isolation mismatch #${count}: got '${actual}' want '${want}'"
        # Immediate, concrete diagnostics so the operator isn't left wondering why
        # the node won't come up after the reboot.
        {
            printf '%s  [FAIL]%s CPU isolation NOT applied after reboot — the validator will NOT start.\n' "$C_RED" "$C_NC"
            printf '    expected isolated set : %s\n' "$want"
            printf '    actual   isolated set : %s\n' "${actual:-<none>}"
            printf '    /proc/cmdline         : %s\n' "$cmd_isol"
            printf '    Why: the XDP cores are reserved for the retransmit threads; without the isolation other work runs on them — refusing to start.\n'
            printf '    Fix:\n'
            printf '      1) inspect /etc/default/grub (GRUB_CMDLINE_LINUX_DEFAULT) and /boot/grub/grub.cfg\n'
            printf '      2) regenerate + re-apply:  %s install --only 2   (then reboot)\n' "$(deeploy_cmd)"
            printf '         (or manually: update-grub && reboot)\n'
        } >&2
        if (( count >= 3 )); then
            warn "Reboot attempt #${count} with the SAME isolation failure — the GRUB config is broken. Stop rebooting and fix it manually (see above)."
        fi
        return 1
    fi
    cmdline="$(_install_read_cmdline)"
    grep -q "isolcpus=domain,managed_irq,${want}" <<<"$cmdline" \
        || warn "isolcpus not found in /proc/cmdline as expected (continuing — /sys isolated matched)"
    state_clear isolation_mismatch_count
    ok "CPU isolation verified after reboot (isolated=${actual})"
    return 0
}

# --- resume-unit source safety (N8, minimal) ----------------------------------
# The resume unit executes THIS checkout as root at boot. Refuse to install it
# when the checkout dir or deeploy.sh is not root-owned or is group/world-
# writable — a writable path is a root-persistence vector (any local user could
# swap the script between install and the reboot). Full relocation to
# /opt/deeploy is a recorded post-rc2 design decision; this is the minimal gate.
# The predicate itself lives in common.sh so preflight's early check (phase 0)
# and this last-moment gate can never disagree; this one stays fail-closed for
# every path that reaches the unit write, including --resume runs that skip
# preflight entirely.
_install_assert_resume_source_safe() {
    local why
    if ! why="$(deeploy_root_surface_unsafe_reason "$DEEPLOY_DIR" "$DEEPLOY_SELF" "$LIB")"; then
        fail "refusing to install the resume service: ${why} — it would execute as root at boot. Run DeePloy from a root-owned checkout: chown -R root:root $(deeploy_q "$DEEPLOY_DIR") (and chmod go-w it)."
    fi
    # Separate question, separate refusal: writable-by-others is a security
    # problem, non-executable is a boot that fails after the disks are gone.
    if ! why="$(deeploy_not_executable_reason "$DEEPLOY_SELF")"; then
        fail "refusing to install the resume service: ${why}. systemctl enable accepts a unit whose ExecStart cannot run, so this would surface at boot as status=203/EXEC — after the reboot, with the data disks already erased. Fix: chmod +x $(deeploy_q "$DEEPLOY_SELF")"
    fi
    return 0
}

_install_setup_resume_service() {
    _install_assert_resume_source_safe   # N8: never point a boot-time root unit at an unsafe path
    write_file "$RESUME_SERVICE_FILE" \
"[Unit]
Description=DeePloy resume after reboot (verify CPU isolation, then start validator)
After=multi-user.target network-online.target
Wants=network-online.target

[Service]
Type=oneshot
# systemd starts services with an empty environment. DeePloy's later phases read
# \$HOME (active_release path) and need cargo on PATH, so set both explicitly —
# otherwise \$HOME is empty and Phase 8's catchup wait runs '/.local/.../solana'.
Environment=\"HOME=/root\"
Environment=\"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/root/.cargo/bin\"
# argv0 quoted (N8): a checkout path with spaces must not split the unit line.
ExecStart=\"${DEEPLOY_SELF}\" install --resume --post-reboot
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
"
    run systemctl daemon-reload
    run systemctl enable "$RESUME_SERVICE_NAME"
}

_install_disable_resume_service() {
    run systemctl disable "$RESUME_SERVICE_NAME" 2>/dev/null || true
    state_clear reboot_pending
}
# Is there a resume unit to switch off: its file, or the mark of the reboot it was armed
# for. The run after the reboot is that unit itself.
_install_resume_armed() { [[ "$POST_REBOOT" == 1 || -f "$RESUME_SERVICE_FILE" ]] || state_has reboot_pending; }

# Post-reboot completion, shared by the auto-resume service AND a manual --resume
# that detects the reboot already happened. Verify CPU isolation is actually live
# (fail-closed — a node started without it runs other work on the XDP cores),
# restore a CONNECTED DoubleZero tunnel, latch reboot_done.
_install_post_reboot_proceed() {
    _install_verify_isolation || fail "Isolation verification failed — not starting the validator. Fix GRUB and re-run."
    # Only the CONNECTED tunnel needs restore. DZ prepared-but-not-connected (the
    # normal pre-swap state) no-ops. Gated on dz_connected, not dz_enabled.
    # SUBSHELL isolation (N1): dz_resume can reach fail() (= exit 1) inside
    # _dz_connect_with_retry; a bare `dz_resume || warn` catches a RETURN but not
    # an EXIT of the current shell — the unattended resume service died here,
    # BEFORE reboot_done and phase 8, so the staked validator never started, on
    # every boot. A failed DZ restore must never block the validator start.
    if [[ "$(state_get dz_connected "")" != "" ]] && declare -F dz_resume >/dev/null 2>&1; then
        ( dz_resume ) || warn "DoubleZero post-reboot restore FAILED — continuing the resume (the validator still starts); reconnect manually: 'doublezero connect ibrl', then 'doublezero connect multicast --publish edge-solana-shreds' — not dz-connect: the pass is granted already, and dz-connect would pay for a new passport request."
    fi
    state_set reboot_done "$(_ts)"
    return 0
}

# Does the running kernel carry what phase 2 wrote to GRUB? With an isolated set:
# its isolcpus value. Without one (no XDP cores, nothing isolated): the two fixed
# parameters phase 2 always writes, and no isolcpus — an older install's
# isolation still on the line means the box has not rebooted onto the new GRUB.
_install_grub_params_live() {                     # <isolated set, possibly empty>
    local want=$1 cmdline
    cmdline="$(_install_read_cmdline)"
    if [[ -n "$want" ]]; then
        grep -q "isolcpus=domain,managed_irq,${want}" <<<"$cmdline"
    else
        grep -q 'amd_pstate=passive' <<<"$cmdline" \
            && grep -q 'nvme_core.default_ps_max_latency_us=0' <<<"$cmdline" \
            && ! grep -q 'isolcpus=' <<<"$cmdline"
    fi
}

# Called right before phase 8. Returns 0 to proceed to phase 8, 1 to STOP
# install_run (a reboot was requested and the box must reboot first).
_install_reboot_boundary() {
    local want what
    # No GRUB change, or we already came back from the reboot -> just proceed.
    if [[ "$(state_get reboot_required 0)" != "1" ]] || state_has reboot_done; then
        return 0
    fi
    want="$(state_get isolated_set "")"
    # The post-reboot resume service: verify isolation, restore DZ, latch done.
    if [[ "$POST_REBOOT" == "1" ]]; then
        _install_post_reboot_proceed
        return 0
    fi
    # An empty set is a set too: no XDP cores, nothing isolated, and the check
    # reads the two fixed GRUB parameters instead (_install_grub_params_live).
    what="CPU isolation"; [[ -n "$want" ]] || what="the GRUB kernel parameters"
    # A MANUAL `install --resume` after the reboot ALREADY happened (the resume
    # service died before recording reboot_done): the booted kernel already carries
    # the wanted isolation, so verify + proceed to Phase 8 instead of re-prompting a
    # second, pointless reboot (I5). Guards keep this from firing pre-reboot — a
    # not-yet-rebooted box lacks the new isolcpus in /proc/cmdline, and a sanctioned
    # re-tune clears reboot_pending (I1) — so only a genuine post-reboot manual
    # resume reaches here.
    if state_has reboot_pending && _install_grub_params_live "$want"; then
        info "Reboot for ${what} already applied — resuming to Phase 8 (no second reboot needed)."
        _install_post_reboot_proceed
        return 0
    fi
    # Pre-reboot: install the auto-resume oneshot, then reboot.
    _install_setup_resume_service
    state_set reboot_pending "$(_ts)"
    # Early DoubleZero old-server reminder (informational) — gives the operator
    # time to disconnect DZ on the OLD server before the reboot + staked-key swap.
    # The blocking gate is later, in dz-connect.
    if [[ "$(state_get dz_enabled false)" == "true" ]] && declare -F dz_print_old_server_reminder >/dev/null 2>&1; then
        dz_print_old_server_reminder
    fi
    step "Reboot required to apply ${what}"
    info "All interactive setup (phases 0-7) is complete."
    info "After reboot, ${RESUME_SERVICE_NAME} auto-runs: it verifies the isolation (if any), then phase 8 (start -> catchup -> verify)."
    info "Manual alternative after reboot:  $(deeploy_cmd) install --resume"
    if confirm "Reboot now?" Y; then
        ok "Rebooting now — DeePloy will resume automatically."
        run systemctl reboot
    else
        warn "Reboot skipped. The validator will NOT start until you reboot (auto-resume) or run --resume after a reboot."
    fi
    return 1
}

# --- install dispatch --------------------------------------------------------
install_run() {
    require_root
    state_set deeploy_version "$DEEPLOY_VERSION"
    local p
    for p in "${DEEPLOY_PHASES[@]}"; do
        # --only <phase>: run exactly that phase, nothing else.
        if [[ -n "${ONLY_PHASE:-}" ]]; then
            [[ "$p" == "$ONLY_PHASE" ]] && run_phase "$p"
            continue
        fi
        # Idempotent resume: skip completed phases unless --force.
        if is_phase_done "$p" && [[ "${FORCE:-0}" != "1" ]]; then
            debug "phase $p ($(phase_name "$p")) already done — skipping"
            if [[ "$p" == 4 ]] && client_is_fd; then fd_tag_skipped; fi
            continue
        fi
        # Unattended post-reboot must NEVER run an un-done interactive phase.
        if [[ "$POST_REBOOT" == "1" ]] && _phase_is_interactive "$p"; then
            fail "Post-reboot resume reached un-done interactive phase $p ($(phase_name "$p")). Run '$(deeploy_cmd) install --resume' interactively to finish phases 0-7 first."
        fi
        # Reboot gate sits between phase 7 and phase 8.
        if [[ "$p" == "8" ]]; then
            _install_reboot_boundary || return 0
        fi
        run_phase "$p"
    done
    # The resume unit has done its part once phase 8 is done, whichever run did it: the unit
    # after the reboot, or an install --resume by hand. A run that stopped at the reboot has
    # returned above, and one that left phase 8 undone (--only 6 before the reboot) leaves the
    # unit as it is.
    if is_phase_done 8 && _install_resume_armed; then _install_disable_resume_service; fi
    ok "DeePloy install complete"
}

# --- other subcommands -------------------------------------------------------
verify_cmd()      { require_root; verify_run; }
dz_connect_cmd()  { require_root; dz_connect_run; }
upgrade_cmd()     { require_root; debug "upgrade (rollback=${ROLLBACK:-0})"; upgrade_run; }
export_cmd()      { require_root; config_export; }
import_cmd()      { require_root; debug "import (rescore=${RESCORE:-0})"; config_import; }

# --- run lock (N11) ----------------------------------------------------------
# One MUTATING DeePloy at a time: the resume service can sit in the catchup
# wait for up to an hour while an impatient operator starts a manual
# `install --resume` or an `upgrade` — previously both interleaved freely over
# the same state dir. flock is held on fd 9 for the process lifetime and
# auto-released on any exit/crash (no stale-lock handling needed); the resume
# service goes through `main install` and therefore the same lock. Non-blocking:
# a second mutating run fails FAST, naming the holder. Read-only subcommands
# (verify/export) and --dry-run bypass. Degrades to a no-op when flock is
# unavailable (not POSIX; absent on macOS dev boxes) or the state dir is
# unwritable (common_init already warned loudly about that).
_deeploy_acquire_lock() {
    local lockfile="${DEEPLOY_LOCK_FILE:-$STATE_DIR/.lock}"
    is_dry_run && return 0
    have flock || { debug "flock not available — run lock skipped"; return 0; }
    mkdir -p "$(dirname "$lockfile")" 2>/dev/null || return 0
    exec 9>>"$lockfile" || return 0     # append-open: never clobber the holder info
    if ! flock -n 9; then
        fail "another DeePloy run holds the lock ($(cat "$lockfile" 2>/dev/null || echo 'pid unknown')) — wait for it to finish. Lock: ${lockfile}"
    fi
    printf 'pid %s (%s) since %s' "$$" "${SUBCMD:-?}" "$(_ts)" >"$lockfile" 2>/dev/null || true
    debug "run lock acquired (${lockfile})"
    return 0
}

# --- config + args -----------------------------------------------------------
# A config named by --config or DEEPLOY_CONF has to be there: a mistyped path was passed
# over without a word, and the command ran with no config at all. Looked at first, before
# anything is made or written. export is not asked: its path names the file it writes
# (config_export). Without either, the default path is read when it is there (_load_config).
_config_named_check() {
    local cfg="${CONFIG_FILE:-${DEEPLOY_CONF:-}}"
    case "$SUBCMD" in install|upgrade|verify|import|render|dz-connect|dz-finalize) ;; *) return 0 ;; esac
    [[ -z "$cfg" || -f "$cfg" ]] && return 0
    [[ -e "$cfg" ]] && fail "config ${cfg} is not a file"
    fail "config ${cfg} does not exist"
}

_load_config() {
    # DEEPLOY_DEFAULT_CONF is a TEST SEAM only (lets the suite exercise the
    # default-path warn branch in a sandbox); the production default is fixed.
    local cfg="${CONFIG_FILE:-${DEEPLOY_CONF:-${DEEPLOY_DEFAULT_CONF:-/opt/deeploy/deeploy.conf}}}"
    [[ -f "$cfg" ]] || return 0
    # Parse, NEVER source (S2): this runs on EVERY command, before dispatch, so a
    # poisoned conf at any of these paths must not execute as root.
    if _config_parse_safe "$cfg"; then
        debug "loaded config $cfg"
    elif [[ -n "${CONFIG_FILE:-}" || -n "${DEEPLOY_CONF:-}" ]]; then
        # Operator pointed at this file explicitly (--config / $DEEPLOY_CONF): abort.
        fail "malformed config $cfg — refusing to continue"
    else
        # Only the default path was auto-loaded: warn + apply nothing (don't brick
        # verify/recovery on a bad on-box default).
        warn "ignoring malformed config $cfg"
    fi
}

print_version() { printf 'DeePloy %s\n' "$DEEPLOY_VERSION"; }

usage() {
    cat <<USAGE
DeePloy — Solana mainnet validator deploy/tune/upgrade
Usage: deeploy.sh <command> [flags]

Commands:
  install        Phased deploy (resumable across the isolation reboot)
  upgrade        Rebuild to a new jito-solana tag (keeps previous for rollback)
  verify         Run the post-install verification block
  export|import  Write/read deeploy.conf (paths/pubkeys only)
  render         (CLIENT=firebam) Write what install would put on this box into --out <dir>, and compare; it makes <dir> and any missing parents, and writes only under it
  dz-connect     DoubleZero connect: passport + ibrl + multicast (run AFTER the manual staked-key swap)

Flags:
  --dry-run            Print the plan; change nothing outside a temp dir, removed on exit
  --resume             Continue from the first un-done phase
  --only <phase>       Run a single phase (0-8)
  --force              Re-run even completed phases
  --yes                Auto-confirm normal prompts (never disk wipes)
  --config <path>      Load a deeploy.conf as defaults
  --out <dir>          (render) the directory to write into; it must not be there yet
  --rescore            (import) re-ping BAM/block-engine instead of reproducing the stored region
  --rollback           (upgrade) switch back to the previous release
  --dz-signature <sig> (dz-connect, offbox) the passport signature made where the staked key lives
  --net-test           (preflight) run the opt-in uplink bandwidth probe to a public CDN
  --post-reboot        Internal: unattended resume after the reboot
  --version, -V        Print version and exit
USAGE
}

parse_args() {
    SUBCMD="${1:-}"; shift || true
    ONLY_PHASE=""; FORCE=0; CONFIG_FILE=""; RESCORE=0; ROLLBACK=0; RENDER_OUT=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)     DRY_RUN=1 ;;
            --resume)      : ;;   # resume == skip completed phases, which is the default
            --post-reboot) POST_REBOOT=1 ;;
            --yes|-y)      ASSUME_YES=1 ;;
            --force)       FORCE=1 ;;
            --rescore)     RESCORE=1 ;;
            --rollback)    ROLLBACK=1 ;;
            --net-test)    NET_TEST=1 ;;   # opt-in preflight uplink bandwidth probe (read by preflight.sh)
            --only)
                # N4: validate here — an unmatched value ('validatorcfg', '9')
                # used to run NOTHING and still print the success banner; a
                # trailing --only crashed on unbound $2 before traps installed.
                [[ $# -ge 2 ]] || fail "--only requires a phase number (valid phases: 0-8)"
                [[ "$2" =~ ^[0-8]$ ]] || fail "--only: invalid phase '$2' — valid phases: 0-8 (e.g. --only 6 = ValidatorConfig)"
                ONLY_PHASE="$2"; shift ;;
            --config)
                [[ $# -ge 2 ]] || fail "--config requires a path"
                CONFIG_FILE="$2"; shift ;;
            --out)
                [[ $# -ge 2 ]] || fail "--out requires a directory"
                # shellcheck disable=SC2034  # read by render (lib/fdrender.sh)
                RENDER_OUT="$2"; shift ;;
            --dz-signature)
                # offbox dz-connect: the passport signature made where the staked
                # key lives (checked in dz-connect; logged masked).
                [[ $# -ge 2 ]] || fail "--dz-signature requires the base58 passport signature"
                # shellcheck disable=SC2034  # read by dz-connect (lib/doublezero.sh)
                DZ_SIGNATURE="$2"; shift ;;
            --version|-V)  print_version; exit 0 ;;
            -h|--help)     usage; exit 0 ;;
            *)             fail "Unknown argument: $1" ;;
        esac
        shift
    done
}

main() {
    set -Eeuo pipefail
    parse_args "$@"
    case "$SUBCMD" in --version|-V|version) print_version; exit 0 ;; esac
    _config_named_check
    if [[ "$SUBCMD" == render ]]; then fd_render_open; fi
    common_init
    debug "flags: dry_run=${DRY_RUN:-0} net_test=${NET_TEST:-0} force=${FORCE:-0} post_reboot=${POST_REBOOT:-0}"
    deeploy_init_traps
    _load_config
    # The client is decided before anything acts: export and the help need none.
    case "$SUBCMD" in install|upgrade|verify|import|render|dz-connect|dz-finalize) deeploy_client_check ;; esac
    # And nothing acts on a box whose Firedancer somebody else installed.
    case "$SUBCMD" in install|upgrade|import|dz-connect|dz-finalize) fd_not_ours_check "$SUBCMD" ;; esac
    # N11: mutating subcommands are serialized; verify/export/--dry-run bypass.
    # import IS mutating (it state_sets every whitelisted key, + region keys
    # under --rescore), so it takes the lock too — an import racing the resume
    # service's catchup wait was exactly the interleaving this closes.
    case "$SUBCMD" in
        install|upgrade|import|dz-connect|dz-finalize) _deeploy_acquire_lock ;;
    esac
    case "$SUBCMD" in
        install)     install_run ;;
        upgrade)     upgrade_cmd ;;
        verify)      verify_cmd ;;
        export)      export_cmd ;;
        import)      import_cmd ;;
        render)      fd_render_run ;;
        dz-connect|dz-finalize) dz_connect_cmd ;;   # dz-finalize: back-compat alias
        ""|-h|--help) usage; exit 0 ;;
        *)           usage; fail "Unknown command: $SUBCMD" ;;
    esac
}

# Run only when executed directly (so tests can source this file).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
