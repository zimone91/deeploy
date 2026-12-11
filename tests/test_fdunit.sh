#!/usr/bin/env bash
# Self-contained tests for lib/fdunit.sh (CLIENT=firebam: solana.service and the
# log's rotation): no root, no systemd. Commands are recorded, never run.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never
unset CLIENT FIREBAM_TAG FD_ROOT
SOLANA_SERVICE="$WORK/solana.service"; LOGROTATE_FILE="$WORK/logrotate"

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
CMDS="$WORK/cmds"
run() { printf '%s\n' "$*" >>"$CMDS"; }
said() { grep -c -- "$1" "$WORK/out"; }
box() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d" "$SOLANA_SERVICE" "$LOGROTATE_FILE"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; : >"$CMDS"
        state_set disk_layout two-nvme; state_set fd_base /mnt/ledger/firedancer; LOADED=loaded MOUNTS="/mnt/ledger /mnt/accounts /" ACTIVE=no; }
systemctl() {                                     # what systemd answers; the changes go through run()
    case "$*" in
        "show -p LoadState --value solana.service") echo "$LOADED" ;;
        "show -p RequiresMountsFor --value solana.service") echo "$MOUNTS" ;;
        "is-active --quiet solana.service") [[ "$ACTIVE" == yes ]] ;;
        *) echo "unexpected systemctl $*" >>"$CMDS" ;;
    esac
}
install() { ( fd_unit_install ) >"$WORK/out" 2>&1; }

echo "== the unit =="
box; install; RC=$?
BIN=/opt/firebam/v26.11.3/bin/firedancer CFG=/opt/firebam/v26.11.3/config.toml
check "it is written, 0644, and systemd reloaded; nothing is started or enabled" "$RC|$(deeploy_path_mode "$SOLANA_SERVICE")|$(tr '\n' ';' <"$CMDS")" "0|644|systemctl daemon-reload;"
check "the whole of it" "$(cat "$SOLANA_SERVICE")" "[Unit]
Description=FireBAM v26.11.3, Solana mainnet validator (DeePloy)
Wants=network-online.target
After=network-online.target
RequiresMountsFor=/mnt/ledger /mnt/accounts
StartLimitIntervalSec=3600
StartLimitBurst=3

[Service]
Type=simple
WorkingDirectory=/
ExecStartPre=$BIN configure init hugetlbfs sysctl ethtool-channels ethtool-offloads ethtool-loopback irq-balance irq-affinity kworkers nohz-full rcu-nocbs console snapshots --config $CFG
ExecStart=$BIN run --config $CFG
Restart=on-failure
RestartSec=30
TimeoutStartSec=600
TimeoutStopSec=120
# No core files: the validator's memory holds its identity key.
LimitCORE=0

[Install]
WantedBy=multi-user.target"
check "no User=: Firedancer drops its privileges itself" "$(grep -c '^User=' "$SOLANA_SERVICE")" "0"
box; state_set firebam_tag v26.11.4; state_set disk_layout raid-volume; state_set fd_base /mnt/data/firedancer; MOUNTS="/ /mnt/data"; install
check "another release, one data array -> its binary, config and mount" "$?|$(grep -c 'v26.11.4/bin/firedancer' "$SOLANA_SERVICE")|$(grep -c 'v26.11.3' "$SOLANA_SERVICE")|$(grep '^RequiresMountsFor' "$SOLANA_SERVICE")" "0|2|0|RequiresMountsFor=/mnt/data"
check "needrestart's override names this unit" "$(deeploy_needrestart_override | grep -c 'qr(^solana\\.service\$)')" "1"

echo "== systemd reads it back =="
box; LOADED=error; install;         check "not loaded -> refused"                       "$?|$(said 'did not load')" "1|1"
box; MOUNTS="/mnt/accounts /mnt/ledger"; install; check "the mounts in another order, no / -> the same" "$?" "0"
box; MOUNTS="/mnt/ledger /"; install; check "a mount is missing -> refused"             "$?|$(said 'waits for the mounts / /mnt/ledger , not for / /mnt/accounts /mnt/ledger')" "1|1"
box; MOUNTS="/mnt/ledger /mnt/accounts / /mnt/nfs"; install; check "one more than ours -> refused" "$?" "1"

echo "== the rest =="
box; ACTIVE=yes; install; check "FireBAM runs -> it says when the new unit counts"      "$?|$(said 'from its next start')" "0|1"
box; state_clear disk_layout; install; check "phase 3 has not run -> refused, nothing written" "$?|$(ls "$SOLANA_SERVICE" 2>/dev/null)" "1|"
box; LOADED=error; ( DRY_RUN=1; fd_unit_install ) >"$WORK/out" 2>&1; check "a dry run writes nothing, and reads nothing back" "$?|$(ls "$SOLANA_SERVICE" "$LOGROTATE_FILE" 2>/dev/null)" "0|"
box; install; check "the rotation of the log: the whole of it, 0644" "$(deeploy_path_mode "$LOGROTATE_FILE")|$(cat "$LOGROTATE_FILE")" "644|/mnt/ledger/firedancer/firedancer.log {
    daily
    rotate 7
    copytruncate
    compress
    delaycompress
    missingok
    notifempty
}"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
