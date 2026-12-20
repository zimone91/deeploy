#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdstart.sh   (CLIENT=firebam: from the reboot to a running node)
# The gate after the install's reboot: did the box come up with what phase 6
# asked for? A line that fails names itself, and FireBAM is not started. Then
# phase 8: the first start, with a reboot armed in case it cuts the network; the
# later ones; the wait until it has caught up; and the key move, printed.
#
# Requires: common.sh, deeploy.sh's readers of the running kernel, fd.sh,
# fdpreflight.sh, fdtune.sh, start.sh, verify.sh and fdverify.sh sourced.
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

# The unit starts the release phase 4 recorded. They part when another one is built after
# phase 6 and phase 6 does not run again: the old one would start and be taken for the new.
# The unit itself is read, not the mark of phase 6, which can be lost.
_fd_gate_unit() {
    local starts tag how; how="Phase 6 has to set the box up for that one: $(deeploy_cmd) install --only 6"
    starts=$(_fd_unit_exec); starts=${starts%% *}; tag=$(_fd_unit_tag)
    if [[ "$starts" == "$(fd_bin)" ]]; then ok "solana.service starts FireBAM ${tag}"; return 0; fi
    if _fd_tag_upgrades "$(fd_tag)"; then how="To move to that one is an upgrade, which is not in this version of DeePloy. To build ${tag} again, set FIREBAM_TAG=\"${tag}\" and run: $(deeploy_cmd) install --only 4"; fi
    _fd_gate_bad "solana.service starts ${tag:+FireBAM ${tag} (}${starts:-nothing}${tag:+)}, and the release built here is $(fd_tag). ${how}"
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
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would check what solana.service starts, the kernel command line, the isolated CPUs, the huge pages and the network card"; return 0; fi
    _FD_GATE_BAD=0
    _fd_gate_unit
    _fd_gate_kernel
    _fd_gate_nic
    # An unattended run does not repeat a first start that went badly (fd_first_start).
    if [[ "$(state_get fd_first_start "")" == armed ]] && ! is_interactive; then
        _fd_gate_bad "the first start of FireBAM did not end well last time (see 'journalctl -u solana.service'): start it at a terminal, with '$(deeploy_cmd) install --only 8'"
    fi
    (( _FD_GATE_BAD == 0 )) || fail "FireBAM is not started: ${_FD_GATE_BAD} of the checks above failed."
    ok "The box is as phase 6 left it"
}

# --- the first start ---------------------------------------------------------
# Firedancer changes the channels of the box's only network port when it starts. On a
# box without a console, a start that cuts the network is repaired by one thing only:
# a reboot into a box that does not start FireBAM. So until one start has gone well,
# solana.service is not enabled, and a dead-man's reboot is armed before the start. It
# is called off when the network has been seen to work after it.
FD_DEADMAN=deeploy-fd-deadman
FD_DEADMAN_AFTER=10min
FD_NET_TARGETS=(1.1.1.1 8.8.8.8 9.9.9.9)          # addresses, so that DNS plays no part
FD_XDP_WAIT=120                                   # seconds until XDP has to be on the card

_fd_tcp() { timeout 3 bash -c ": </dev/tcp/$1/443" 2>/dev/null; }      # mockable
# Does the network work? In each of three rounds, 5 s apart, one of the three answers.
fd_net_works() {
    local round ip answered
    for round in 1 2 3; do
        answered=0
        for ip in "${FD_NET_TARGETS[@]}"; do if _fd_tcp "$ip"; then answered=1; break; fi; done
        (( answered )) || return 1
        (( round == 3 )) || sleep 5
    done
}

# The kind of XDP program on an interface, as the kernel numbers it: 1 in the driver,
# 2 in the kernel; nothing when there is none.
_fd_xdp_mode() { ip -d -j link show "$1" 2>/dev/null | sed -n 's/.*"xdp":{"mode":\([0-9]*\).*/\1/p' | head -n 1 || true; }
_fd_xdp_appears() {                               # <interface> <seconds>
    local waited=0
    until [[ -n "$(_fd_xdp_mode "$1")" ]]; do
        (( waited < $2 )) || return 1
        sleep 2; waited=$((waited + 2))
    done
}

_fd_deadman_state() { systemctl show -p ActiveState --value "${FD_DEADMAN}.timer" 2>/dev/null || true; }
_fd_deadman_arm() {
    run systemctl stop "${FD_DEADMAN}.timer" 2>/dev/null || true
    run systemctl reset-failed "${FD_DEADMAN}.timer" "${FD_DEADMAN}.service" 2>/dev/null || true
    run systemd-run --unit="$FD_DEADMAN" --on-active="$FD_DEADMAN_AFTER" --timer-property=AccuracySec=1s /usr/bin/systemctl reboot || return 1
    [[ "$(_fd_deadman_state)" == active ]]
}
# Called off, and seen to be gone: systemd has to say "inactive" itself.
_fd_deadman_cancel() {
    [[ "$(_fd_deadman_state)" == inactive ]] || run systemctl stop "${FD_DEADMAN}.timer" || true
    [[ "$(_fd_deadman_state)" == inactive ]]
}

# What FireBAM and its start wrote since the last one: no colors, and no host name,
# which Firedancer puts into its lines.
fd_print_journal() {
    local host; host=$(uname -n 2>/dev/null || true)
    journalctl -u solana.service -n 40 -o cat --no-pager 2>/dev/null \
        | sed -e $'s/\x1b\\[[0-9;]*m//g' -e "s/${host:-no host name}/<host>/g" -e 's/^/    /' || true
}

# Is it good? Nothing when it is, else why not.
_fd_first_start_problem() {
    local nic; nic=$(fd_nic)
    if ! systemctl is-active --quiet solana.service 2>/dev/null; then echo "solana.service is not running"
    elif ! _fd_xdp_appears "$nic" "$FD_XDP_WAIT"; then echo "XDP did not appear on ${nic} within ${FD_XDP_WAIT} s"
    elif ! fd_net_works; then echo "the network does not work any more"
    elif ! systemctl is-active --quiet solana.service 2>/dev/null; then echo "solana.service was running, and is not any more"; fi
}

fd_first_start() {
    local why=""
    step "The first start of FireBAM, with a reboot armed in case it cuts the network"
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would check the network, arm a reboot in ${FD_DEADMAN_AFTER}, start solana.service, check the network again, call the reboot off and enable the unit"; return 0; fi
    if [[ "$(state_get fd_first_start "")" == armed ]]; then
        warn "The last first start did not end well: the network was not seen to work after it. Trying again."
    fi
    if systemctl is-enabled --quiet solana.service 2>/dev/null; then run systemctl disable solana.service; fi
    fd_net_works || fail "Refusing the first start: none of ${FD_NET_TARGETS[*]} answers on port 443 as it is, so a start that cuts the network could not be told from a good one. Nothing was started."

    state_set fd_first_start armed
    run sync                                      # a kernel panic right after the start must not take the mark with it
    if ! _fd_deadman_arm; then
        run systemctl stop "${FD_DEADMAN}.timer" 2>/dev/null || true
        state_clear fd_first_start
        fail "Refusing the first start: the reboot that would undo it could not be armed (systemd-run). Nothing was started."
    fi
    info "The box reboots by itself in ${FD_DEADMAN_AFTER} unless the network is seen to work after the start."
    run systemctl daemon-reload
    run systemctl start solana.service || why="it did not start"
    [[ -n "$why" ]] || why=$(_fd_first_start_problem)
    if [[ -n "$why" ]]; then
        fd_print_journal
        fail "The first start of FireBAM did not go well: ${why}. Nothing is undone here: within ${FD_DEADMAN_AFTER} of the start the box reboots by itself, and FireBAM stays down after that. If you can read this and the network works, 'systemctl stop ${FD_DEADMAN}.timer' keeps the box up. Then: $(deeploy_cmd) install --only 8"
    fi
    fd_first_start_done
}

# It went well: no reboot, and from now on FireBAM starts at boot.
fd_first_start_done() {
    _fd_deadman_cancel || fail "FireBAM runs and the network works, but the armed reboot could not be called off: the box is going to reboot, and FireBAM will not start by itself after that. Try 'systemctl stop ${FD_DEADMAN}.timer' at once."
    state_set fd_first_start ok
    run systemctl enable solana.service
    ok "FireBAM runs and the network works: no reboot is armed, and solana.service starts at boot from now on"
}

# Stopped means no process left in the unit's cgroup: Firedancer has some fifty, and one
# can outlive the others. A new FireBAM is not started beside it.
fd_unit_procs() { cat "${FD_CGROUP:-/sys/fs/cgroup/system.slice/solana.service}/cgroup.procs" 2>/dev/null || true; }

fd_start_service() {
    local first why; first=$(state_get fd_first_start "")
    if systemctl is-active --quiet solana.service 2>/dev/null; then
        ok "FireBAM is running already: it is not restarted"
        if [[ "$first" != ok ]] && ! is_dry_run; then      # started by hand, or by a run that was cut off before it could look
            why=$(_fd_first_start_problem)
            [[ -z "$why" || "$first" != armed ]] || fail "The first start of FireBAM did not go well: ${why}. The box reboots by itself, and FireBAM stays down after that."
            [[ -z "$why" ]] || fail "FireBAM runs, but not as it should: ${why}. So it was not set to start at boot. See 'journalctl -u solana.service'; once it is well, run this again."
            fd_first_start_done
        fi
    elif [[ -n "$(fd_unit_procs)" ]]; then
        fail "FireBAM is not started: solana.service is not running, but it still has processes. Wait a minute and run this again. If they are still there, reboot the box."
    elif [[ "$first" == ok ]]; then
        step "Starting FireBAM"
        run systemctl daemon-reload
        run systemctl enable solana.service
        run systemctl start solana.service
    else
        fd_first_start
    fi
}

# --- until it has caught up --------------------------------------------------
FD_CATCHUP_TIMEOUT="${FD_CATCHUP_TIMEOUT:-7200}"  # the first start downloads a snapshot of more than 100 GB
FD_CAUGHT_UP_SLOTS=50

_fd_slot() {                                      # <url> -> the slot it has processed, or nothing
    local out
    out=$(curl -sS -m 5 -H 'Content-Type: application/json' \
        -d '{"jsonrpc":"2.0","id":1,"method":"getSlot","params":[{"commitment":"processed"}]}' "$1" 2>/dev/null || true)
    printf '%s\n' "$out" | sed -nE 's/.*"result"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p'
}
# Sets _FD_LAG, the slots this box is behind (empty when that is not known), and
# _FD_LAG_SAYS, the same in words.
fd_lag_read() {
    local us them
    _FD_LAG=""
    them=$(_fd_slot "$DEFAULT_PUBLIC_RPC")
    us=$(_fd_slot "http://127.0.0.1:$(state_get rpc_port 8899)")
    if [[ -z "$us" ]]; then _FD_LAG_SAYS="no slot from the node's RPC: it answers once the snapshot is loaded"
    elif [[ -z "$them" ]]; then _FD_LAG_SAYS="no slot from the cluster's RPC, ${DEFAULT_PUBLIC_RPC} (us:${us})"
    else _FD_LAG=$((them - us)); _FD_LAG_SAYS="${_FD_LAG} slots behind (us:${us} them:${them})"; fi
}
# Twice, a minute apart: one reading can come just as the box passes the cluster's old slot.
fd_wait_catchup() {
    local start now first=""
    step "Waiting until FireBAM has caught up (the first time it downloads a snapshot: half an hour and more)"
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would compare the node's slot with the cluster's until it has caught up"; return 0; fi
    start=$(date +%s)
    while true; do
        now=$(date +%s)
        if (( now - start > FD_CATCHUP_TIMEOUT )); then warn "FireBAM has not caught up in ${FD_CATCHUP_TIMEOUT} s"; return 1; fi
        if ! systemctl is-active --quiet solana.service 2>/dev/null; then warn "solana.service is not active — not waiting any longer"; return 1; fi
        fd_lag_read
        if [[ -n "$_FD_LAG" ]] && (( _FD_LAG <= FD_CAUGHT_UP_SLOTS )); then
            if [[ -n "$first" ]] && (( now - first >= 60 )); then ok "caught up: ${_FD_LAG_SAYS}"; return 0; fi
            [[ -n "$first" ]] || first=$now
        else
            first=""
        fi
        info "catchup: ${_FD_LAG_SAYS} (${first:+once more after a minute; }elapsed $((now - start)) s)"
        sleep "$CATCHUP_INTERVAL"
    done
}

# --- the key move, printed ---------------------------------------------------
# The binary and the config of the FireBAM that runs; when none does, those of
# solana.service; before there is such a unit, those it will have. Into _FD_USED_BIN
# and _FD_USED_CONFIG.
_fd_in_use() {
    local line
    line=$(cat "${PROC_ROOT:-/proc}/$(_fdv_show MainPID)/cmdline" 2>/dev/null | tr '\0' ' ' || true)
    [[ "$line" == *" run --config "* ]] || line=$(_fd_unit_exec)
    [[ "$line" == *" run --config "* ]] || line="$(fd_bin) run --config $(fd_config)"
    read -r _FD_USED_BIN _ _ _FD_USED_CONFIG _ <<<"$line"
}

# DeePloy prints these steps and never runs one of them: it does not make, copy, move
# or pass on the staked key. Each command names the binary and the config in use: a
# command of another build, or with another config, does not find the running one's
# memory.
fd_print_swap_steps() {                           # [<the staked keypair's path>; none: it never is on this box]
    local bin config cli key=${1:-} vh=/root/vote_history-staked.bin base
    _fd_in_use; bin=$_FD_USED_BIN config=$_FD_USED_CONFIG; cli=$(deeploy_solana_bin); base=$(state_get fd_base /mnt/ledger/firedancer)
    info "     a) The OLD validator first: it stops voting as staked, by an identity without stake."
    info "          runs Agave:       agave-validator --ledger <old-ledger> set-identity <old-unstaked-keypair.json>"
    info "          runs Firedancer:  <its firedancer> set-identity <old-unstaked-keypair.json> --config <its config>"
    info "        Make sure that a restart of it comes back unstaked, and turn off any failover automation."
    info "     b) Bring its vote history here. It is no secret. On the old validator the file is:"
    info "          runs Agave:       <old-ledger>/vote_history-<staked-pubkey>.bin"
    info "          runs Firedancer:  vote_history-<staked-pubkey>.bin.bak, in its [paths] vote_history"
    info "        When it has stopped changing (the same sha256 twice), copy it and compare:"
    info "          ssh <old> 'sudo -n sha256sum <the file>; sleep 2; sudo -n sha256sum <the file>'"
    info "          ssh <old> 'sudo -n cat <the file>' | ssh <this-box> 'sudo -n tee ${vh} >/dev/null'"
    info "          ssh <this-box> 'sudo -n sha256sum ${vh}'      (the same sha256)"
    info "        Not into $(state_get fd_base /mnt/ledger/firedancer): the files there are FireBAM's own."
    info "     c) This box. Without the file Firedancer takes the identity for one that has never voted,"
    info "        and could vote against the votes the old validator cast:"
    if [[ -n "$key" ]]; then
        info "          ${bin} set-identity ${key} --vote-history-file ${vh} --config ${config}"
    else
        info "          ${bin} set-identity - --vote-history-file ${vh} --config ${config}"
        info "        With '-' it reads the key from its standard input, and the key never is on this disk."
    fi
    info "     d) Check it: the identity is the staked one, and the vote account's last vote moves on."
    info "          ${bin} get-identity --config ${config}"
    info "          ${cli}/solana vote-account $(state_get vote_account_pubkey '<vote account>') | grep -A 3 'Recent Votes'"
    info "     Any restart of FireBAM (a crash, a reboot) brings this box back on the sync identity, and it"
    info "     does not vote until you repeat step c. deeploy-fd-guard.service sees to it that such a start"
    info "     succeeds: Firedancer refuses to start while the sync identity's vote history is set aside, as it"
    info "     is after a key move, and the guard puts it back. Before you repeat step c, read what it did:"
    info "          journalctl -u deeploy-fd-guard.service"
    info "     If FireBAM stopped in the middle of a set-identity, the guard may have moved the staked key's"
    info "     vote_history-<staked-pubkey>.bin.swp to ${base}-vh-archive-<UTC>. Its line names the slots,"
    info "     and that file can be newer than this box's .bin. Pass a copy of the staked key's record with the"
    info "     highest slot: this box's vote_history-<staked-pubkey>.bin or its .bin.bak, the .bin.swp in the"
    info "     archive, or another node's, if that node has voted since."
}

fd_print_key_move() {                             # phase 5, and the summary
    local key=""
    [[ "$(state_get staked_key_mode file)" == offbox ]] || key=$(state_get staked_keypair "$(state_get solana_home /root/solana)/mainnet-validator-keypair.json")
    info "MANUAL: the move of the staked key, once FireBAM has caught up (DeePloy never makes, copies or passes it on):"
    if [[ -n "$key" ]]; then
        info "  1) Place the staked keypair at:  ${key}   (chmod 600)"
        info "  2) Move the identity:"
    else
        info "  The staked key stays off this box: DeePloy knows its pubkey only. Move the identity:"
    fi
    fd_print_swap_steps "$key"
}

fd_print_summary() {                              # <catchup rc> <verify rc>
    if is_dry_run; then
        step "DRY-RUN — the plan ends here"
        info "Nothing was installed or started. A real run prints the following when FireBAM has caught up."
    elif (( $1 != 0 )); then
        step "DEPLOYMENT INCOMPLETE — FireBAM has not caught up"
        info "  DO NOT move the staked key here: a staked identity goes to a synced node only."
        info "  Check:   systemctl status solana   and   journalctl -u solana -e"
        info "  Resume:  $(deeploy_cmd) install --resume   (it waits again; a running FireBAM is not restarted)"
        return 0
    else
        step "DEPLOYMENT COMPLETE"
        ok "FireBAM has caught up, on the unstaked sync identity."
        if (( $2 != 0 )); then warn "The verification found something — read it above, and run '$(deeploy_cmd) verify' before the key move."; fi
    fi
    info ""
    fd_print_key_move
    info ""
    if [[ "$(state_get dz_enabled false)" == true ]]; then info "DoubleZero: after the move, run  $(deeploy_cmd) dz-connect"; fi
    info "Vote account: $(state_get vote_account_pubkey '<unset>')"
}

# --- phase 8 -----------------------------------------------------------------
fd_start_run() {
    require_root
    fd_reboot_gate
    # shellcheck disable=SC2034  # read by start_precheck_disk (start.sh)
    ACCOUNTS_PATH=$(state_get fd_accounts "") SNAPSHOTS_PATH=$(state_get fd_snapshots "")
    start_precheck_disk
    fd_start_service
    local catchup_rc=0 verify_rc=0
    fd_wait_catchup || catchup_rc=$?
    fd_verify_run || verify_rc=$?
    fd_print_summary "$catchup_rc" "$verify_rc"
    (( catchup_rc == 0 )) || return 1             # not done: a resume waits again
}
