#!/usr/bin/env bash
# Tests for deeploy.sh dispatch + reboot-resume. The reboot itself can't be
# mocked, but the state transitions and the non-interactive guarantee can:
# phase functions are replaced with a run-log, the isolation read is overridden,
# systemctl is mocked, and the resume-service path is sandboxed.
#
# Mocks shadow real commands; dispatch-control globals (ONLY_PHASE/FORCE/
# POST_REBOOT/DZ_ENABLED) are consumed by the sourced install_run.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never PROC_ROOT="$WORK/proc"
export RESUME_SERVICE_FILE="$WORK/deeploy-resume.service"
unset DEEPLOY_CONF; export DEEPLOY_DEFAULT_CONF="$WORK/none.conf"   # no config to load: none at the default path

# Sourcing deeploy.sh defines functions (main runs only when executed).
# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check()       { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
check_true()  { if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }
check_false() { if eval "$2"; then FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; else PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; fi; }

DRY_RUN=0 common_init
RAN="$WORK/ran"; CALLS="$WORK/calls"; : >"$RAN"; : >"$CALLS"

require_root() { :; }
systemctl()    { echo "systemctl $*" >>"$CALLS"; return 0; }
# N8: the resume-unit ownership gate stats the real checkout, which is
# user-owned in this sandbox — give it safe answers (specific tests override).
deeploy_path_uid()  { echo 0; }
deeploy_path_mode() { echo 755; }
# Replace phase functions with a run-log.
for f in preflight_run base_run tuning_run toolchain_check_tag disk_run toolchain_build keys_run \
         validatorcfg_run nic_run doublezero_run start_run; do
    eval "${f}() { echo '${f}' >>'$RAN'; }"
done

reset_state() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d" "$RESUME_SERVICE_FILE"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; }
mark_07_done() { local i; for i in 0 1 2 3 4 5 6 7; do mark_phase_done "$i"; done; }

echo "== version: --version flag output =="
check "print_version prints 'DeePloy <ver>'" "$(print_version)" "DeePloy $DEEPLOY_VERSION"

echo "== flags: --net-test wires NET_TEST=1; absence leaves it; unknown arg fails =="
check "--net-test sets NET_TEST=1"          "$( NET_TEST=0; parse_args install --net-test; echo "$NET_TEST" )" "1"
check "no --net-test leaves NET_TEST as-is" "$( NET_TEST=0; parse_args install;            echo "$NET_TEST" )" "0"
( parse_args install --bogus-flag ) >/dev/null 2>&1
check "unknown flag still fails (fail-closed parse)" "$?" "1"
# R10-6: offbox dz-connect takes the passport signature made where the key lives.
check "R10-6: --dz-signature sets DZ_SIGNATURE" "$( DZ_SIGNATURE=""; parse_args dz-connect --dz-signature 4XR92Zct9Zod; echo "$DZ_SIGNATURE" )" "4XR92Zct9Zod"
( parse_args dz-connect --dz-signature ) >/dev/null 2>&1
check "R10-6: --dz-signature without a value -> fail" "$?" "1"
check "R10-6: usage lists --dz-signature" "$(usage | grep -c -- '--dz-signature <sig>')" "1"
check "usage: render makes <dir> and its missing parents, and writes only under it" "$(usage | grep -cF -- 'and compare; it makes <dir> and any missing parents, and writes only under it')|$(usage | grep -c 'changes nothing else')" "1|0"

echo "== N11: run lock — a second mutating run fails fast; read-only/dry-run bypass =="
# flock mocked (absent on macOS; have() resolves functions): $WORK/lockheld
# simulates another live holder.
FLOCKCALLS="$WORK/flockcalls"; : >"$FLOCKCALLS"
flock() { echo "flock $*" >>"$FLOCKCALLS"; [[ -e "$WORK/lockheld" ]] && return 1; return 0; }
rm -f "$WORK/lockheld"
( _deeploy_acquire_lock ) >/dev/null 2>&1
check "N11: free lock -> acquired (rc0)"        "$?" "0"
touch "$WORK/lockheld"
NLOUT=$( ( _deeploy_acquire_lock ) 2>&1 ); NLRC=$?
check "N11: held lock -> fails fast (rc1)"      "$NLRC" "1"
check "N11: failure names the holder + lock"    "$(grep -c 'holds the lock' <<<"$NLOUT")" "1"
: >"$FLOCKCALLS"
( DRY_RUN=1 _deeploy_acquire_lock ) >/dev/null 2>&1
check "N11: dry-run bypasses (flock not consulted)" "$(wc -l <"$FLOCKCALLS" | tr -d ' ')" "0"
rm -f "$WORK/lockheld"
# sequential runs are unaffected: acquire, 'exit', acquire again
( _deeploy_acquire_lock ) >/dev/null 2>&1; ( _deeploy_acquire_lock ) >/dev/null 2>&1
check "N11: sequential runs both acquire"       "$?" "0"
# dispatch wiring: mutating subcommands lock; verify/export do not
LOCKLOG="$WORK/locklog"
_deeploy_acquire_lock() { echo "LOCK" >>"$LOCKLOG"; }
: >"$LOCKLOG"; ( install_run() { :; };    main install )    >/dev/null 2>&1
check "N11: 'install' takes the lock"           "$(grep -c LOCK "$LOCKLOG")" "1"
: >"$LOCKLOG"; ( upgrade_cmd() { :; };    main upgrade )    >/dev/null 2>&1
check "N11: 'upgrade' takes the lock"           "$(grep -c LOCK "$LOCKLOG")" "1"
: >"$LOCKLOG"; ( import_cmd() { :; };     main import )     >/dev/null 2>&1
check "N11: 'import' takes the lock (it writes state)" "$(grep -c LOCK "$LOCKLOG")" "1"
: >"$LOCKLOG"; ( dz_connect_cmd() { :; }; main dz-connect ) >/dev/null 2>&1
check "N11: 'dz-connect' takes the lock"        "$(grep -c LOCK "$LOCKLOG")" "1"
: >"$LOCKLOG"; ( verify_cmd() { :; };     main verify )     >/dev/null 2>&1
check "N11: 'verify' does NOT lock"             "$(grep -c LOCK "$LOCKLOG")" "0"
: >"$LOCKLOG"; ( export_cmd() { :; };     main export )     >/dev/null 2>&1
check "N11: 'export' does NOT lock"             "$(grep -c LOCK "$LOCKLOG")" "0"

echo "== full run (no reboot needed): all phases, then re-run skips done =="
reset_state; ONLY_PHASE=""; FORCE=0; POST_REBOOT=0; DZ_ENABLED=false
: >"$RAN"; install_run >/dev/null 2>&1
check "install records deeploy_version at start" "$(state_get deeploy_version)" "$DEEPLOY_VERSION"
check "phase fns ran (0-6 incl nic, +start, +the tag check in 3; DZ off)" "$(wc -l <"$RAN" | tr -d ' ')" "10"
check "start_run ran"  "$(grep -c '^start_run$' "$RAN")" "1"
: >"$RAN"; install_run >/dev/null 2>&1
check "re-run: all phases skipped (idempotent)" "$(wc -l <"$RAN" | tr -d ' ')" "0"

echo "== --only runs exactly one phase =="
reset_state; : >"$RAN"; ONLY_PHASE=4 install_run >/dev/null 2>&1; ONLY_PHASE=""
check "only phase 4 ran" "$(cat "$RAN")" "toolchain_build"

echo "== R10-7d: phase 3 checks the build's tag first, while the build is still ahead =="
reset_state; : >"$RAN"; ( FORCE=0 run_phase 3 ) >/dev/null 2>&1
check "R10-7d: phase 4 not done -> the tag is checked, then the disk phase" "$(tr '\n' ' ' <"$RAN")" "toolchain_check_tag disk_run "
reset_state; mark_phase_done 4; : >"$RAN"; ( FORCE=0 run_phase 3 ) >/dev/null 2>&1
check "R10-7d: phase 4 done -> no tag check"                      "$(tr '\n' ' ' <"$RAN")" "disk_run "
reset_state; mark_phase_done 4; : >"$RAN"; ( FORCE=1 run_phase 3 ) >/dev/null 2>&1
check "R10-7d: phase 4 done, --force -> checked again"            "$(tr '\n' ' ' <"$RAN")" "toolchain_check_tag disk_run "
reset_state; : >"$RAN"; ( ONLY_PHASE=3 install_run ) >/dev/null 2>&1
check "R10-7d: --only 3, phase 4 not done -> checked"             "$(tr '\n' ' ' <"$RAN")" "toolchain_check_tag disk_run "
reset_state; : >"$RAN"
( toolchain_check_tag() { echo toolchain_check_tag >>"$RAN"; fail "no such tag"; }; run_phase 3 ) >/dev/null 2>&1
check "R10-7d: a refused tag -> the disk phase never runs"        "$(tr '\n' ' ' <"$RAN")" "toolchain_check_tag "
reset_state; : >"$RAN"

echo "== N4: --only validated at parse (no silent no-op success); values required =="
( parse_args install --only validatorcfg ) >/dev/null 2>&1
check "N4: --only validatorcfg -> fail"           "$?" "1"
N4OUT=$( ( parse_args install --only 9 ) 2>&1 ); N4RC=$?
check "N4: --only 9 -> fail"                      "$N4RC" "1"
check "N4: message lists the valid phases 0-8"    "$(grep -c 'valid phases: 0-8' <<<"$N4OUT")" "1"
check "N4: NO success banner on a bad --only"     "$(grep -c 'install complete' <<<"$N4OUT")" "0"
N4T=$( ( parse_args install --only ) 2>&1 ); N4TRC=$?
check "N4: trailing --only fails cleanly"         "$N4TRC" "1"
check "N4: trailing --only named (no unbound \$2)" "$(grep -c 'requires a phase number' <<<"$N4T")" "1"
N4C=$( ( parse_args install --config ) 2>&1 ); N4CRC=$?
check "N4: trailing --config fails cleanly"       "$N4CRC" "1"
check "N4: trailing --config names the problem"   "$(grep -c 'requires a path' <<<"$N4C")" "1"
# the runnable form the generated header advertises: --only 6 runs EXACTLY phase 6
parse_args install --only 6
reset_state; : >"$RAN"; install_run >/dev/null 2>&1; ONLY_PHASE=""
check "N4: --only 6 runs exactly phase 6"         "$(tr '\n' ' ' <"$RAN")" "validatorcfg_run nic_run "
# drift-proof: the header constant must keep naming the ValidatorConfig phase
check "N4: VALIDATORCFG_PHASE names ValidatorConfig" "$(phase_name "${VALIDATORCFG_PHASE:?}")" "ValidatorConfig"

echo "== I2: install --only 8 is isolation-gated — driven through the REAL start_run =="
# --only 8 runs start_run directly, skipping _install_reboot_boundary. The gate
# lives in the real start_run (start.sh); drive THAT, mocking only its
# externals — so neutering the gate in start.sh fails this suite too. (The old
# test's stub called the gate itself, i.e. it tested the stub.)
_DEEPLOY_START_SOURCED="" source "$ROOT/lib/start.sh"     # restore the real start_run
start_resolve_config() { :; }; start_precheck_disk() { :; }
start_enable_service() { echo 'ENABLE' >>"$RAN"; }
start_wait_catchup() { :; }
verify_run() { :; }; start_print_summary() { :; }
# An older start_run read SET_POH_SCRIPT, which the mocked start_resolve_config no longer sets; empty here so that this
# suite, run against that older code, fails its checks instead of set -u ending the file.
SET_POH_SCRIPT=""
reset_state; state_set isolated_set "1-2,25-26"
_install_read_isolated() { echo "25-26"; }                          # MISMATCH (GRUB didn't apply)
_install_read_cmdline()  { echo "isolcpus=domain,managed_irq,25-26"; }
: >"$RAN"; ( ONLY_PHASE=8 install_run ) >/dev/null 2>&1; RC=$?
check "I2: --only 8 mismatch -> aborts"                "$RC" "1"
check "I2: --only 8 mismatch -> service NEVER enabled" "$(grep -c '^ENABLE$' "$RAN")" "0"
_install_read_isolated() { echo "1-2,25-26"; }               # MATCH
_install_read_cmdline()  { echo "isolcpus=domain,managed_irq,1-2,25-26"; }
: >"$RAN"; ONLY_PHASE=8 install_run >/dev/null 2>&1; ONLY_PHASE=""
check "I2: --only 8 match -> real start_run proceeds"  "$(grep -c '^ENABLE$' "$RAN")" "1"
start_run() { echo 'start_run' >>"$RAN"; }   # restore the suite stub

echo "== 7d: _load_config trust split — explicit config aborts, default path warns on =="
printf 'SSH_PORT="70000"\n' >"$WORK/badconf"        # whitelisted key, invalid value
( CONFIG_FILE="$WORK/badconf" DEEPLOY_CONF="" _load_config ) >/dev/null 2>&1
check "7d: explicit --config malformed -> abort"       "$?" "1"
( CONFIG_FILE="" DEEPLOY_CONF="$WORK/badconf" _load_config ) >/dev/null 2>&1
check "7d: explicit \$DEEPLOY_CONF malformed -> abort" "$?" "1"
LDOUT=$( CONFIG_FILE="" DEEPLOY_CONF="" DEEPLOY_DEFAULT_CONF="$WORK/badconf" _load_config 2>&1 ); LDRC=$?
check "7d: default-path malformed -> continues (rc0)"  "$LDRC" "0"
check "7d: default-path malformed -> warns 'ignoring'" "$(grep -c 'ignoring malformed config' <<<"$LDOUT")" "1"
( CONFIG_FILE="" DEEPLOY_CONF="" DEEPLOY_DEFAULT_CONF="$WORK/absent.conf" _load_config ) >/dev/null 2>&1
check "7d: absent default config -> quiet no-op (rc0)" "$?" "0"

echo "== a config named by --config or DEEPLOY_CONF, and not there: refused before anything is made =="
# cfg <command> <assignments> [args...]: main on a box of its own -> rc | the refusal | what was made | what ran
cfg() {
    local c=$1 env=$2; shift 2
    rm -rf "${WORK:?}/cfg"; : >"$WORK/cfg-ran"
    ( export DEEPLOY_STATE_DIR="$WORK/cfg/state" DEEPLOY_BACKUP_DIR="$WORK/cfg/backups" DEEPLOY_LOG_DIR="$WORK/cfg/logs"
      for f in install_run upgrade_cmd verify_cmd import_cmd dz_connect_cmd fd_render_open fd_render_run; do eval "$f() { echo $f >>'$WORK/cfg-ran'; }"; done
      eval "$env"; main "$c" "$@" ) >"$WORK/cfg-out" 2>&1
    printf '%s|%s|%s|%s' "$?" "$(grep -c "\[FAIL\] config $WORK/nope.conf does not exist$" "$WORK/cfg-out")" "$(made)" "$(tr '\n' ' ' <"$WORK/cfg-ran")"
}
made() { [[ -d "$WORK/cfg" ]] || return 0; (cd "$WORK/cfg" && printf '%s ' *); }   # what the run made: state, backups, logs
check "install --config <not there> -> refused: no state, no log, no phase" "$(cfg install '' --config "$WORK/nope.conf")" "1|1||"
check "  and no Resume line under it"                                       "$(grep -c 'Resume:' "$WORK/cfg-out")" "0"
check "verify --config <not there> -> refused, before verify"               "$(cfg verify '' --config "$WORK/nope.conf")" "1|1||"
check "DEEPLOY_CONF=<not there>: install -> refused the same way"           "$(cfg install "DEEPLOY_CONF='$WORK/nope.conf'")" "1|1||"
check "DEEPLOY_CONF=<not there>: verify -> refused the same way"            "$(cfg verify "DEEPLOY_CONF='$WORK/nope.conf'")" "1|1||"
for c in upgrade import render dz-connect dz-finalize; do
    check "$c --config <not there> -> refused too" "$(cfg "$c" '' --config "$WORK/nope.conf")" "1|1||"
done
mkdir -p "$WORK/adir"
check "--config <a directory> -> refused: not a file" "$(cfg install '' --config "$WORK/adir" | cut -d'|' -f1,3,4)|$(grep -c "\[FAIL\] config $WORK/adir is not a file$" "$WORK/cfg-out")" "1|||1"
printf 'SSH_PORT="22"\n' >"$WORK/ok.conf"
check "control: --config <there> -> runs"                                   "$(cfg install '' --config "$WORK/ok.conf" | cut -d'|' -f1,2,4)" "0|0|install_run "
check "control: nothing named, none at the default path -> runs, as before" "$(cfg verify '' | cut -d'|' -f1,2,4)" "0|0|verify_cmd "
check "export --config <not there yet> -> writes it"                        "$(cfg export '' --config "$WORK/new.conf" | cut -d'|' -f1,2)|$(grep -c '^# DeePloy config' "$WORK/new.conf" 2>/dev/null)" "0|0|1"
check "export, DEEPLOY_CONF=<not there yet> -> writes it"                   "$(cfg export "DEEPLOY_CONF='$WORK/new2.conf'" | cut -d'|' -f1,2)|$(grep -c '^# DeePloy config' "$WORK/new2.conf" 2>/dev/null)" "0|0|1"

echo "== DZ Phase 7 dispatch: runs doublezero_run (pointer) iff state dz_enabled=true =="
# The enable DECISION is made EARLY in Phase 1 (base -> dz_should_enable), which
# is stubbed here; Phase 7 dispatch reads state dz_enabled. So simulate Phase 1's
# recorded decision and assert Phase 7 honors it.
reset_state; : >"$RAN"; state_set dz_enabled true;  install_run >/dev/null 2>&1
check "state dz_enabled=true: doublezero_run (pointer) ran" "$(grep -c '^doublezero_run$' "$RAN")" "1"
reset_state; : >"$RAN"; state_set dz_enabled false; install_run >/dev/null 2>&1
check "state dz_enabled=false: skipped"          "$(grep -c '^doublezero_run$' "$RAN")" "0"
reset_state; : >"$RAN"; install_run >/dev/null 2>&1   # unset -> default skip
check "no dz_enabled recorded: skipped"          "$(grep -c '^doublezero_run$' "$RAN")" "0"

echo "== REBOOT GATE (pre-reboot): installs oneshot, stops before phase 8 =="
reset_state; DZ_ENABLED=false
state_set reboot_required 1; state_set isolated_set "1-2,25-26"
: >"$RAN"; : >"$CALLS"
install_run >/dev/null 2>&1
check "phase 8 (start) NOT run before reboot" "$(grep -c '^start_run$' "$RAN")" "0"
check "phases 0-7 ran"                         "$(grep -c '^keys_run$' "$RAN")" "1"
check_true "resume service written"            "[[ -f \"$RESUME_SERVICE_FILE\" ]]"
check "resume ExecStart = install --resume --post-reboot" "$(grep -c 'ExecStart=.*install --resume --post-reboot' "$RESUME_SERVICE_FILE")" "1"
check "resume WantedBy=multi-user.target"      "$(grep -c 'WantedBy=multi-user.target' "$RESUME_SERVICE_FILE")" "1"
# systemd starts with an empty env; without these, Phase 8's catchup wait runs
# '/.local/.../solana' (empty $HOME) and cargo isn't on PATH. (env-class fix)
check "resume sets HOME=/root"                 "$(grep -c 'Environment=\"HOME=/root\"' "$RESUME_SERVICE_FILE")" "1"
check "resume sets PATH incl /root/.cargo/bin" "$(grep -c 'Environment=\"PATH=.*/root/.cargo/bin\"' "$RESUME_SERVICE_FILE")" "1"
check "resume service enabled"                 "$(grep -c 'systemctl enable deeploy-resume.service' "$CALLS")" "1"
check "reboot_pending recorded"                "$(state_has reboot_pending && echo y || echo n)" "y"
check "systemctl reboot issued (confirm Y)"    "$(grep -c 'systemctl reboot' "$CALLS")" "1"

echo "== N8: resume unit — quoted ExecStart path + root-ownership gate =="
# a checkout path with spaces renders QUOTED (systemd argv0 must not split)
reset_state
# The path must EXIST: the resume guard now refuses a target it cannot stat, so a
# purely synthetic path would be refused before the unit is ever rendered. The
# space in the directory name — the thing under test — is unchanged.
SPACEDIR="$WORK/dee ploy"; mkdir -p "$SPACEDIR"; printf '#!/bin/bash\n' >"$SPACEDIR/deeploy.sh"; chmod 755 "$SPACEDIR/deeploy.sh"
( DEEPLOY_SELF="$SPACEDIR/deeploy.sh" DEEPLOY_DIR="$SPACEDIR" _install_setup_resume_service ) >/dev/null 2>&1
check "ExecStart argv0 double-quoted (space-safe)" \
      "$(grep -cF "ExecStart=\"$SPACEDIR/deeploy.sh\" install --resume --post-reboot" "$RESUME_SERVICE_FILE")" "1"
# non-root-owned checkout -> REFUSED, no unit written (root-persistence vector)
deeploy_path_uid() { echo 501; }
reset_state
N8OUT=$( ( _install_setup_resume_service ) 2>&1 ); N8RC=$?
check "non-root checkout -> fail"                   "$N8RC" "1"
check_false "non-root checkout -> unit NOT written" "[[ -f \"$RESUME_SERVICE_FILE\" ]]"
check "message demands a root-owned checkout"       "$(grep -c 'root-owned' <<<"$N8OUT")" "1"
deeploy_path_uid() { echo 0; }
# group/world-writable checkout -> REFUSED
deeploy_path_mode() { echo 775; }
reset_state
( _install_setup_resume_service ) >/dev/null 2>&1
check "group-writable checkout -> fail"             "$?" "1"
check_false "group-writable -> unit NOT written"    "[[ -f \"$RESUME_SERVICE_FILE\" ]]"
deeploy_path_mode() { echo 755; }
# safe checkout (root, 0755) -> unit installs as before
reset_state
_install_setup_resume_service >/dev/null 2>&1
check_true "root-owned 0755 checkout -> unit written" "[[ -f \"$RESUME_SERVICE_FILE\" ]]"

echo "== N8b: a NON-EXECUTABLE entry point refuses before writing or enabling =="
# systemctl enable does not look at the executable bit. A 644 deeploy.sh enables
# cleanly and the failure lands at boot as status=203/EXEC — after the reboot, on
# a box whose disks were erased three phases earlier. rc6 shipped that, because
# git archive preserves index modes.
#
# 644 is NOT group- or world-writable, so the ownership predicate passes it. That
# is what makes this scenario about the new check: nothing else here can refuse.
deeploy_path_mode() { case "$1" in *deeploy.sh) echo 644;; *) echo 755;; esac; }
reset_state; : >"$CALLS"
NX=$( ( _install_setup_resume_service ) 2>&1 ); NXRC=$?
check "non-executable entry point -> fail"       "$NXRC" "1"
check_false "  and the unit is NOT written"      "[[ -f \"$RESUME_SERVICE_FILE\" ]]"
check "  and systemctl enable is NOT called"     "$(grep -c 'systemctl enable' "$CALLS")" "0"
check "  and daemon-reload is NOT called either" "$(grep -c 'daemon-reload' "$CALLS")" "0"
check "  message names the boot failure"         "$(grep -c '203/EXEC' <<<"$NX")" "1"
check "  message names the fix"                  "$(grep -c 'chmod +x' <<<"$NX")" "1"
# Subject control: this must refuse for the bit, not for ownership. If the
# message said root-owned, the scenario would be exercising the predicate next
# door and reporting it as this one.
check "  and it is NOT the ownership refusal"    "$(grep -c 'root-owned' <<<"$NX")" "0"
# The other direction, same scenario: with the bit back, both actions happen.
deeploy_path_mode() { echo 755; }
reset_state; : >"$CALLS"
_install_setup_resume_service >/dev/null 2>&1
check_true "  755 entry point -> unit IS written" "[[ -f \"$RESUME_SERVICE_FILE\" ]]"
check "  755 entry point -> enable IS called"     "$(grep -c 'systemctl enable deeploy-resume.service' "$CALLS")" "1"
# A target that cannot be stat'ed at all is a third branch, and must also refuse.
NY=$( ( DEEPLOY_SELF="$WORK/not-there/deeploy.sh" _install_setup_resume_service ) 2>&1 ); NYRC=$?
check "a target that does not exist -> fail"      "$NYRC" "1"
check "  and says so"                             "$(grep -c 'does not exist' <<<"$NY")" "1"

echo "== old-server reminder before the reboot gate (dz_enabled only) =="
# Pre-reboot branch calls dz_print_old_server_reminder when dz_enabled. Stub it
# to observe; gated on state so DZ-off runs never see it.
dz_print_old_server_reminder() { echo 'dz_old_server_reminder' >>"$RAN"; }
reset_state; state_set reboot_required 1; state_set isolated_set "1-2,25-26"; state_set dz_enabled true
: >"$RAN"; : >"$CALLS"; install_run >/dev/null 2>&1
check "DZ on: old-server reminder before gate" "$(grep -c '^dz_old_server_reminder$' "$RAN")" "1"
reset_state; state_set reboot_required 1; state_set isolated_set "1-2,25-26"; state_set dz_enabled false
: >"$RAN"; install_run >/dev/null 2>&1
check "DZ off: no old-server reminder"          "$(grep -c '^dz_old_server_reminder$' "$RAN")" "0"
unset -f dz_print_old_server_reminder

echo "== POST-REBOOT, isolation MATCHES: verify -> start -> self-disable =="
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
_install_read_isolated() { echo "1-2,25-26"; }
_install_read_cmdline()  { echo "ro quiet isolcpus=domain,managed_irq,1-2,25-26 nohz_full=1-2,25-26"; }
: >"$RAN"; : >"$CALLS"
POST_REBOOT=1 install_run >/dev/null 2>&1; POST_REBOOT=0
check "post-reboot: start_run ran"            "$(grep -c '^start_run$' "$RAN")" "1"
check "post-reboot: reboot_done set"          "$(state_has reboot_done && echo y || echo n)" "y"
check "post-reboot: resume service disabled"  "$(grep -c 'systemctl disable deeploy-resume.service' "$CALLS")" "1"

echo "== POST-REBOOT DZ: gated on dz_CONNECTED (not dz_enabled) — verify/restore only after dz-connect =="
# The boundary calls dz_resume only if dz_connected is set (a tunnel exists). DZ
# prepared-but-not-connected (the normal pre-swap state) must NOT trigger resume.
dz_resume() { echo 'dz_resume' >>"$RAN"; }            # observe the resume call
# Connected pre-reboot -> resume verifies/restores, does NOT re-run the prepare flow.
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set dz_enabled true; state_set dz_connected "$(date +%s 2>/dev/null || echo t)"
: >"$RAN"; : >"$CALLS"
POST_REBOOT=1 install_run >/dev/null 2>&1; POST_REBOOT=0
check "post-reboot dz_connected: dz_resume called" "$(grep -c '^dz_resume$' "$RAN")" "1"
check "post-reboot dz_connected: doublezero_run NOT re-run" "$(grep -c '^doublezero_run$' "$RAN")" "0"
check "post-reboot dz_connected: still started"    "$(grep -c '^start_run$' "$RAN")" "1"
# Prepared but NOT connected (dz_enabled=true, dz_connected unset) -> NO resume.
dz_resume() { echo 'dz_resume' >>"$RAN"; }
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set dz_enabled true     # prepared, but dz-connect hasn't run -> dz_connected unset
: >"$RAN"
POST_REBOOT=1 install_run >/dev/null 2>&1; POST_REBOOT=0
check "post-reboot prepared-not-connected: dz_resume NOT called" "$(grep -c '^dz_resume$' "$RAN")" "0"
unset -f dz_resume

echo "== N1: resume survives a dz_resume that EXITS (fail inside), not just returns =="
# fail() = exit 1; a bare 'dz_resume || warn' catches a RETURN but not an EXIT of
# the current shell — the resume service died BEFORE reboot_done/phase 8 and the
# staked node stayed down, unattended, on every boot. The boundary now runs
# dz_resume in a subshell, so BOTH failure shapes warn + continue to phase 8.
_install_read_isolated() { echo "1-2,25-26"; }
_install_read_cmdline()  { echo "ro quiet isolcpus=domain,managed_irq,1-2,25-26"; }
dz_resume() { echo 'dz_resume' >>"$RAN"; exit 1; }          # hard-exit shape (fail() inside)
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set dz_enabled true; state_set dz_connected t
: >"$RAN"; : >"$CALLS"
N1OUT=$( ( set -Eeuo pipefail; POST_REBOOT=1 install_run ) 2>&1 ); N1RC=$?
check "N1 exit-shape: install completes under -Eeuo (rc0)" "$N1RC" "0"
check "N1 exit-shape: dz_resume was attempted"             "$(grep -c '^dz_resume$' "$RAN")" "1"
check "N1 exit-shape: start_run STILL ran (phase 8)"       "$(grep -c '^start_run$' "$RAN")" "1"
check "N1 exit-shape: reboot_done latched"                 "$(state_has reboot_done && echo y || echo n)" "y"
check "N1 exit-shape: warns + reconnect commands (R10-11)" "$(grep -cF "reconnect manually: 'doublezero connect ibrl', then 'doublezero connect multicast --publish edge-solana-shreds'" <<<"$N1OUT")" "1"
check "R10-11: no advice to run dz-connect after the grant" "$(grep -c 'reconnect manually with: .*dz-connect' <<<"$N1OUT")" "0"
# plain return-1 shape: identical outcome (the pre-existing guard, still covered)
dz_resume() { echo 'dz_resume' >>"$RAN"; return 1; }
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set dz_enabled true; state_set dz_connected t
: >"$RAN"
POST_REBOOT=1 install_run >/dev/null 2>&1
check "N1 return-shape: start_run still ran"               "$(grep -c '^start_run$' "$RAN")" "1"
check "N1 return-shape: reboot_done latched"               "$(state_has reboot_done && echo y || echo n)" "y"
# happy path: dz_resume succeeds -> no warn, phase 8 runs (unchanged behavior)
dz_resume() { echo 'dz_resume' >>"$RAN"; return 0; }
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set dz_enabled true; state_set dz_connected t
: >"$RAN"
N1OK=$( POST_REBOOT=1 install_run 2>&1 )
check "N1 happy path: no restore-failed warn"              "$(grep -c 'restore FAILED' <<<"$N1OK")" "0"
check "N1 happy path: start_run ran"                       "$(grep -c '^start_run$' "$RAN")" "1"
unset -f dz_resume

echo "== POST-REBOOT, isolation MISMATCH: FAIL + diagnostics, validator NOT started =="
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"
_install_read_isolated() { echo "25-26"; }   # GRUB didn't fully apply
_install_read_cmdline()  { echo "ro quiet isolcpus=domain,managed_irq,25-26"; }
: >"$RAN"
DIAG=$( ( POST_REBOOT=1 install_run ) 2>&1 ); RC=$?
check "mismatch: install exits non-zero" "$RC" "1"
check "mismatch: start_run NOT called"   "$(grep -c '^start_run$' "$RAN")" "0"
check "mismatch: reboot_done NOT set"     "$(state_has reboot_done && echo y || echo n)" "n"
check "diag: expected set shown"          "$(grep -c 'expected isolated set : 1-2,25-26' <<<"$DIAG")" "1"
check "diag: actual set shown"            "$(grep -c 'actual   isolated set : 25-26' <<<"$DIAG")" "1"
check "diag: concrete fix (--only 2)"     "$(grep -c 'install --only 2' <<<"$DIAG")" "1"
check "diag: the reason is the XDP cores, and says nothing of PoH" "$(grep -c 'Why: the XDP cores are reserved for the retransmit threads' <<<"$DIAG")|$(grep -ci 'poh' <<<"$DIAG")" "1|0"

echo "== isolation mismatch: retry counter escalates, clears on match =="
reset_state; state_set isolated_set "1-2,25-26"
_install_read_isolated() { echo "25-26"; }
D=""; for _ in 1 2 3; do D=$( ( _install_verify_isolation ) 2>&1 || true ); done
check "escalation on 3rd boot" "$(grep -c 'attempt #3' <<<"$D")" "1"
check "mismatch count = 3"     "$(state_get isolation_mismatch_count)" "3"
_install_read_isolated() { echo "1-2,25-26"; }
_install_read_cmdline()  { echo "isolcpus=domain,managed_irq,1-2,25-26"; }
_install_verify_isolation >/dev/null 2>&1
check "counter cleared on match" "$(state_get isolation_mismatch_count 0)" "0"

echo "== POST-REBOOT never runs an un-done interactive phase =="
reset_state   # nothing done
: >"$RAN"
( POST_REBOOT=1 install_run ) >/dev/null 2>&1
check "post-reboot + un-done phase 0 -> fail" "$?" "1"
check "no phase ran"                          "$(wc -l <"$RAN" | tr -d ' ')" "0"

echo "== no reboot needed -> phase 8 runs directly, no resume service =="
reset_state; : >"$RAN"; : >"$CALLS"
install_run >/dev/null 2>&1
check "start_run ran (no gate)"         "$(grep -c '^start_run$' "$RAN")" "1"
check_false "no resume service written" "[[ -f \"$RESUME_SERVICE_FILE\" ]]"

echo "== I5: manual --resume after the reboot already happened -> verify + Phase 8 (no 2nd reboot) =="
# The resume service died before recording reboot_done; the operator runs a manual
# 'install --resume' (POST_REBOOT=0). The booted cmdline already carries the wanted
# isolation, so the boundary detects that, verifies, and proceeds — it must NOT
# re-prompt a second pointless reboot.
reset_state; mark_07_done
state_set reboot_required 1; state_set isolated_set "1-2,25-26"
state_set reboot_pending "earlier-ts"            # a reboot WAS armed; the box rebooted
_install_read_isolated() { echo "1-2,25-26"; }                            # isolation is live
_install_read_cmdline()  { echo "isolcpus=domain,managed_irq,1-2,25-26 nohz_full=1-2,25-26"; }
: >"$RAN"; : >"$CALLS"
POST_REBOOT=0 install_run >/dev/null 2>&1
check "I5: proceeded to Phase 8 (start_run ran)" "$(grep -c '^start_run$' "$RAN")" "1"
check "I5: reboot_done now latched"              "$(state_has reboot_done && echo y || echo n)" "y"
check "I5: NO second reboot issued"              "$(grep -c 'systemctl reboot' "$CALLS")" "0"
check_false "I5: did NOT (re)write a resume service" "[[ -f \"$RESUME_SERVICE_FILE\" ]]"

echo "== the resume unit is switched off once phase 8 is done, whichever run did it =="
# armed: what the run before the reboot leaves, the unit's file and the reboot it was armed for
armed() { reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"; state_set reboot_pending "earlier-ts"
          printf '[Unit]\n' >"$RESUME_SERVICE_FILE"; : >"$RAN"; : >"$CALLS"; }
off() { printf '%s|%s|%s' "$(grep -c '^start_run$' "$RAN")" "$(grep -c '^systemctl disable deeploy-resume.service$' "$CALLS")" "$(state_has reboot_pending && echo pending || echo cleared)"; }
_install_read_isolated() { echo "1-2,25-26"; }
live()   { _install_read_cmdline() { echo "isolcpus=domain,managed_irq,1-2,25-26 nohz_full=1-2,25-26"; }; }   # the box has rebooted
before() { _install_read_cmdline() { echo "ro quiet"; }; }                                                  # it has not
live;   armed; POST_REBOOT=0 install_run >/dev/null 2>&1
check "(a) install --resume by hand after the reboot, phase 8 passes -> switched off" "$(off)" "1|1|cleared"
before; armed; POST_REBOOT=0 install_run >/dev/null 2>&1
check "(b) At the reboot prompt DeePloy calls enable once and does not call disable." "$(off)|$(grep -c '^systemctl enable deeploy-resume.service$' "$CALLS")" "0|0|pending|1"
before; armed; ONLY_PHASE=6 install_run >/dev/null 2>&1; ONLY_PHASE=""
check "(c) --only 6 before the reboot, phase 8 not done -> left as it is"             "$(off)|$(grep -c '^validatorcfg_run$' "$RAN")" "0|0|pending|1"
live;   armed; POST_REBOOT=1 install_run >/dev/null 2>&1; POST_REBOOT=0
check "(d) the unit itself, after the reboot -> switched off, as before"              "$(off)" "1|1|cleared"
before; armed; mark_phase_done 8; ONLY_PHASE=6 install_run >/dev/null 2>&1; ONLY_PHASE=""
check "a finished box, the unit's file still there: --only 6 -> switched off"         "$(off)" "0|1|cleared"
before; armed; state_clear reboot_pending; mark_phase_done 8; ONLY_PHASE=6 install_run >/dev/null 2>&1; ONLY_PHASE=""
check "  the unit's file there, the mark of its reboot gone -> switched off all the same" "$(off)" "0|1|cleared"
reset_state; : >"$RAN"; : >"$CALLS"; install_run >/dev/null 2>&1
check "  no reboot was needed, so there is no unit -> nothing to switch off"          "$(off)" "1|0|cleared"
live

echo "== R1: the GRUB parameters of a box with nothing isolated (_install_grub_params_live) =="
_install_read_cmdline() { echo "ro quiet isolcpus=domain,managed_irq,1-2,25-26 nohz_full=1-2,25-26"; }
check_true  "a set: its isolcpus value is on the command line"     '_install_grub_params_live 1-2,25-26'
check_false "a set: another value is not"                           '_install_grub_params_live 1-4,25-28'
_install_read_cmdline() { echo "ro quiet amd_pstate=passive nvme_core.default_ps_max_latency_us=0"; }
check_true  "no set: the two fixed parameters, no isolcpus"         '_install_grub_params_live ""'
_install_read_cmdline() { echo "ro quiet amd_pstate=passive"; }
check_false "no set: nvme_core missing"                              '_install_grub_params_live ""'
_install_read_cmdline() { echo "ro quiet nvme_core.default_ps_max_latency_us=0"; }
check_false "no set: amd_pstate missing"                             '_install_grub_params_live ""'
_install_read_cmdline() { echo "ro quiet"; }
check_false "no set: neither there yet"                              '_install_grub_params_live ""'
_install_read_cmdline() { echo "ro quiet amd_pstate=passive nvme_core.default_ps_max_latency_us=0 isolcpus=domain,managed_irq,1-2,10,25-26,34"; }
check_false "no set: an older install's isolation still on the line = not rebooted onto the new GRUB" '_install_grub_params_live ""'

echo "== R1: the reboot gate accepts an empty isolated set (no XDP cores, nothing isolated) =="
reset_state; DZ_ENABLED=false
state_set reboot_required 1                       # isolated_set stays empty
_install_read_isolated() { echo ""; }
_install_read_cmdline()  { echo "ro quiet"; }     # not rebooted yet
: >"$RAN"; : >"$CALLS"
install_run >"$WORK/gate0.out" 2>&1
check "empty set, pre-reboot: phase 8 NOT run, the box is asked to reboot" "$(grep -c '^start_run$' "$RAN")|$(grep -c 'systemctl reboot' "$CALLS")|$(grep -c 'enable deeploy-resume.service' "$CALLS")" "0|1|1"
check "empty set, pre-reboot: the step names the GRUB parameters, not an isolation" "$(grep -c 'Reboot required to apply the GRUB kernel parameters' "$WORK/gate0.out")|$(grep -c 'Reboot required to apply CPU isolation' "$WORK/gate0.out")" "1|0"
: >"$RAN"; : >"$CALLS"
POST_REBOOT=1 install_run >"$WORK/gate1.out" 2>&1; GRC=$?; POST_REBOOT=0
check "empty set, post-reboot: nothing to verify, phase 8 runs, reboot_done latched" "$GRC|$(grep -c 'No isolated set recorded' "$WORK/gate1.out")|$(grep -c '^start_run$' "$RAN")|$(state_has reboot_done && echo y || echo n)" "0|1|1|y"
# a manual --resume after the reboot already happened: the booted line carries the two parameters, no isolcpus
reset_state; mark_07_done; state_set reboot_required 1; state_set reboot_pending "earlier-ts"
_install_read_cmdline()  { echo "ro quiet amd_pstate=passive nvme_core.default_ps_max_latency_us=0"; }
: >"$RAN"; : >"$CALLS"
POST_REBOOT=0 install_run >"$WORK/gate2.out" 2>&1
check "empty set, manual --resume after the reboot: phase 8 runs, no second reboot" "$(grep -c '^start_run$' "$RAN")|$(grep -c 'systemctl reboot' "$CALLS")|$(grep -c 'Reboot for the GRUB kernel parameters already applied' "$WORK/gate2.out")" "1|0|1"
# ... but not while the older install's isolation is still the booted one
reset_state; mark_07_done; state_set reboot_required 1; state_set reboot_pending "earlier-ts"
_install_read_cmdline()  { echo "ro quiet amd_pstate=passive nvme_core.default_ps_max_latency_us=0 isolcpus=domain,managed_irq,1-2,10,25-26,34"; }
: >"$RAN"; : >"$CALLS"
POST_REBOOT=0 install_run >"$WORK/gate3.out" 2>&1
check "empty set, the older isolation still booted: asks for the reboot, phase 8 not run" "$(grep -c '^start_run$' "$RAN")|$(grep -c 'systemctl reboot' "$CALLS")" "0|1"
_install_read_isolated() { echo "1-2,25-26"; }
_install_read_cmdline()  { echo "isolcpus=domain,managed_irq,1-2,25-26"; }

echo "== R1: a degraded (non-zero) start_run does NOT mark phase 8 done =="
# start_run returns non-zero when the node never synced (catchup failed). Under
# set -e that aborts run_phase before phase_end, so phase 8 stays un-done and an
# idempotent resume re-attempts it instead of skipping a node that never synced.
reset_state; clear_phase 8
start_run() { echo 'start_run' >>"$RAN"; return 1; }   # simulate a degraded finish
: >"$RAN"
( set -Eeuo pipefail; ONLY_PHASE=8 install_run ) >/dev/null 2>&1; RC=$?; ONLY_PHASE=""
check "R1: degraded start_run -> install exits non-zero" "$RC" "1"
check "R1: degraded start_run actually ran"              "$(grep -c '^start_run$' "$RAN")" "1"
check "R1: phase 8 NOT marked done"                      "$(is_phase_done 8 && echo y || echo n)" "n"
start_run() { echo 'start_run' >>"$RAN"; }   # restore the suite stub

echo "== a path with a space: every command DeePloy prints keeps it whole (deeploy_cmd, deeploy_q) =="
SPACED="$WORK/a dir/it's/deeploy.sh"
words() { eval "set -- $1"; printf '%s|' "$@"; }      # a command as printed -> its words, as a shell reads them
check "deeploy_cmd: a shell reads the path back whole"   "$(DEEPLOY_CMD="$SPACED"; words "$(deeploy_cmd) install --resume")" "$SPACED|install|--resume|"
check "  control: a plain path is printed as it is"      "$(DEEPLOY_CMD=/root/deeploy/deeploy.sh; deeploy_cmd)" "/root/deeploy/deeploy.sh"
check "deeploy_q: another path, the same"                "$(words "chown -R root:root $(deeploy_q "$WORK/a dir")")" "chown|-R|root:root|$WORK/a dir|"
OUT=$( ( DEEPLOY_CMD="$SPACED" SUBCMD=install; deeploy_init_traps; fail boom ) 2>&1 )
check "  the Resume line under a failure"                "$(words "$(sed -n 's/^  Resume:   //p' <<<"$OUT")")" "$SPACED|install|--resume|"
reset_state; mark_07_done; state_set reboot_required 1; state_set isolated_set "1-2,25-26"; _install_read_cmdline() { echo "ro quiet"; }
OUT=$( ( DEEPLOY_CMD="$SPACED"; _install_reboot_boundary ) 2>&1 )
check "  the reboot's manual way on"                     "$(words "$(sed -n 's/^ *Manual alternative after reboot:  //p' <<<"$OUT")")" "$SPACED|install|--resume|"
live
# The class: DeePloy's path is read raw only where it is defined, handed to a check, or written
# into the resume unit (quoted for systemd); every line that prints it takes it through the two.
# shellcheck disable=SC2016  # the patterns are grep's, not the shell's
RAW=$(grep -n -E '\$\{?DEEPLOY_(CMD|SELF|DIR)\b' "$ROOT/deeploy.sh" "$ROOT"/lib/*.sh | grep -v -E '^[^:]+:[0-9]+: *#' \
    | grep -v -E ':(DEEPLOY_SELF="\$\(cd |DEEPLOY_DIR="\$\(dirname "\$DEEPLOY_SELF"\)"|LIB="\$\{DEEPLOY_LIB_DIR:-\$DEEPLOY_DIR/lib\}"|DEEPLOY_CMD="\$\{DEEPLOY_CMD:-\$\{DEEPLOY_SELF:-|deeploy_cmd\(\) \{ deeploy_q "\$\{DEEPLOY_CMD:-|ExecStart=\\"\$\{DEEPLOY_SELF\}\\" install )' \
    | grep -v -E 'why="\$\(deeploy_(root_surface_unsafe|not_executable)_reason |\$\(deeploy_q "\$\{?DEEPLOY_(DIR|SELF)|local dir="\$\{DEEPLOY_DIR:-\}"|this DeePloy checkout \(\$\{DEEPLOY_DIR:-\?\}\)|(FD_SHARE|OVERLAY_DIR)="\$\{DEEPLOY_(SHARE|OVERLAY)_DIR:-\$\{DEEPLOY_DIR:-\.\}/')
check "no other line prints DeePloy's path raw"          "${RAW:-none}" "none"
# shellcheck disable=SC2016  # a raw line, as it would stand in the code
check "  control: the scan sees a raw one"               "$(printf 'info "run ${DEEPLOY_CMD} verify"\n' | grep -c -E '\$\{?DEEPLOY_(CMD|SELF|DIR)\b')" "1"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
