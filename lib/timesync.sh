#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/timesync.sh   (Phase 1: what keeps the clock)
# chrony, on every box. Ubuntu's time daemons (chrony, ntpsec, systemd-timesyncd,
# openntpd) exclude each other, so installing chrony removes the one before it in
# the same apt run. Up to 0.1.2 phase 1 installed ntp, which on 24.04 is ntpsec.
# That did not always work: where systemd-timesyncd was older than the one in the
# archive, apt refused to replace it, and the phase ended there (apt-get -s,
# 2026-12-11).
#
# Whatever goes wrong here is said, and the phase goes on. The box keeps a time
# daemon that runs: chrony, or the one before it, when that one had the clock
# synchronised and chrony does not get it there.
#
# Requires: common.sh sourced. systemctl, timedatectl, chronyc, apt-get and
# dpkg-query are mockable; the paths are overridable for tests.
# ============================================================================

[[ -n "${_DEEPLOY_TIMESYNC_SOURCED:-}" ]] && return 0
_DEEPLOY_TIMESYNC_SOURCED=1

CHRONY_CONF="${CHRONY_CONF:-/etc/chrony/chrony.conf}"
CHRONY_SOURCES="${CHRONY_SOURCES:-/etc/chrony/sources.d/deeploy.sources}"
TIME_SYNC_TIMEOUT="${TIME_SYNC_TIMEOUT:-180}"     # seconds chronyd gets to synchronise the clock
TIME_SYNC_INTERVAL="${TIME_SYNC_INTERVAL:-5}"

# --- probes ------------------------------------------------------------------
# The time daemon that runs, or nothing. One name is both its unit and its package.
_time_daemon() {
    local d
    for d in chrony ntpsec ntp systemd-timesyncd openntpd; do
        if systemctl is-active --quiet "$d" 2>/dev/null; then printf '%s' "$d"; return 0; fi
    done
    return 0
}

# Is the clock synchronised, by the kernel's account: yes, no or unknown.
_time_synced() {
    local v; v=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)
    case "$v" in yes|no) printf '%s' "$v" ;; *) printf 'unknown' ;; esac
}

# And by chronyd's: 0 = yes, from a source it has selected; 1 = no; 2 = chronyd could not be asked.
_time_chrony_synced() {
    local leap sources
    leap=$(chronyc -c -n tracking 2>/dev/null | awk -F, 'NF == 14 {print $14}') || return 2
    case "$leap" in
        Normal|"Insert second"|"Delete second") ;;
        "Not synchronised") return 1 ;;
        *) return 2 ;;
    esac
    sources=$(chronyc -c -n sources 2>/dev/null) || return 2
    grep -q '^[^,]*,[*],' <<<"$sources"
}

_time_wait() {                                    # the same three answers, once it is yes or the time is up
    local waited=0 rc
    while true; do
        rc=0; _time_chrony_synced || rc=$?
        if (( rc == 0 || waited >= TIME_SYNC_TIMEOUT )); then return "$rc"; fi
        sleep "$TIME_SYNC_INTERVAL"; waited=$((waited + TIME_SYNC_INTERVAL))
    done
}

# --- sources -----------------------------------------------------------------
# The pool.ntp.org zone near this box: the continent of the BAM node that phase 0
# found closest (lib/region.sh). Not known: the whole pool, whose DNS answers with
# servers near whoever asks.
_time_pool() {
    local host; host="$(state_get suggested_bam_url "${BAM_URL:-}")"; host=${host#*://}
    case "${host%%.*}" in
        amsterdam|dublin|frankfurt|london|siauliai) printf 'europe.pool.ntp.org' ;;
        dallas|lax|ny|pittsburgh|slc)               printf 'north-america.pool.ntp.org' ;;
        singapore|tokyo)                            printf 'asia.pool.ntp.org' ;;
        *)                                          printf 'pool.ntp.org' ;;
    esac
}

_time_sources() {
    if ! is_dry_run && ! grep -qE '^[[:space:]]*sourcedir[[:space:]]+/etc/chrony/sources\.d/?[[:space:]]*$' "$CHRONY_CONF" 2>/dev/null; then
        warn "${CHRONY_CONF} does not read /etc/chrony/sources.d: chrony keeps the sources it has"
        return 0
    fi
    write_file "$CHRONY_SOURCES" "# Written by DeePloy. These come on top of the sources in chrony.conf.
server time.cloudflare.com iburst
pool $(_time_pool) iburst maxsources 3
" 0644
    run chronyc reload sources || warn "chronyd did not reload its sources: it reads ${CHRONY_SOURCES} at its next start"
}

# --- the switch --------------------------------------------------------------
# One apt run puts the package in and takes out the daemon it replaces; everything
# is downloaded before anything is removed. NEEDRESTART_MODE=l: the APT hook only
# lists the services it would otherwise restart, doublezerod with its tunnel among
# them.
_time_apt() {                                     # <package>
    local -x DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
    run apt-get install -y -o Dpkg::Options::=--force-confold "$1"
}

# Puts <daemon> back, and says what keeps the clock in the end.
_time_back() {                                    # <daemon>
    local was=$1 pkg=$1 now
    # systemd-timesyncd is built with systemd. Any other version of it would upgrade
    # systemd and udev too; when the archive no longer has this one, apt refuses.
    [[ "$was" != systemd-timesyncd ]] || pkg="systemd-timesyncd=$(dpkg-query -W -f='${Version}' systemd 2>/dev/null || true)"
    if _time_apt "$pkg"; then
        systemctl is-active --quiet "$was" 2>/dev/null || run systemctl enable --now "$was" || true
    fi
    now=$(_time_daemon)
    if [[ -z "$now" ]]; then run systemctl enable --now chrony || true; now=$(_time_daemon); fi
    if [[ "$now" == "$was" ]]; then ok "${was} keeps the clock again"
    elif [[ -n "$now" ]]; then warn "${was} could not be put back (apt-get above): ${now} stays. Check that it synchronises the clock:  chronyc tracking"
    else warn "NO TIME DAEMON RUNS on this box: neither ${was} nor chrony starts. Put one in by hand:  apt-get install chrony"; fi
    return 0
}

# --- orchestrator ------------------------------------------------------------
# Always returns 0: a phase that ended here would leave the SSH port and the
# firewall undone over something that can be put right later.
base_time() {
    local was synced now why rc=0
    step "The clock: chrony"
    was=$(_time_daemon)
    synced=$(_time_synced)
    if [[ "$was" != chrony ]]; then
        # chronyd slews the clock, except at its start: one that is more than a second
        # off it steps (makestep in Ubuntu's chrony.conf). Not under a running validator.
        if [[ "$synced" != yes ]] && systemctl is-active --quiet solana 2>/dev/null; then
            warn "The validator is running and the clock is not known to be synchronised (timedatectl: ${synced}). chrony would step a clock that is more than a second off, so nothing was changed: ${was:-no time daemon} stays. Once 'timedatectl' says 'System clock synchronized: yes', or with the validator stopped, run:  $(deeploy_cmd) install --only 1"
            return 0
        fi
        if [[ -n "$was" ]]; then info "chrony takes the place of ${was}"; else info "No time daemon runs: installing chrony"; fi
        if _time_apt chrony && ! is_dry_run; then
            systemctl is-active --quiet chrony 2>/dev/null || run systemctl enable --now chrony || true
        fi
        now=$(_time_daemon)
        if ! is_dry_run && [[ "$now" != chrony ]]; then
            if [[ -n "$now" ]]; then warn "chrony could not be installed (apt-get above): ${now} goes on keeping the clock"
            elif [[ -n "$was" ]]; then warn "chrony does not run, and neither does ${was} any more: putting it back"; _time_back "$was"
            else warn "chrony does not run (apt-get above), and no time daemon did before: the clock is on its own. Put one in by hand:  apt-get install chrony"; fi
            return 0
        fi
    fi
    _time_sources
    if is_dry_run; then
        info "${C_DIM}[dry-run]${C_NC} would wait up to ${TIME_SYNC_TIMEOUT} s for chronyd to synchronise the clock"
        return 0
    fi
    info "Waiting for chronyd to synchronise the clock (up to ${TIME_SYNC_TIMEOUT} s)"
    _time_wait || rc=$?
    case "$rc" in
        0) ok "chrony keeps the clock, and it is synchronised"; return 0 ;;
        1) why="chronyd did not synchronise the clock in ${TIME_SYNC_TIMEOUT} s" ;;
        *) why="chronyd could not be asked whether the clock is synchronised (no answer from chronyc in ${TIME_SYNC_TIMEOUT} s)" ;;
    esac
    if [[ -z "$was" || "$was" == chrony || "$synced" != yes ]]; then
        warn "${why}. It stays: no other daemon had it synchronised. Check:  chronyc sources   (it needs UDP port 123 out)"
    else
        warn "${why}, and ${was} had it synchronised: going back to ${was}"
        _time_back "$was"
    fi
    return 0
}
