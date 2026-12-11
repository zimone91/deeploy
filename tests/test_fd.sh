#!/usr/bin/env bash
# Self-contained tests for CLIENT: which client a box runs, that it keeps it,
# and that each phase of a FireBAM box goes to lib/fd.sh and nowhere else.
#
# The mocks shadow functions and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never DEEPLOY_DEFAULT_CONF="$WORK/absent.conf"
unset CLIENT

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
fresh() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; }
# <CLIENT, or - for none> -> "rc|what it said"
client_check() { ( unset CLIENT; [[ "$1" == - ]] || CLIENT=$1; deeploy_client_check ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(sed -E 's/(set up with CLIENT=[a-z]+).*/\1/' "$WORK/out")"; }
client_of() { ( unset CLIENT; [[ "$1" == - ]] || CLIENT=$1; deeploy_client ); }

echo "== which client =="
fresh
check "no CLIENT, no record -> jito"                    "$(client_of -)" "jito"
check "CLIENT=firebam, no record -> firebam"            "$(client_of firebam)" "firebam"
state_set client firebam
check "the record wins over no CLIENT"                  "$(client_of -)" "firebam"
check "client_is_fd: yes"                               "$(client_is_fd && echo yes || echo no)" "yes"
state_set client jito
check "client_is_fd: no"                                "$(client_is_fd && echo yes || echo no)" "no"

echo "== a box keeps its client =="
fresh
for c in - jito firebam; do check "a fresh box, CLIENT=$c -> goes on" "$(client_check "$c")" "0|"; done
check "neither of the two -> refused"                   "$(client_check agave)" "1|  [FAIL] CLIENT must be jito or firebam, not 'agave'"
state_set client jito
check "set up as jito, CLIENT=jito -> goes on"          "$(client_check jito)" "0|"
check "set up as jito, no CLIENT -> goes on"            "$(client_check -)" "0|"
check "set up as jito, CLIENT=firebam -> refused"       "$(client_check firebam)" "1|  [FAIL] CLIENT=firebam, but this box was set up with CLIENT=jito"
check "  and it names the record to remove"             "$(grep -c "rm $DEEPLOY_STATE_DIR/state.d/client\$" "$WORK/out")" "1"
state_set client firebam
check "set up as firebam, CLIENT=firebam -> goes on"    "$(client_check firebam)" "0|"
check "set up as firebam, no CLIENT -> goes on"         "$(client_check -)" "0|"
check "set up as firebam, CLIENT=jito -> refused"       "$(client_check jito)" "1|  [FAIL] CLIENT=jito, but this box was set up with CLIENT=firebam"
fresh; mark_phase_done 4
check "an install from before CLIENT (phase 4 done, no record), CLIENT=firebam -> refused" "$(client_check firebam)" "1|  [FAIL] CLIENT=firebam, but this box was set up with CLIENT=jito"
check "  the same, CLIENT=jito -> goes on"              "$(client_check jito)" "0|"
check "  the same, no CLIENT -> goes on, and it is jito" "$(client_check -)|$(client_of -)" "0||jito"

echo "== main asks before it acts =="
# Every subcommand that acts on the box, against a box of the other client: the refusal comes before require_root, the
# lock and the phases. export only reads, and goes on.
acted() { ( main "$@" ) >"$WORK/main" 2>&1; printf '%s' "$(grep -c "box was set up with CLIENT=jito" "$WORK/main")|$(grep -c 'ACTED' "$WORK/main")"; }
require_root() { echo ACTED; exit 0; }
_deeploy_acquire_lock() { echo ACTED; exit 0; }
fresh; state_set client jito
for s in install upgrade verify import dz-connect dz-finalize; do
    check "$s: refused, nothing done" "$(CLIENT=firebam acted "$s")" "1|0"
done
check "install --dry-run: refused, nothing done" "$(CLIENT=firebam acted install --dry-run)" "1|0"
check "export: goes on"                          "$(CLIENT=firebam acted export)" "0|1"
check "control: the box's own client goes on"    "$(CLIENT=jito acted install)" "0|1"

echo "== each phase of a FireBAM box goes to lib/fd.sh, and only there =="
# The first thing any of these functions does on an Agave box is require_root; the two without it are named.
require_root() { echo "AGAVE"; exit 0; }
_toolchain_tag_resolve() { echo "AGAVE"; exit 0; }      # toolchain_check_tag
step() { echo "AGAVE"; exit 0; }                         # verify_run
while read -r fn fd; do
    eval "${fd}() { echo \"FD ${fd}\"; }"
    fresh; state_set client firebam
    check "FireBAM: $fn -> $fd" "$( ( "$fn" ) 2>&1 )" "FD $fd"
    fresh; state_set client jito
    check "Agave:   $fn stays"  "$( ( "$fn" ) 2>&1 )" "AGAVE"
done <<'EOT'
preflight_run fd_preflight_run
base_run fd_base_run
tuning_run fd_tuning_run
toolchain_check_tag fd_check_tag
disk_run fd_disk_run
toolchain_build fd_toolchain_run
keys_run fd_keys_run
validatorcfg_run fd_validatorcfg_run
nic_run fd_nic_run
start_run fd_start_run
verify_run fd_verify_run
upgrade_run fd_upgrade_run
EOT

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
