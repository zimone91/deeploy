#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdverify.sh   (CLIENT=firebam: 'verify', and the end of phase 8)
# Is FireBAM running, the binary phase 4 built, and doing what it should? The
# Agave path reads its validator's process and log (verify.sh); Firedancer has
# neither agave-validator's threads nor its log lines, so this asks systemd, its
# journal, its metrics and its RPC instead. What is the same for both clients is
# verify.sh's. Nothing is changed.
#
# Requires: common.sh, constants.sh, verify.sh, fd.sh, fdtune.sh and fdstart.sh
# sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDVERIFY_SOURCED:-}" ]] && return 0
_DEEPLOY_FDVERIFY_SOURCED=1

FD_METRICS_URL="http://127.0.0.1:7999/metrics"    # Firedancer's default address
FD_INDEX_WARN_PERCENT=90

# --- probes (mockable) -------------------------------------------------------
_fdv_show()    { systemctl show -p "$1" --value solana.service 2>/dev/null || true; }
_fdv_exe()     { readlink "/proc/$1/exe" 2>/dev/null || true; }
_fdv_metrics() { curl -sS -m 5 "$FD_METRICS_URL" 2>/dev/null || true; }
_fdv_metrics_code() { curl -sS -o /dev/null -m 5 -w '%{http_code}' "$FD_METRICS_URL" 2>/dev/null || true; }
_fdv_journal() { journalctl "_SYSTEMD_INVOCATION_ID=$1" -o cat --no-pager -q 2>/dev/null || true; }
_fdv_stat()    { cat "${NET_SYSFS_ROOT:-/sys/class/net}/$1/statistics/$2" 2>/dev/null || true; }

# --- checks ------------------------------------------------------------------
# Running: the process is the binary phase 4 installed, systemd has not had to restart
# it, its metrics answer, and it has written no error since this start. The journal is
# read by the start's own id: a stop writes "ERR ... Received signal SIGTERM", and that
# belongs to the start before.
fd_verify_process() {
    local pid exe n lines errors
    if [[ "$(_fdv_show ActiveState)" != active ]]; then vf_fail "solana.service is not running"; return 0; fi
    pid=$(_fdv_show MainPID); exe=$(_fdv_exe "$pid")
    if [[ "$exe" == "$(fd_bin)" ]]; then vf_ok "FireBAM $(fd_tag) runs (pid ${pid})"
    else vf_fail "the running binary is ${exe:-unknown}, not $(fd_bin)"; fi
    n=$(_fdv_show NRestarts)
    if [[ "$n" == 0 ]]; then vf_ok "no restart since it was started"; else vf_fail "systemd has restarted it ${n:-an unknown number of} times"; fi
    n=$(_fdv_metrics_code)
    if [[ "$n" == 200 ]]; then vf_ok "its metrics answer"; else vf_fail "its metrics do not answer (${FD_METRICS_URL}: ${n:-nothing})"; fi
    lines=$(_fdv_journal "$(_fdv_show InvocationID)" | sed -e $'s/\x1b\\[[0-9;]*m//g')
    errors=$(grep -E '^(ERR|CRIT|ALERT|EMERG)[[:space:]]' <<<"$lines" || true)
    if [[ -z "$lines" ]]; then vf_warn "the journal holds no line of this start, so whether it has written errors is not known"
    elif [[ -n "$errors" ]]; then vf_fail "$(grep -c . <<<"$errors") error line(s) since it was started; the last: $(tail -n 1 <<<"$errors" | cut -c1-200)"
    else vf_ok "no error in its log since it was started"; fi
}

# No core dumps: the process systemd started, read as Agave's is (verify_core in verify.sh).
fd_verify_core() {
    local pid; pid=$(_fdv_show MainPID)
    [[ -n "$pid" && "$pid" != 0 ]] || return 0   # it does not run: fd_verify_process has said so
    verify_core "$pid"
}

# The XDP program, and packets lost on the card. Some are lost as it starts, so what
# counts is how many more there are a few seconds later.
fd_verify_network() {
    local nic want mode before after packets took
    nic=$(fd_nic)
    # What fdcfg.sh asks for; on any other driver the mode is Firedancer's choice, and either is right.
    case "$(state_get nic_driver "")" in mlx5_core) want=1 ;; bnxt_en) want=2 ;; *) want="" ;; esac
    mode=$(_fd_xdp_mode "$nic")
    if [[ -z "$mode" ]]; then vf_fail "no XDP program on ${nic}"
    elif [[ -n "$want" && "$mode" != "$want" ]]; then vf_fail "XDP runs on ${nic} in mode ${mode}, not ${want} (1: in the driver, 2: in the kernel)"
    else vf_ok "XDP runs on ${nic} in mode ${mode} (1: in the driver, 2: in the kernel)"; fi
    before=$(_fdv_dropped "$nic"); packets=$(_fdv_packets)
    sleep "${FD_VERIFY_SECONDS:-5}"
    after=$(_fdv_dropped "$nic"); took=$(_fdv_packets)
    if [[ -n "$packets" && -n "$took" ]] && (( took >= packets )); then took="$((took - packets)) came through"; else took="how many came through is not known"; fi
    if [[ -z "$before" || -z "$after" ]]; then vf_warn "the card's counters of lost packets could not be read"
    elif (( after > before )); then vf_warn "${nic} lost $((after - before)) packets in ${FD_VERIFY_SECONDS:-5} s (${took})"
    else vf_ok "${nic} lost no packet in ${FD_VERIFY_SECONDS:-5} s (${took})"; fi
}
# What Firedancer has taken from the card, all its net tiles, by its own count; nothing when
# its metrics do not say. Not sysfs rx_packets: on mlx5_core what XDP takes is not in it.
_fdv_packets() { _fdv_metrics | awk '/^net_pkt_rx_total[{]/ {n += $NF; f = 1} END {if (f) printf "%.0f", n}'; }
_fdv_dropped() {                                  # <interface> -> packets lost on the way in, all kinds; nothing when not readable
    local name value sum=0
    for name in rx_dropped rx_missed_errors rx_fifo_errors; do
        value=$(_fdv_stat "$1" "$name")
        [[ "$value" =~ ^[0-9]+$ ]] || return 0
        sum=$((sum + value))
    done
    printf '%s' "$sum"
}

# What phase 2 set has to be there still: Firedancer's own stages, or a file of the
# operator's, can set the same keys.
fd_verify_sysctl() {
    local key want have bad=0
    while IFS='=' read -r key want; do
        key=${key// /}; want=$(xargs <<<"$want"); have=$(_vf_sysctl "$key" | xargs)
        [[ "$have" == "$want" ]] || { vf_warn "${key} is '${have:-unknown}', not '${want}'"; bad=1; }
    done < <(fd_sysctl_text | grep -vE '^(#|$)')
    (( bad )) || vf_ok "sysctl as phase 2 set it"
}

# FireBAM's unit has to start at boot. It starts without those beside it, and then it is
# the next restart, or the interrupts, that go wrong.
fd_verify_units() {
    local u state bad=0
    for u in solana deeploy-fd-guard deeploy-fd-irqpin deeploy-fd-hk; do
        state=$(systemctl is-enabled "$u.service" 2>/dev/null || true)
        if [[ "$state" != enabled ]]; then vf_warn "$u.service is ${state:-not there}, not enabled"; bad=1
        elif systemctl is-failed --quiet "$u.service" 2>/dev/null; then vf_warn "$u.service failed: see 'systemctl status $u'"; bad=1; fi
    done
    (( bad )) || vf_ok "FireBAM starts at boot; the start guard, the interrupts' unit and the housekeeping unit are in place"
}

fd_verify_catchup() {
    fd_lag_read
    if [[ -z "$_FD_LAG" ]]; then vf_warn "whether it has caught up is not known: ${_FD_LAG_SAYS}"
    elif (( _FD_LAG <= FD_CAUGHT_UP_SLOTS )); then vf_ok "caught up: ${_FD_LAG_SAYS}"
    else vf_warn "not caught up: ${_FD_LAG_SAYS}"; fi
}

# The sync identity until the key move, the staked one after it. Whether it has been
# made is not known here, and the staked pubkey not always: in file mode the key can
# come after phase 5.
fd_verify_identity() {
    local live sync staked on_sync
    live=$(_vf_identity); sync=$(state_get sync_pubkey ""); staked=$(state_get staked_pubkey "")
    on_sync="it runs on the sync identity, and does not vote as the staked one: expected before the key move; after it, a restart has brought the sync identity back"
    if [[ -z "$live" ]]; then vf_warn "its identity is not known: getIdentity on the node's RPC did not answer"
    elif [[ "$live" == "$staked" ]]; then vf_ok "it runs on the staked identity"
    elif [[ "$live" == "$sync" && -n "$staked" ]]; then vf_warn "$on_sync"
    elif [[ "$live" == "$sync" ]]; then info "$on_sync"
    elif [[ -z "$staked" ]]; then info "it runs on the identity ${live}: the staked one's pubkey is not recorded, so whether it is that one is not known"
    else vf_fail "it runs on the identity ${live}, which is neither the sync identity nor the staked one"; fi
}

# <metric>, from the text of _fdv_metrics: its first value, or nothing
_fdv_metric() { awk -v m="$1" 'index($0, m) == 1 && substr($0, length(m) + 1, 1) ~ /[{ ]/ {print $NF; exit}' <<<"$_FDV_METRICS"; }

# Two numbers a FireBAM box is watched by. The accounts index: Firedancer dies when it
# is full. The round trip to BAM: at every login BAM checks a limit of 30 ms.
fd_verify_numbers() {
    local used capacity percent nanos
    _FDV_METRICS=$(_fdv_metrics)
    used=$(_fdv_metric accdb_account_used); capacity=$(_fdv_metric accdb_account_capacity)
    if [[ "$used" =~ ^[0-9]+$ && "$capacity" =~ ^[1-9][0-9]*$ ]]; then
        percent=$(( used * 100 / capacity ))
        if (( percent >= FD_INDEX_WARN_PERCENT )); then vf_warn "the accounts index is ${percent} % full (${used} of ${capacity}): Firedancer dies when it is full. A larger [accounts] max_accounts needs a restart."
        else vf_ok "the accounts index is ${percent} % full (${used} of ${capacity})"; fi
    else vf_warn "how full the accounts index is could not be read from its metrics"; fi
    nanos=$(_fdv_metric bam_keepalive_rtt_smoothed_nanos)
    if [[ "$(_fdv_metric bam_is_keepalive_rtt_valid)" != 1 || ! "$nanos" =~ ^[0-9]+$ ]]; then info "BAM: the round trip has not been measured yet"
    elif (( nanos / 1000000 >= FD_BAM_RTT_WARN_MS )); then vf_warn "BAM is $(( nanos / 1000000 )) ms away: it checks a limit of 30 ms at every login. Another node may be closer."
    else vf_ok "BAM is $(( nanos / 1000000 )) ms away"; fi
}

# --- verify ------------------------------------------------------------------
fd_verify_run() {
    step "Post-install verification"
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would check the running FireBAM"; return 0; fi
    # shellcheck disable=SC2034  # read by the checks shared with the Agave path (verify.sh)
    SOLANA_BIN="$(deeploy_solana_bin)"
    _VF_WARN=0; _VF_FAIL=0
    fd_verify_process
    fd_verify_core
    verify_isolation
    fd_verify_network
    fd_verify_sysctl
    fd_verify_units
    fd_verify_catchup
    fd_verify_identity
    fd_verify_numbers
    verify_vote_account
    verify_needrestart
    echo ""
    info "Verification: ${_VF_WARN} warning(s), ${_VF_FAIL} failure(s)"
    if (( _VF_FAIL > 0 )); then vf_warn "Verification found ${_VF_FAIL} failure(s) — review above"; return 1; fi
    ok "Verification passed"
}
