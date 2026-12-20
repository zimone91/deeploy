#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdrender.sh   (CLIENT=firebam: deeploy.sh render --out <dir>)
# What DeePloy would put on this box, in a directory of its own, beside what is on it
# now. For a box that runs FireBAM already, one set up by hand say. It makes that
# directory, and any of its parents that are missing, and writes only under it;
# nothing is started, stopped or set.
#
# It is a dry run of the phases' own functions, so it cannot come to differ from them.
# Two of the functions they all use have a stand-in here: a file that would be written
# goes under the directory, and a command that would be run is written down.
#
#   files/<path>    every file but GRUB's, under the path it would have on the box
#   commands.txt    the commands, in order
#   ufw.txt         the firewall's among them
#   preflight.txt   what phase 0 says of the hardware
#   compare.txt     the files, the kernel's parameters and the sysctl keys against what
#                   this box has; keys are cut to 4 characters in it
#   log.txt         what the phases' functions said
#
# Requires: every other module sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDRENDER_SOURCED:-}" ]] && return 0
_DEEPLOY_FDRENDER_SOURCED=1

_FD_RENDER_TMP=""                 # the temporary files; they go when DeePloy ends (_deeploy_on_exit)

# Before common_init: from here on this is a dry run, whose temporary files and whose
# record of its own state are in the directory too.
fd_render_open() {
    [[ -n "$RENDER_OUT" ]] || fail "render needs a directory to write into: ${DEEPLOY_CMD} render --out <dir>"
    [[ "$RENDER_OUT" == /* ]] || RENDER_OUT="$PWD/$RENDER_OUT"
    _cfg_validate_type path "$RENDER_OUT" || fail "--out ${RENDER_OUT}: the path may have letters, digits and ._-/ in it, and no .."
    [[ ! -e "$RENDER_OUT" ]] || fail "--out ${RENDER_OUT}: it is there already, and render writes only into a directory it has made"
    mkdir -p "$RENDER_OUT/.tmp" || fail "--out ${RENDER_OUT}: it could not be made"
    chmod 700 "$RENDER_OUT"
    _FD_RENDER_TMP="$RENDER_OUT/.tmp"
    export TMPDIR="$_FD_RENDER_TMP"
    # shellcheck disable=SC2034  # common.sh reads them
    DRY_RUN=1 NONINTERACTIVE=1
}

# GRUB's file is left out: a provider's token can be on its line, and compare.txt has
# what DeePloy would change there.
# shellcheck disable=SC2329  # called by the functions of the phases
_fd_render_stand_in() {
    run() { printf '%s\n' "$*" >>"$RENDER_OUT/commands.txt"; }
    _commit() {                                   # <file> <a file with the new content> ...
        if [[ "$1" != "${GRUB_FILE:-/etc/default/grub}" ]]; then
            mkdir -p "$RENDER_OUT/files$(dirname "$1")"
            cat "$2" >"$RENDER_OUT/files$1"
        fi
        rm -f "$2"
    }
}
_fd_render_plain() { sed -e $'s/\x1b\\[[0-9;]*m//g' "$@"; }          # without the colours

# --- what it has to know -----------------------------------------------------
# What the phases would have recorded. A box set up by hand has no such record: then
# from deeploy.conf, the mounts and the card, into the dry run's own state.
_fd_render_default() { [[ -n "$(state_get "$1" "")" || -z "$2" ]] || state_set "$1" "$2"; }      # <state key> <value>
_fd_render_values() {
    local layout; layout=$(state_get disk_layout "")
    if [[ -z "$layout" ]]; then
        if _disk_is_mounted "$LEDGER_MOUNT" && _disk_is_mounted "$ACCOUNTS_MOUNT"; then layout=two-nvme
        elif _disk_is_mounted "$DATA_MOUNT"; then layout=raid-volume
        else fail "nothing is mounted on ${LEDGER_MOUNT} and ${ACCOUNTS_MOUNT}, nor on ${DATA_MOUNT}, so where FireBAM's data would be is not known"; fi
    fi
    _fd_data_paths "$layout" || fail "the disk layout ${layout} has no place for FireBAM's data"
    # shellcheck disable=SC2034  # _keys_pubkey reads it
    SOLANA_BIN="$(deeploy_solana_bin)"
    _fd_render_default disk_layout         "$layout"
    _fd_render_default fd_base             "$_FD_BASE"
    _fd_render_default fd_snapshots        "$_FD_SNAPSHOTS"
    _fd_render_default fd_accounts         "$_FD_ACCOUNTS"
    _fd_render_default fd_nic              "$(_fd_default_nic)"
    _fd_render_default nic_driver          "$(_fd_nic_driver "$(fd_nic)")"
    _fd_render_default fd_hk               "$(_fd_hk_cpus)"
    _fd_render_default dz_enabled          "${DZ_ENABLED:-}"
    _fd_render_default vote_account_pubkey "${VOTE_ACCOUNT_PUBKEY:-}"
    _fd_render_default sync_identity       "${UNSTAKED_KEYPAIR:-${SOLANA_HOME:-/root/solana}/unstaked-identity.json}"
    if [[ -z "$(state_get sync_pubkey "")" ]]; then          # the key file is read only when its pubkey is not recorded
        _fd_render_default sync_pubkey     "$(_keys_pubkey "$(state_get sync_identity)")"
    fi
    [[ -n "$(state_get vote_account_pubkey "")" ]] || fail "the vote account is not known: put VOTE_ACCOUNT_PUBKEY into a deeploy.conf, and give it with --config"
}

# How many huge pages FireBAM needs, its binary says; phase 6 asks it. Not beside a
# Firedancer that runs: then, and without the binary, it is what the running kernel
# was started with.
_fd_render_memory() {
    local bin config kb why pages
    bin=$(fd_bin)
    if fd_runs; then why="FD running"
    elif [[ ! -x "$bin" ]]; then why="there is no ${bin}"
    else
        config=$(_mktemp)                         # Firedancer opens the log its config names: one in here
        sed 's#^    path = ".*"$#    path = "'"$TMPDIR"'/firedancer.log"#' "$RENDER_OUT/files$(fd_config)" >"$config"
        if fd_mem_read "$bin" "$config"; then
            kb=$(awk '/^MemTotal:/{print $2; exit}' "${PROC_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)
            pages=$(( _FD_MEM_1G + $(_fd_spare_pages $(( ${kb:-0} / 1048576 ))) ))
            state_set fd_hugepages "$pages"
            state_set fd_tile_cpus "$_FD_MEM_CPUS"
            echo "MEM       ${_FD_MEM_1G} huge pages of 1 GiB and ${_FD_MEM_2M} of 2 MiB, says ${bin}; ${pages} of 1 GiB with the spare ones" >"$TMPDIR/memory"
            return 0
        fi
        why="${bin} refused the config: ${_FD_MEM_WHY//$'\n'/; }"
    fi
    pages=$(_install_read_cmdline | tr ' ' '\n' | sed -n 's/^hugepages=//p' | tail -n 1)
    if [[ -n "$pages" ]]; then state_set fd_hugepages "$pages"; fi
    echo "MEM       SKIPPED (${why}): ${pages:-no} huge pages, LIVE, from the running kernel's command line" >"$TMPDIR/memory"
}

# --- the files ---------------------------------------------------------------
# Each in a shell of its own, so one that refuses ends nothing but itself.
_fd_render_step() {                               # <what> <function>
    if ! ( "$2" ) >"$TMPDIR/said" 2>&1; then
        warn "not rendered: ${1}"
        echo "NOT RENDERED ${1}: $(_fd_render_plain "$TMPDIR/said" | sed -n 's/^ *\[FAIL\] //p' | tail -n 1)" >>"$TMPDIR/missing"
    fi
    _fd_render_plain "$TMPDIR/said" >>"$RENDER_OUT/log.txt"
}
_fd_render_config() {
    fd_cfg_resolve
    write_file "$(fd_config)" "$(fd_cfg_text)"$'\n' 0644
    _fd_render_memory
}
_fd_render_doublezero() { if [[ "$(state_get dz_enabled false)" == true ]]; then dz_env_override; fi; }
_fd_render_files() {
    _fd_render_step "apt"                       fd_no_unattended_upgrades
    _fd_render_step "needrestart"               base_needrestart
    _fd_render_step "chrony"                    _time_sources
    _fd_render_step "the firewall"              base_firewall
    _fd_render_step "core dumps"                fd_no_core_dumps
    _fd_render_step "sysctl"                    fd_sysctl
    _fd_render_step "the governor"              fd_governor
    _fd_render_step "the housekeeping CPUs"     fd_hk_unit
    _fd_render_step "XFS"                       _disk_tune_xfs
    _fd_render_step "FireBAM's config"          _fd_render_config
    _fd_render_step "solana.service"            fd_unit_install
    _fd_render_step "the start guard"           fd_guard_install
    _fd_render_step "the kernel's command line" fd_grub
    _fd_render_step "the network card"          fd_nic_run
    _fd_render_step "DoubleZero"                _fd_render_doublezero
}

# What phase 0 can say without a question, a ping or a look into the disks.
_fd_render_preflight() {
    _PF_HARD=0 _PF_WARN=0 _FD_TIER=1 _FD_TIER2=()
    _pf_check_platform
    _fd_pf_kernel
    _fd_pf_cpu
    _fd_pf_memory
    _fd_pf_nic
    info "${_PF_WARN} warning(s), ${_PF_HARD} blocking issue(s); hardware tier ${_FD_TIER}"
}

# --- the comparison ----------------------------------------------------------
# The file of this box to hold a rendered one against: what does its work here, or the
# one of that name. Nothing when there is neither.
_fd_render_live_unit() { grep -lE '^ExecStart *= *.*/(firedancer|fdctl) run( |$)' "$FD_UNIT_DIR"/*.service 2>/dev/null | head -n 1 || true; }
_fd_render_with_dropins() { cat "$1" "$1.d"/*.conf 2>/dev/null || true; }      # <unit>; of two lines that set the same, the last one counts
_fd_render_live() {                               # <path>
    local unit live=""; unit=$(_fd_render_live_unit)
    case "$1" in
        "$(fd_unit_file)") printf '%s' "$unit"; return 0 ;;
        "$(fd_config)")    if [[ -n "$unit" ]]; then live=$(_fd_render_with_dropins "$unit" | sed -n 's/^ExecStart *=.* run .*--config \([^ ]*\).*/\1/p' | tail -n 1); fi ;;
    esac
    if [[ -z "$live" && -f "$1" ]]; then live=$1; fi
    if [[ -z "$live" && "$1" == "$(fd_logrotate_file)" ]]; then live=$(grep -l 'firedancer\.log' "$(dirname "$1")"/* 2>/dev/null | head -n 1 || true); fi
    printf '%s' "$live"
}
# Without the comments and the empty lines; the two names of the service, and the two
# places of the binary, made one; keys cut to 4 characters.
_fd_render_norm() {
    sed -E -e '/^[[:space:]]*(#|\/\/|$)/d' -e 's#(solana|firebam)\.service#<unit>#g' -e 's#/bin/firedancer#/firedancer#g' \
        -e 's/([1-9A-HJ-NP-Za-km-z]{4})[1-9A-HJ-NP-Za-km-z]{28,40}/\1../g' "$@"
}
_FD_RENDER_TOML='
import re, sys, tomllib
def flat(d, at=""):
    for k, v in d.items():
        if isinstance(v, dict):
            yield from flat(v, at + k + ".")
        else:
            yield at + k, v
def show(v):
    return re.sub("[1-9A-HJ-NP-Za-km-z]{32,44}", lambda m: m.group(0)[:4] + "..", repr(v))
ours, live = (dict(flat(tomllib.load(open(f, "rb")))) for f in sys.argv[1:3])
for k, v in ours.items():
    if k not in live:
        print("  - %s = %s" % (k, show(v)))
    elif live[k] != v:
        print("  ! %s = %s   live: %s" % (k, show(v), show(live[k])))
for k, v in live.items():
    if k not in ours:
        print("  + %s = %s" % (k, show(v)))
print("  %d keys are the same" % sum(k in live and live[k] == v for k, v in ours.items()))
'
_fd_render_compare_files() {
    local f path live
    while IFS= read -r f; do
        path=${f#"$RENDER_OUT/files"}
        live=$(_fd_render_live "$path")
        if [[ -z "$live" || ! -f "$live" ]]; then echo "NOT HERE  ${path}"; continue; fi
        _fd_render_with_dropins "$live" | _fd_render_norm >"$TMPDIR/live"
        _fd_render_norm "$f" >"$TMPDIR/ours"
        if [[ "$path" == "$(fd_config)" ]]; then
            echo "CONFIG    ${path}, here ${live}"
            python3 -I -B -c "$_FD_RENDER_TOML" "$f" "$live" 2>&1 || echo "  could not be compared"
        elif cmp -s "$TMPDIR/ours" "$TMPDIR/live"; then
            echo "SAME      ${path}, here ${live}"
        else
            echo "DIFFERS   ${path}, here ${live}"
            diff -U 0 "$TMPDIR/ours" "$TMPDIR/live" | sed -e 1,2d -e '/^@@/d' -e 's/^/  /' || true
        fi
    done < <(find "$RENDER_OUT/files" -type f | sort)
}
# The parameters DeePloy manages. Of any other, only how many there are.
_fd_render_compare_kernel() {
    local want have hk token others=0
    hk=$(_fd_hk_cpus)
    want=" $(_fd_grub_params "$(_fd_iso_cpus "$hk")" "$hk" "$(state_get fd_hugepages "?")") "
    have=" $(_install_read_cmdline | tr '\n' ' ') "
    echo "KERNEL    the running kernel's command line"
    for token in $want; do
        if [[ "$have" == *" $token "* ]]; then echo "  = ${token}"; else echo "  - ${token}"; fi
    done
    for token in $have; do
        if [[ "$want" == *" $token "* ]]; then :
        elif _disk_in_list "${token%%=*}" "${TUNING_MANAGED_GRUB_KEYS[@]}" "${FD_GRUB_KEYS[@]}"; then echo "  + ${token}"
        else others=$((others + 1)); fi
    done
    echo "  ${others} other parameter(s), which would stay"
}
_fd_render_compare_sysctl() {
    local file key want have
    echo "SYSCTL    the kernel's values now"
    for file in "$FD_SYSCTL_FILE" "$FD_CORE_SYSCTL" "$XFS_SYSCTL_FILE"; do
        [[ -f "$RENDER_OUT/files$file" ]] || continue
        while IFS='=' read -r key want; do
            key=${key// /}; want=$(xargs <<<"$want")
            have=$(xargs 2>/dev/null <"${PROC_SYS:-/proc/sys}/${key//.//}" || true)
            if [[ "$have" == "$want" ]]; then echo "  = ${key} = ${want}"; else echo "  ! ${key} = ${want}   live: ${have:-unknown}"; fi
        done < <(grep -E '^[a-z]' "$RENDER_OUT/files$file")
    done
}
_fd_render_compare_rings() {
    local want; want=$(state_get fd_rings "")
    if [[ -n "$want" ]]; then echo "RINGS     $(fd_nic): rx and tx ${want}   live: $(_fd_rings_now "$(fd_nic)")"; fi
}

# --- render ------------------------------------------------------------------
_fd_render_count() { grep -cE "^($1) " "$RENDER_OUT/compare.txt" || true; }
fd_render_run() {
    require_root
    client_is_fd || fail "render is for a FireBAM box: put CLIENT=\"firebam\" into a deeploy.conf, and give it with --config"
    _fd_render_values
    mkdir "$RENDER_OUT/files"
    _fd_render_stand_in
    : >"$RENDER_OUT/commands.txt"; : >"$TMPDIR/missing"
    _fd_render_files
    { ( _fd_render_preflight ) 2>&1 || true; } | _fd_render_plain >"$RENDER_OUT/preflight.txt"
    grep '^ufw ' "$RENDER_OUT/commands.txt" >"$RENDER_OUT/ufw.txt" || true
    {
        echo "# DeePloy ${DEEPLOY_VERSION} for FireBAM $(fd_tag), $(date -u '+%Y-%m-%d %H:%M:%S')Z"
        echo "# - DeePloy has it, this box does not; + the other way round; ! another value; = the same"
        cat "$TMPDIR/missing"
        cat "$TMPDIR/memory" 2>/dev/null || true
        _fd_render_compare_kernel
        _fd_render_compare_sysctl
        _fd_render_compare_rings
        _fd_render_compare_files
    } >"$RENDER_OUT/compare.txt"
    info "$(find "$RENDER_OUT/files" -type f | wc -l | tr -d ' ') files in ${RENDER_OUT}/files: $(_fd_render_count SAME) as they are here, $(_fd_render_count 'DIFFERS|CONFIG') to compare, $(_fd_render_count 'NOT HERE') not here"
    [[ ! -s "$TMPDIR/missing" ]] || fail "some of it could not be rendered: ${RENDER_OUT}/compare.txt says what, ${RENDER_OUT}/log.txt says more"
    ok "The comparison: ${RENDER_OUT}/compare.txt"
}
