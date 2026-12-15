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
export NONINTERACTIVE=1 DEEPLOY_COLOR=never DEEPLOY_DEFAULT_CONF="$WORK/absent.conf" PROC_ROOT="$WORK/proc"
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
mark_phase_done 0; client_check firebam >/dev/null
check "  and what to remove, where only phase 0 has run" "$(grep -o 'rm .*' "$WORK/out")" "rm -f $DEEPLOY_STATE_DIR/state.d/client $DEEPLOY_STATE_DIR/state.d/phase-0"
eval "$(grep -o 'rm .*' "$WORK/out")"; check "  with that removed it goes on" "$(client_check firebam)" "0|"
state_set client firebam
check "set up as firebam, CLIENT=firebam -> goes on"    "$(client_check firebam)" "0|"
check "set up as firebam, no CLIENT -> goes on"         "$(client_check -)" "0|"
check "set up as firebam, CLIENT=jito -> refused"       "$(client_check jito)" "1|  [FAIL] CLIENT=jito, but this box was set up with CLIENT=firebam"
fresh; mark_phase_done 4
check "an install from before CLIENT (phase 4 done, no record), CLIENT=firebam -> refused" "$(client_check firebam)" "1|  [FAIL] CLIENT=firebam, but this box was set up with CLIENT=jito"
n=0; for p in 0 1 2 3 4 5 6 7 8; do fresh; mark_phase_done "$p"; if [[ "$(client_check firebam)" == "1|"* ]]; then n=$((n + 1)); fi; done
check "  the same after any one phase of it"             "$n" "9"
check "  the same, CLIENT=jito -> goes on"              "$(client_check jito)" "0|"
check "  the same, no CLIENT -> goes on, and it is jito" "$(client_check -)|$(client_of -)" "0||jito"

echo "== the FireBAM release to build =="
# As git ls-remote answered on 2026-12-15. Literals on purpose: a typo, or one bumped without the other, shows here.
check "the pin is v26.11.4"                      "${DEEPLOY_PIN_FIREBAM_TAG:-<none>}" "v26.11.4"
check "the pin's commit"                         "${DEEPLOY_PIN_FIREBAM_COMMIT:-<none>}" "0e8881942b9c2e9f5eb546f4efb66960d6430a27"
check "its submodule's commit"                   "${DEEPLOY_PIN_FIREBAM_SUBMODULE_COMMIT:-<none>}" "642c49ae6da23dcbc6c0c621288d4479799a8910"
check "the floor is v26.11.1, v26.11.2 is recommended" "${DEEPLOY_MIN_FIREBAM_TAG:-<none>}|${DEEPLOY_RECOMMENDED_FIREBAM_TAG:-<none>}" "v26.11.1|v26.11.2"
fd_problem() { local why rc; why=$(deeploy_fd_tag_problem "$1"); rc=$?; printf '%s|%s' "$rc" "$why"; }
fd_note()    { local note rc; note=$(deeploy_fd_tag_note "$1"); rc=$?; printf '%s|%s' "$rc" "$note"; }
for t in v26.11.1 v26.11.2 v26.11.3 v26.11.4 v26.12.0 v27.1.0; do check "$t can be built" "$(fd_problem "$t")" "0|"; done
for t in v26.11.0 v26.10.8 v26.08.2 v25.12.9; do check "$t is refused: below the floor" "$(fd_problem "$t")" "1|$t is older than the minimum supported v26.11.1"; done
for t in v26.11 26.11.3 v26.11.3-rc.1 v26.11.3-bam v26.11.3.1 latest ""; do
    check "'$t' is refused: no release tag" "$(fd_problem "$t")" "1|'$t' is not a FireBAM release tag (expected vMAJOR.MINOR.PATCH, such as v26.11.4)"
done
check "v26.11.1 is below the recommendation: the note" "$(fd_note v26.11.1)" "0|v26.11.1 is below the recommended v26.11.2: SFDP requires Firedancer 26.11.2 or newer from epoch 1113"
for t in v26.11.2 v26.11.3 v26.11.4 v26.11.0 nonsense ""; do check "'$t': no note" "$(fd_note "$t")" "0|"; done
check "the example conf names the pin, commented out" "$(grep -c "^#FIREBAM_TAG=\"${DEEPLOY_PIN_FIREBAM_TAG:-?}\"" "$ROOT/deeploy.conf.example")" "1"
check "INSTALL names the pin"                    "$(grep -c "^\`FIREBAM_TAG\` names the release to build. Without it that is the pin, ${DEEPLOY_PIN_FIREBAM_TAG:-?},$" "$ROOT/docs/INSTALL.md")" "1"
check "FIREBAM_TAG is a setting: read, exported" "$(_config_key_type FIREBAM_TAG)|$(_config_keys | grep -c '^FIREBAM_TAG firebam_tag$')" "tag|1"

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

echo "== a Firedancer that DeePloy has not installed =="
proc() { rm -rf "$PROC_ROOT"; mkdir -p "$PROC_ROOT/1" "$PROC_ROOT/77"; if [[ -n "$1" ]]; then ln -s "$1" "$PROC_ROOT/77/exe"; fi; }
runs() { proc "$1"; fd_runs && echo yes || echo no; }
for exe in /opt/fd/bin/firedancer "/opt/fd/bin/firedancer (deleted)" /opt/fd/bin/firedancer-dev /home/u/fdctl /home/u/fddev; do check "$exe is one" "$(runs "$exe")" "yes"; done
for exe in "" /usr/bin/bash /opt/firedancer/bin/x /opt/bin/notfiredancer /opt/bin/firedancer.sh; do check "'$exe' is not" "$(runs "$exe")" "no"; done
foreign() { ( main "$@" ) >"$WORK/main" 2>&1; printf '%s' "$(grep -c "DeePloy has not installed" "$WORK/main")|$(grep -c 'ACTED' "$WORK/main")"; }
proc /opt/fd/bin/firedancer
for c in jito firebam; do
    fresh
    check "CLIENT=$c: install is refused"            "$(CLIENT=$c foreign install)" "1|0"
    check "  one phase of it, a dry run"             "$(CLIENT=$c foreign install --only 1) $(CLIENT=$c foreign install --dry-run)" "1|0 1|0"
    for s in upgrade import dz-connect dz-finalize; do check "  $s is refused" "$(CLIENT=$c foreign "$s")" "1|0"; done
    for s in verify export; do check "  $s goes on" "$(CLIENT=$c foreign "$s")" "0|1"; done
done
check "  render goes on"                             "$(CLIENT=firebam foreign render --out "$WORK/render")" "0|1"
fresh; state_set fd_bin /opt/firebam/v26.11.3/bin/firedancer
check "one that it has installed: install goes on"   "$(CLIENT=firebam foreign install)" "0|1"
fresh; proc ""; check "none runs: install goes on"   "$(CLIENT=firebam foreign install)" "0|1"

echo "== no phase of a FireBAM install before phase 0 =="
# <CLIENT, or - for none> <the phase of --only, or ""> -> "rc|the phase functions that ran"
phases() {
    local f
    : >"$WORK/ran"
    (
        require_root() { :; }; _install_reboot_boundary() { :; }
        for f in preflight_run base_run tuning_run toolchain_check_tag disk_run toolchain_build keys_run validatorcfg_run nic_run start_run; do eval "$f() { echo $f >>\"\$WORK/ran\"; }"; done
        unset CLIENT; [[ "$1" == - ]] || CLIENT=$1
        ONLY_PHASE=$2 FORCE=0 POST_REBOOT=0
        install_run
    ) >"$WORK/out" 2>&1
    printf '%s|%s' "$?" "$(tr '\n' ' ' <"$WORK/ran")"
}
for p in 1 2 3 4 5 6 7 8; do
    fresh
    check "phase $p alone, and phase 0 never ran -> refused" "$(phases firebam "$p")|$(grep -c 'Run phase 0 first: .* install --only 0$' "$WORK/out")|$(is_phase_done "$p" && echo marked)" "1||1|"
    check "  the next run does not take the box for an Agave one" "$(client_check firebam)" "0|"
done
fresh; check "a dry run of one -> refused"           "$(DRY_RUN=1 phases firebam 4)" "1|"
fresh; check "a whole install whose phase 0 left no record stops after it" "$(phases firebam "")" "1|preflight_run "
fresh; check "phase 0 alone goes on"                 "$(phases firebam 0)" "0|preflight_run "
n=0; for p in 1 2 3 4 5 6 7 8; do fresh; state_set client firebam; if [[ "$(phases - "$p")" == "0|"* ]] && is_phase_done "$p"; then n=$((n + 1)); fi; done
check "with the record of phase 0 each goes on"      "$n" "8"
n=0; for c in - jito; do for p in 0 1 2 3 4 5 6 7 8; do fresh; if [[ "$(phases "$c" "$p")" == "0|"* ]] && is_phase_done "$p"; then n=$((n + 1)); fi; done; done
check "an Agave install: each goes on without one"   "$n" "18"

echo "== what a FireBAM box does not do in this version =="
refused() { ( "$@" ) >"$WORK/out" 2>&1; printf '%s|%s|%s' "$?" "$(grep -c "$WHAT" "$WORK/out")" "$(grep -c ACTED "$WORK/out")"; }
fresh; state_set client firebam
WHAT='FireBAM upgrades are not in this version'
check "upgrade"                                  "$(refused upgrade_run)" "1|1|0"
check "upgrade --rollback"                       "$(ROLLBACK=1 refused upgrade_run)" "1|1|0"
WHAT='import reads the config of an Agave install'
check "import"                                   "$(CONFIG_FILE=/nonexistent refused config_import)" "1|1|0"

echo "== root first =="
for fn in fd_preflight_run fd_base_run fd_tuning_run fd_disk_run fd_toolchain_run fd_keys_run fd_validatorcfg_run fd_nic_run fd_start_run fd_render_run; do
    check "$fn" "$( ( require_root() { echo ROOT; exit 0; }; "$fn" ) 2>&1 )" "ROOT"
done

echo "== where it all goes, on a box =="
# A shell of its own, without the paths a test sets.
# shellcheck disable=SC2016
check "the default paths" "$(env -i PATH="$PATH" HOME=/root bash -c 'source "$1/deeploy.sh"; printf "%s\n" "$FD_ROOT" "$FIREBAM_SRC" "$(fd_unit_file)" "$(fd_logrotate_file)" "$FD_GUARD_SERVICE" "$FD_HK_UNIT" "$FD_UNIT_DIR/$FD_NIC_UNIT" "$FD_UNIT_DIR/$FD_IRQPIN_UNIT" "$FD_GUARD_SCRIPT" "$FD_HK_SCRIPT" "$FD_IRQPIN_SCRIPT" "$FD_APT_FILE" "$FD_SYSCTL_FILE" "$FD_CORE_SYSCTL" "$FD_IRDMA_CONF" "$CHRONY_CONF" "$CHRONY_SOURCES" "$DZ_SOCKET_CONF"' _ "$ROOT")" "/opt/firebam
/opt/firebam/src
/etc/systemd/system/solana.service
/etc/logrotate.d/solana
/etc/systemd/system/deeploy-fd-guard.service
/etc/systemd/system/deeploy-fd-hk.service
/etc/systemd/system/deeploy-fd-nic.service
/etc/systemd/system/deeploy-fd-irqpin.service
/usr/local/sbin/deeploy-fd-guard.sh
/usr/local/sbin/deeploy-fd-hk.sh
/usr/local/sbin/deeploy-fd-irqpin.sh
/etc/apt/apt.conf.d/99deeploy-firebam
/etc/sysctl.d/90-deeploy-firebam.conf
/etc/sysctl.d/91-deeploy-no-core-dumps.conf
/etc/modprobe.d/91-deeploy-no-irdma.conf
/etc/chrony/chrony.conf
/etc/chrony/sources.d/deeploy.sources
/etc/systemd/system/doublezerod.service.d/10-private-socket.conf"

echo "== each phase of a FireBAM box goes to lib/fd*.sh, and only there =="
# The first thing any of these functions does on an Agave box is require_root; those without it are named.
require_root() { echo "AGAVE"; exit 0; }
_toolchain_tag_resolve() { echo "AGAVE"; exit 0; }      # toolchain_check_tag
step() { echo "AGAVE"; exit 0; }                         # verify_run
config_resolve() { echo "AGAVE"; exit 0; }               # config_import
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
config_import fd_import_run
EOT

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
