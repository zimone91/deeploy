#!/usr/bin/env bash
# Self-contained tests for lib/fdbase.sh (CLIENT=firebam, phases 1, 3 and 5): no
# root, no disks. Commands are recorded, never run.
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
unset CLIENT ACCOUNTS_DISK LEDGER_DISK

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
CMDS="$WORK/cmds"
run() { printf '%s\n' "$*" >>"$CMDS"; }
fresh() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; : >"$CMDS"; }
said() { grep -c -- "$1" "$WORK/out"; }
require_root() { :; }

echo "== the user =="
UID_OF=""; id() { [[ "$*" == "-u firedancer" && -n "$UID_OF" ]] && echo "$UID_OF"; }
fresh; ( fd_user ) >"$WORK/out" 2>&1
check "not there -> a system user without a login"  "$?|$(cat "$CMDS")|$(said 'already there')" "0|useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin firedancer|0"
UID_OF=997; fresh; ( fd_user ) >"$WORK/out" 2>&1
check "there -> left alone"                         "$?|$(cat "$CMDS")|$(said 'already there')" "0||1"
UID_OF=0; fresh; ( fd_user ) >"$WORK/out" 2>&1
check "there, but it is root -> refused"            "$?|$(cat "$CMDS")|$(said 'is root (uid 0)')" "1||1"
UID_OF=997

echo "== phase 1 =="
steps() { ( for f in fd_no_unattended_upgrades _base_resolve_config base_needrestart _tuning_write_cpufreq_governor base_packages base_time base_ssh_port base_firewall fd_no_core_dumps fd_user; do eval "$f() { echo $f; }"; done; fd_base_run ) 2>&1 | tr '\n' ' '; }
check "the Agave path's steps among FireBAM's, in this order" "$(steps)" "fd_no_unattended_upgrades _base_resolve_config base_needrestart _tuning_write_cpufreq_governor base_packages base_time base_ssh_port base_firewall fd_no_core_dumps fd_user "

echo "== what Ubuntu does by itself =="
FD_APT_FILE="$WORK/99deeploy-firebam"; FD_CORE_SYSCTL="$WORK/91-core.conf"; apply_sysctl_file() { echo "sysctl $1" >>"$CMDS"; }
fresh; ( fd_no_unattended_upgrades ) >"$WORK/out" 2>&1
check "unattended upgrades: the one line apt reads" "$?|$(grep -v '^//' "$FD_APT_FILE")|$(deeploy_path_mode "$FD_APT_FILE")" '0|APT::Periodic::Unattended-Upgrade "0";|644'
systemctl() { [[ "$*" == "cat apport.service" && "$APPORT" == yes ]]; }
APPORT=yes; fresh; ( fd_no_core_dumps ) >"$WORK/out" 2>&1
check "core dumps: apport off, the two values written and applied" "$?|$(deeploy_path_mode "$FD_CORE_SYSCTL")|$(tr '\n' ';' <"$CMDS")|$(grep -v '^#' "$FD_CORE_SYSCTL" | tr '\n' ';')" "0|644|systemctl disable --now apport.service;sysctl $FD_CORE_SYSCTL;|kernel.core_pattern = core;fs.suid_dumpable = 0;"
APPORT=no; fresh; ( fd_no_core_dumps ) >"$WORK/out" 2>&1
check "  no apport on the box -> only the values"   "$?|$(tr '\n' ';' <"$CMDS")" "0|sysctl $FD_CORE_SYSCTL;"

echo "== where the data goes =="
paths() { _FD_BASE=- _FD_SNAPSHOTS=- _FD_ACCOUNTS=-; _fd_data_paths "$1"; printf '%s|%s|%s|%s' "$?" "$_FD_BASE" "$_FD_SNAPSHOTS" "$_FD_ACCOUNTS"; }
check "two NVMe"                    "$(paths two-nvme)"    "0|/mnt/ledger/firedancer|/mnt/ledger/firedancer/snapshots|/mnt/accounts/firedancer/accounts.db"
check "one data array"              "$(paths raid-volume)" "0|/mnt/data/firedancer|/mnt/data/firedancer/snapshots|/mnt/data/firedancer/accounts.db"
check "the system volume -> nowhere" "$(paths emergency)"  "1|-|-|-"
check "no layout -> nowhere"        "$(paths '')"          "1|-|-|-"
fresh; state_set disk_layout two-nvme; ( fd_data_dirs ) >"$WORK/out" 2>&1
check "the directories: owner and mode, the snapshots one 0700" "$?|$(tr '\n' ';' <"$CMDS")" \
    "0|install -d -o firedancer -g firedancer -m 0750 /mnt/ledger/firedancer;install -d -o firedancer -g firedancer -m 0750 /mnt/accounts/firedancer;install -d -o firedancer -g firedancer -m 0700 /mnt/ledger/firedancer/snapshots;"
check "  and they are recorded" "$(state_get fd_base -)|$(state_get fd_snapshots -)|$(state_get fd_accounts -)" "/mnt/ledger/firedancer|/mnt/ledger/firedancer/snapshots|/mnt/accounts/firedancer/accounts.db"
fresh; state_set disk_layout emergency; ( fd_data_dirs ) >"$WORK/out" 2>&1
check "the system volume -> refused, nothing made" "$?|$(cat "$CMDS")|$(state_get fd_base -)|$(said "FAIL.*layout 'emergency' has no place")" "1||-|1"
fresh; ( fd_data_dirs ) >"$WORK/out" 2>&1
check "no layout recorded -> refused"              "$?|$(cat "$CMDS")" "1|"
UID_OF=""; fresh; state_set disk_layout two-nvme; ( fd_data_dirs ) >"$WORK/out" 2>&1
check "no user yet (phase 3 alone) -> made first"  "$(head -1 "$CMDS" | cut -d' ' -f1)|$(grep -c '^install' "$CMDS")" "useradd|3"; UID_OF=997

echo "== phase 3: no layout on the system volume, and the size of the accounts disk, before anything is erased =="
# What each layout function would do is a word in the command log; the classification is the case's.
_disk_is_mounted() { return 1; }
_disk_adopt_existing_layout() { [[ "$ADOPT" == yes ]] && { state_set disk_layout two-nvme; echo ADOPTED >>"$CMDS"; }; }
_disk_scan_raid() { _DISK_DATA_ARRAY=$ARRAY; _DISK_RAID0_VOL=$RAID0; }
_disk_classify()  { _DISK_ELIGIBLE=(); local d; for d in $ELIGIBLE; do _DISK_ELIGIBLE+=("$d"); done; }
_disk_resolve()   { echo RESOLVED >>"$CMDS"; DISK_LAYOUT=$LAYOUT; ACCOUNTS_DISK=/dev/nvme0n1; _DISK_RAID_MD=md0; _DISK_RAID_MOUNT=$RAID_MOUNT; state_set disk_layout "$DISK_LAYOUT"; }
_disk_two_nvme()    { echo ERASED-TWO >>"$CMDS"; }
_disk_raid_volume() { echo ERASED-RAID >>"$CMDS"; }
_disk_emergency_layout() { echo EMERGENCY >>"$CMDS"; }
_disk_size_bytes() { echo "$SIZE"; }
phase3() { fresh; ( CLIENT=firebam; disk_run ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(grep -v '^install' "$CMDS" | tr '\n' ' ')"; }
ADOPT=no ARRAY="" RAID0="" ELIGIBLE="nvme0n1 nvme1n1" LAYOUT=two-nvme RAID_MOUNT="" SIZE=1920383410176
check "two NVMe -> erased, then the directories"    "$(phase3)|$(grep -c '^install' "$CMDS")" "0|RESOLVED ERASED-TWO |3"
SIZE=600000000000; check "two NVMe, 600 GB for the accounts -> refused, nothing erased" "$(phase3)|$(said 'Nothing was erased')" "1|RESOLVED |1"
SIZE=800000000000; check "two NVMe, 800 GB -> a warning, erased"     "$(phase3)|$(said 'without much room')" "0|RESOLVED ERASED-TWO |1"
SIZE=1920383410176 ELIGIBLE="nvme0n1"
check "one NVMe -> refused before any question"     "$(phase3)|$(said 'not two eligible NVMe')" "1||1"
RAID0="md0 1"; check "  and a RAID0 that carries / -> the same" "$(phase3)" "1|"
RAID0="md0 0" LAYOUT=raid-volume RAID_MOUNT=/mnt/data
check "a data RAID0 -> used, then the directories"  "$(phase3)|$(grep -c '^install' "$CMDS")|$(state_get fd_base -)" "0|RESOLVED ERASED-RAID |3|/mnt/data/firedancer"
SIZE=600000000000; check "a data RAID0 of 600 GB -> refused" "$(phase3)" "1|RESOLVED "; SIZE=1920383410176
RAID_MOUNT=""; check "the array turns out to carry / -> refused, nothing erased" "$(phase3)|$(said 'carries the system')" "1|RESOLVED |1"
LAYOUT=emergency; check "the system volume after all -> refused, nothing erased"  "$(phase3)|$(said 'FAIL.*puts the data on the system volume')" "1|RESOLVED |1"
RAID0="" ADOPT=yes ELIGIBLE=""
check "a re-run on mounted data disks -> adopted, the directories again" "$(phase3)|$(grep -c '^install' "$CMDS")" "0|ADOPTED |3"
check "control: an Agave box's phase 3 takes none of this" "$(fresh; ADOPT=yes; ( CLIENT=jito; disk_run ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(tr '\n' ' ' <"$CMDS")")" "0|ADOPTED "

echo "== phase 5 =="
KEYS_STEPS="keys_resolve_config keys_config_cli keys_generate keys_validate dz_keypair_check_soft fd_print_key_move"
_keys_pubkey() { echo "$PUB"; }
phase5() { fresh; ( for f in $KEYS_STEPS; do eval "$f() { echo STEP $f; }"; done
    CLIENT=firebam SYNC_IDENTITY=/k.json; if is_dry_run; then TMPDIR="$WORK" _state_shadow_init; fi; keys_run >"$WORK/out" 2>&1; state_get sync_pubkey - ); }
PUB=Key9; check "the sync identity's pubkey is recorded" "$(phase5)" "Key9"
check "  the steps, in order"                        "$(sed -n 's/^STEP //p' "$WORK/out" | tr '\n' ' ')" "$KEYS_STEPS "
check "  in a dry run on a box that has the key"     "$(DRY_RUN=1; phase5)" "Key9"
PUB="";   check "  and on one that does not yet: a stand-in" "$(DRY_RUN=1; phase5)" "11111111111111111111111111111111"
check "control: the real run makes nothing up"       "$(phase5)" ""

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
