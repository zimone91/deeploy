#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdcfg.sh   (CLIENT=firebam, phase 6: the config and the memory)
# Writes /opt/firebam/<tag>/config.toml, and installs it only after the binary
# phase 4 built has read it: Firedancer does not start on a key it does not know.
# 'firedancer mem' is that read, and it says how many huge pages it needs.
#
# The file holds only what DeePloy decides. Every other key keeps the default of
# the release (src/app/firedancer/config/default.toml in its source). It names
# the sync identity: every start DeePloy makes is on the unstaked key.
#
# Requires: common.sh, constants.sh, config.sh (the types), fd.sh and
# fdpreflight.sh (the memory arithmetic) sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDCFG_SOURCED:-}" ]] && return 0
_DEEPLOY_FDCFG_SOURCED=1

# The size of the accounts index. The default, 1.3 billion, is nearly what mainnet
# holds (1.24 billion on 2026-12-11, about a million more every day), and
# Firedancer dies when the index is full.
FD_MAX_ACCOUNTS=1600000000
FD_BAM_PORT=50055                 # BAM's port, for a BAM_URL that names none
FD_WARN_NORMAL_GIB=85             # memory left outside the huge pages: below it, a warning (FD_MIN_NORMAL_GIB refuses)

# --- what goes into it -------------------------------------------------------
# From deeploy.conf or the environment, else what an earlier run recorded, else the
# default. Sets the _FDC_* values and records the choices.
fd_cfg_resolve() {
    local default missing=""
    _FDC_TELEMETRY="${FD_TELEMETRY:-$(state_get fd_telemetry false)}"
    _FDC_DZ="$(state_get dz_enabled false)"       # decided in phase 1
    _FDC_BASE="$(state_get fd_base "")"
    _FDC_SNAPSHOTS="$(state_get fd_snapshots "")"
    _FDC_ACCOUNTS="$(state_get fd_accounts "")"
    [[ -n "$_FDC_BASE" && -n "$_FDC_SNAPSHOTS" && -n "$_FDC_ACCOUNTS" ]] || fail "FireBAM's data directories are not recorded (run phase 3 first)"
    _FDC_IDENTITY="$(state_get sync_identity "")"
    _FDC_VOTE="$(state_get vote_account_pubkey "")"
    [[ -n "$_FDC_IDENTITY" && -n "$_FDC_VOTE" ]] || fail "the sync identity or the vote account is not recorded (run phase 5 first)"
    _FDC_NIC="$(fd_nic)"
    _FDC_DRIVER="$(state_get nic_driver "")"
    [[ -n "$_FDC_NIC" && -n "$_FDC_DRIVER" ]] || fail "the network card is not recorded (run phase 0 first)"
    _FDC_GOSSIP_PORT="${GOSSIP_PORT:-$(state_get gossip_port 8001)}"
    _FDC_RPC_PORT="${RPC_PORT:-$(state_get rpc_port 8899)}"

    # FireBAM takes its blocks from BAM; the block engine stays for the tips.
    [[ "${MEV_MODE:-bam}" == bam ]] || fail "MEV_MODE=${MEV_MODE} is not for a FireBAM box: FireBAM works with BAM. Set MEV_MODE=\"bam\"."
    _FDC_BAM_URL="${BAM_URL:-$(state_get bam_url "$(state_get suggested_bam_url "")")}"
    _FDC_BLOCK_ENGINE_URL="${BLOCK_ENGINE_URL:-$(state_get block_engine_url "$(state_get suggested_block_engine_url "")")}"
    _FDC_SHRED_RECEIVER="${SHRED_RECEIVER_ADDRESS:-$(state_get shred_receiver "$(state_get suggested_shred_receiver "")")}"
    [[ -n "$_FDC_BAM_URL" ]]          || missing+=" BAM_URL"
    [[ -n "$_FDC_BLOCK_ENGINE_URL" ]] || missing+=" BLOCK_ENGINE_URL"
    [[ -n "$_FDC_SHRED_RECEIVER" ]]   || missing+=" SHRED_RECEIVER_ADDRESS"
    [[ -z "$missing" ]] || fail "MEV endpoints unset (${missing# }) — the region scan likely failed. Set them in deeploy.conf and run again."

    default="$(state_get commission_bps "")"
    _cfg_validate_type bps "$default" || default=0
    if [[ -z "${COMMISSION_BPS:-}" ]]; then
        ask "Validator MEV commission in bps (0 is required by many pools)" "$default"
        COMMISSION_BPS="$REPLY"
    fi
    _FDC_COMMISSION="$COMMISSION_BPS"
    _fd_cfg_assert_safe || fail "the config was not written: the value(s) above do not belong in it"

    state_set fd_telemetry     "$_FDC_TELEMETRY"
    state_set gossip_port      "$_FDC_GOSSIP_PORT"
    state_set rpc_port         "$_FDC_RPC_PORT"
    state_set mev_mode         bam
    state_set bam_url          "$_FDC_BAM_URL"
    state_set block_engine_url "$_FDC_BLOCK_ENGINE_URL"
    state_set shred_receiver   "$_FDC_SHRED_RECEIVER"
    state_set commission_bps   "$_FDC_COMMISSION"
}

# Each value against its type before it goes into the file. None of these types
# lets in a quote, a backslash or a newline, so no value can leave its string.
_fd_cfg_assert_safe() {
    local bad=""
    _cfg_validate_type bool     "$_FDC_TELEMETRY"        || bad+=" FD_TELEMETRY"
    _cfg_validate_type bool     "$_FDC_DZ"               || bad+=" DZ_ENABLED"
    _cfg_validate_type path     "$_FDC_BASE"             || bad+=" fd_base"
    _cfg_validate_type path     "$_FDC_SNAPSHOTS"        || bad+=" fd_snapshots"
    _cfg_validate_type path     "$_FDC_ACCOUNTS"         || bad+=" fd_accounts"
    _cfg_validate_type path     "$_FDC_IDENTITY"         || bad+=" sync_identity"
    _cfg_validate_type pubkey   "$_FDC_VOTE"             || bad+=" VOTE_ACCOUNT_PUBKEY"
    _cfg_validate_type word     "$_FDC_NIC"              || bad+=" fd_nic"
    _cfg_validate_type port     "$_FDC_GOSSIP_PORT"      || bad+=" GOSSIP_PORT"
    _cfg_validate_type port     "$_FDC_RPC_PORT"         || bad+=" RPC_PORT"
    _cfg_validate_type url      "$_FDC_BAM_URL"          || bad+=" BAM_URL"
    _cfg_validate_type url      "$_FDC_BLOCK_ENGINE_URL" || bad+=" BLOCK_ENGINE_URL"
    _cfg_validate_type hostport "$_FDC_SHRED_RECEIVER"   || bad+=" SHRED_RECEIVER_ADDRESS"
    _cfg_validate_type bps      "$_FDC_COMMISSION"       || bad+=" COMMISSION_BPS"
    [[ -z "$bad" ]] || { warn "not valid:${bad}"; return 1; }
}

# --- the file ----------------------------------------------------------------
# BAM's url with its port: http://host -> http://host:50055. One that names a port,
# or a path, stays as it is.
_fd_bam_url() {
    local url=${1%/}
    case "${url#*://}" in
        *:*|*/*) printf '%s' "$url" ;;
        *)       printf '%s:%s' "$url" "$FD_BAM_PORT" ;;
    esac
}

# [net.xdp], by the driver. "simple" always: "dedicated" queues leave out GRE, which
# DoubleZero's packets come in. (With it Firedancer does not read listen_gre, which is
# there for whoever reads the file.) mlx5_core and bnxt_en get what they have run with
# under stake. For any other driver the mode is Firedancer's own choice, and that goes for
# ice too: with zero-copy on it, some kernels let a packet from the network corrupt their
# memory, so Firedancer does not choose it (firedancer-io/firedancer#11245), and v26.12.0
# does not start with zero-copy "true" on ice, i40e or bnxt_en.
_fd_cfg_xdp() {                                   # <driver>
    local mode zero_copy
    case "$1" in
        mlx5_core) mode=drv zero_copy=true ;;
        bnxt_en)   mode=skb zero_copy=false ;;
        *)         mode="" ;;
    esac
    if [[ -n "$mode" ]]; then
        printf '        xdp_mode = "%s"\n' "$mode"
        printf '        xdp_zero_copy = "%s"\n' "$zero_copy"
        printf '        native_bond = "false"\n'
        printf '        poll_mode = "softirq"\n'
    fi
    printf '        rss_queue_mode = "simple"\n'
    if [[ "$_FDC_DZ" == true ]]; then printf '        listen_gre = "true"\n'; fi
}

# "a", "b" from the arguments
_fd_toml_list() { local x out=""; for x in "$@"; do out="${out:+$out, }\"$x\""; done; printf '[%s]' "$out"; }

fd_cfg_text() {
    local e entrypoints="" shreds=("$_FDC_SHRED_RECEIVER")
    for e in "${MAINNET_ENTRYPOINTS[@]}"; do entrypoints+="        \"${e}\","$'\n'; done
    if [[ "$_FDC_DZ" == true ]]; then shreds+=("$DZ_MULTICAST_SHRED"); fi
    cat <<EOT
# Generated by DeePloy for FireBAM $(fd_tag) — regenerate via: ${DEEPLOY_CMD} install --only 6
# Only what DeePloy decides is here. Every other key has the release's default:
# src/app/firedancer/config/default.toml in its source.

name = "fd1"
user = "${FD_USER}"
telemetry = ${_FDC_TELEMETRY}

[paths]
    base = "${_FDC_BASE}"
    # The unstaked sync identity. The staked key is never named here.
    identity_key = "${_FDC_IDENTITY}"
    vote_account = "${_FDC_VOTE}"
    snapshots = "${_FDC_SNAPSHOTS}"
    accounts = "${_FDC_ACCOUNTS}"
    shredb = "${_FDC_BASE}/shreds.db"
    vote_history = "${_FDC_BASE}"

[log]
    path = "${_FDC_BASE}/firedancer.log"

[gossip]
    entrypoints = [
${entrypoints}    ]
    port = ${_FDC_GOSSIP_PORT}

[consensus]
    expected_genesis_hash = "${MAINNET_GENESIS_HASH}"

[snapshots]
    min_download_speed_mibs = 20
    wait_for_peers_timeout_seconds = 600
    max_retry_abort = 10
    [snapshots.sources.gossip]
        allow_any = false
        allow_list = $(_fd_toml_list "${MAINNET_KNOWN_VALIDATORS[@]}")

[accounts]
    # The default, 1.3 billion, is nearly what mainnet holds, and Firedancer dies
    # when the index is full.
    max_accounts = ${FD_MAX_ACCOUNTS}

[layout]
    affinity = "auto"

[net]
    provider = "xdp"
    interface = "${_FDC_NIC}"
    [net.xdp]
$(_fd_cfg_xdp "$_FDC_DRIVER")

[tiles.shred]
    additional_shred_destinations_leader = $(_fd_toml_list "${shreds[@]}")

# With BAM connected this one receives nothing, but it carries the tip settings.
[tiles.bundle]
    enabled = true
    url = "${_FDC_BLOCK_ENGINE_URL}"
    tip_distribution_program_addr = "${JITO_TIP_DISTRIBUTION_PROGRAM}"
    tip_payment_program_addr = "${JITO_TIP_PAYMENT_PROGRAM}"
    tip_distribution_authority = "${JITO_MERKLE_ROOT_AUTHORITY}"
    commission_bps = ${_FDC_COMMISSION}

[tiles.bam]
    enabled = true
    url = "$(_fd_bam_url "$_FDC_BAM_URL")"

[tiles.gui]
    enabled = false

[tiles.rpc]
    enabled = true
    rpc_listen_address = "127.0.0.1"
    rpc_listen_port = ${_FDC_RPC_PORT}

# On by default, and then it listens on every interface, port 8010.
[failover]
    enabled = false
EOT
}

# --- the binary reads it -----------------------------------------------------
# 'firedancer mem' on a config. 0: the pages it needs in _FD_MEM_1G and _FD_MEM_2M,
# the CPUs of its tiles in _FD_MEM_CPUS ("1-23,25-47"; a tile without one is not in
# it). 1: what Firedancer said against it in _FD_MEM_WHY.
fd_mem_read() {                                   # <binary> <config>
    local out err rc=0
    _FD_MEM_1G="" _FD_MEM_2M="" _FD_MEM_CPUS="" _FD_MEM_WHY=""
    out=$(_mktemp); err=$(_mktemp)
    "$1" mem --config "$2" >"$out" 2>"$err" || rc=$?
    if (( rc == 0 )); then
        _FD_MEM_1G=$(awk '/Required Gigantic Pages/ {print $NF; exit}' "$out")
        _FD_MEM_2M=$(awk '/Required Huge Pages/ {print $NF; exit}' "$out")
        _FD_MEM_CPUS=$(awk '/ Tiles \([0-9]+\) / {t = 1; next} t && $1 ~ /^[0-9]+$/ && $7 ~ /^[0-9]+$/ {print $7}' "$out" | sort -nu | _compress_ranges)
        if ! [[ "$_FD_MEM_1G" =~ ^[0-9]+$ && "$_FD_MEM_2M" =~ ^[0-9]+$ && -n "$_FD_MEM_CPUS" ]]; then
            rc=1; _FD_MEM_WHY="its output does not say how many huge pages it needs and where its tiles run"
        fi
    else
        _FD_MEM_WHY=$(sed -e $'s/\x1b\\[[0-9;]*m//g' "$err" | grep -E '^(WARNING|ERR|CRIT|ALERT|EMERG)' | sed -E 's/^([A-Z]+) +[0-9].* ([a-zA-Z0-9_]+\.c\([0-9]+\): )/\1: \2/' | tail -n 5 || true)
        [[ -n "$_FD_MEM_WHY" ]] || _FD_MEM_WHY="it exited ${rc} and said nothing"
    fi
    rm -f "$out" "$err"
    return "$rc"
}

fd_cfg_install() {
    local text tmp bin config
    bin=$(fd_bin); config=$(fd_config)
    step "FireBAM's config (${config})"
    text=$(fd_cfg_text)$'\n'
    if is_dry_run; then
        info "${C_DIM}[dry-run]${C_NC} would have ${bin} read the config before it is written"
        write_file "$config" "$text" 0644
        return 0
    fi
    [[ -x "$bin" ]] || fail "there is no ${bin}: phase 4 builds it, and it has to read the config before that is written"
    tmp=$(_mktemp)
    printf '%s' "$text" >"$tmp"; chmod 644 "$tmp"
    if ! fd_mem_read "$bin" "$tmp"; then
        rm -f "$tmp"
        fail "FireBAM $(fd_tag) does not accept the config DeePloy made, so it was not written. It said:
${_FD_MEM_WHY}"
    fi
    rm -f "$tmp"
    write_file "$config" "$text" 0644
    state_set fd_config "$config"
    ok "FireBAM $(fd_tag) reads it"
}

# --- is there the memory -----------------------------------------------------
# What Firedancer needs, from its own count; and what is left for the kernel, the
# page cache and everything else once the huge pages are set aside at boot. The
# spare 1 GiB pages are for the next release: they can be had only at a boot.
fd_mem_gate() {
    local kb gib spare normal
    is_dry_run && { info "${C_DIM}[dry-run]${C_NC} would count FireBAM's huge pages and the memory left beside them"; return 0; }
    kb=$(awk '/^MemTotal:/{print $2; exit}' "${PROC_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)
    [[ "$kb" =~ ^[0-9]+$ ]] || fail "could not read MemTotal, so whether FireBAM's huge pages fit is not known"
    gib=$(( kb / 1048576 ))
    spare=$(_fd_spare_pages "$gib")
    normal=$(_fd_normal_gib "$gib" "$_FD_MEM_1G" "$_FD_MEM_2M")
    info "FireBAM needs ${_FD_MEM_1G} pages of 1 GiB and ${_FD_MEM_2M} of 2 MiB; with ${spare} spare of 1 GiB, ${normal} GiB of ${gib} is left for everything else"
    if (( normal < FD_MIN_NORMAL_GIB )); then
        fail "Refusing: ${normal} GiB left beside FireBAM's huge pages is too little (${FD_MIN_NORMAL_GIB} at least). This box has ${gib} GiB."
    elif (( normal < FD_WARN_NORMAL_GIB )); then
        warn "${normal} GiB left beside FireBAM's huge pages: less than on any box it has run on"
    fi
    state_set fd_pages_1g  "$_FD_MEM_1G"
    state_set fd_pages_2m  "$_FD_MEM_2M"
    state_set fd_hugepages "$(( _FD_MEM_1G + spare ))"
    state_set fd_tile_cpus "$_FD_MEM_CPUS"
}

# --- phase 6 -----------------------------------------------------------------
fd_validatorcfg_run() {
    require_root
    fd_nsenter_gate                               # before anything is written or recorded
    fd_cfg_resolve
    fd_cfg_install
    fd_mem_gate
    fd_unit_install
    fd_guard_install
    fd_grub
}
