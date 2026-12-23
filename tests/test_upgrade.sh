#!/usr/bin/env bash
# Self-contained tests for lib/upgrade.sh — no network, no build, no validator.
# toolchain functions, identity probes, release API, systemctl are mocked.
# Focus: the live-identity guard (getIdentity, before the build and before every
# restart, --rollback included), no-auto-jump tag selection, toolchain reuse
# (no flag drift), and rollback (one symlink flip).
#
# Mocks shadow real commands and are invoked indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never

# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
source "$ROOT/lib/common.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/constants.sh
source "$ROOT/lib/constants.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/toolchain.sh
source "$ROOT/lib/toolchain.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/upgrade.sh
source "$ROOT/lib/upgrade.sh"

PASS=0; FAIL=0
check()      { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
check_true() { if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }
# lines_with <substring> <text> — every line of <text> containing it, whole
lines_with() { local l; while IFS= read -r l; do [[ "$l" == *"$1"* ]] && printf '%s\n' "$l"; done <<<"$2"; }

DRY_RUN=0 common_init
CALLS="$WORK/calls"; : >"$CALLS"
systemctl() { echo "systemctl $*" >>"$CALLS"; }

# The tag sections below use tags under the BAM floor: the box they stand for was rendered for
# MEV_MODE=relayer, whose floor (v4.2.0-jito) is the one they test. The BAM floor has a section of its own.
state_set mev_mode relayer
echo "== check_releases: default = current tag (no auto-jump to latest) =="
_upgrade_fetch_tags() { case "$1" in *jito-solana*) printf 'v4.2.1-jito\nv4.2.0-jito\nv4.1.2-jito\n';;
                                     *agave*)       printf 'v4.2.1\nv4.2.0\n';; esac; }
state_set jito_tag v4.2.0-jito
upgrade_check_releases >/dev/null 2>&1
check "tag defaults to CURRENT, not latest" "$UPGRADE_TAG" "v4.2.0-jito"

echo "== version floor: refuse to upgrade BELOW the minimum client =="
# An upgrade DOWN to a pre-4.2 client rebuilds fine and then fails to start
# against the validator.sh already on the box (--no-xdp, where XDP is off).
state_set jito_tag v4.2.1-jito
ask() { REPLY="v4.0.0-jito"; }
UPOUT=$( ( upgrade_check_releases ) 2>&1 ); UPRC=$?
check "below-floor tag -> upgrade aborts"     "$UPRC" "1"
check "message refuses by name"               "$(grep -c 'refusing to upgrade' <<<"$UPOUT")" "1"
check "message names the floor + the flag"     "$(grep -c "passes --no-xdp where XDP is off, and --no-xdp first exists in ${DEEPLOY_MIN_JITO_TAG}" <<<"$UPOUT")" "1"
check "message names no flag the validator.sh no longer carries" "$(grep -c 'poh-pinned-cpu-core' <<<"$UPOUT")" "0"
ask() { REPLY="v4.1.2-jito"; }                # last pre-floor release: also refused
( upgrade_check_releases ) >/dev/null 2>&1
check "4.1.2 -> refused too"                  "$?" "1"
# garbage is refused by the shape check before the floor; the floor's own
# reason is covered in test_common
ask() { REPLY="not-a-tag"; }
UPG=$( ( upgrade_check_releases ) 2>&1 ); UPGRC=$?
check "garbage tag -> aborts"                 "$UPGRC" "1"
check "garbage named as not-a-version-tag"    "$(grep -c 'is not a jito-solana version tag' <<<"$UPG")" "1"
ask() { REPLY="v4.2.1-jito"; }
( upgrade_check_releases ) >/dev/null 2>&1
check "supported tag proceeds"                "$?" "0"

echo "== tag shape: the agave list is for reference; a bare Agave tag is refused =="
# An agave tag such as v4.3.0 can appear in the agave list the picker prints;
# v4.3.0 clears the floor on its numbers and exists in the jito-solana repo
# too. rc8 only warned on it — and warned on v4.3.0-jito.0 as well. The marker
# line is echoed after the call in the same subshell: present means the choice
# stood.
state_set jito_tag v4.2.1-jito
ask() { REPLY="v4.3.0"; }
UPA=$( ( upgrade_check_releases; echo "CHOSEN $UPGRADE_TAG" ) 2>&1 ); UPARC=$?
check "bare Agave v4.3.0 -> upgrade refused"  "$([[ $UPARC -ne 0 ]] && echo refused || echo "rc=$UPARC")" "refused"
check "refusal names the tag and the shape"   "$(grep -cF "'v4.3.0': it is not a jito-solana version tag" <<<"$UPA")" "1"
check "refusal spells out the form"           "$(grep -cF 'vMAJOR.MINOR.PATCH[-alpha.N|-beta.N|-rc.N]-jito[.N]' <<<"$UPA")" "1"
check "refusal: the choice does not stand"    "$(lines_with CHOSEN "$UPA")" ""
ask() { REPLY="v4.3.0-jito.0"; }
UPJ=$( ( upgrade_check_releases; echo "CHOSEN $UPGRADE_TAG" ) 2>&1 ); UPJRC=$?
check "v4.3.0-jito.0 -> proceeds"             "$UPJRC" "0"
check "v4.3.0-jito.0 -> the choice stands"    "$(lines_with CHOSEN "$UPJ")" "CHOSEN v4.3.0-jito.0"
# No shape warning; the one warning left is the recommendation (v4.3.0 < 4.5.1).
check "v4.3.0-jito.0 -> one warning, the recommendation" \
      "$(lines_with WARN "$UPJ" | grep -c "below the recommended ${DEEPLOY_RECOMMENDED_JITO_TAG:-?}")|$(lines_with WARN "$UPJ" | wc -l | tr -d ' ')" "1|1"
ask() { REPLY="${DEEPLOY_RECOMMENDED_JITO_TAG:-v4.3.2-jito}"; }
UPR=$( ( upgrade_check_releases; echo "CHOSEN $UPGRADE_TAG" ) 2>&1 ); UPRRC=$?
check "the recommended tag -> proceeds, no warning" "$UPRRC|$(lines_with WARN "$UPR")" "0|"
ask() { REPLY="v4.5.0-rc.1-jito"; }
UPR=$( ( upgrade_check_releases; echo "CHOSEN $UPGRADE_TAG" ) 2>&1 ); UPRRC=$?
check "v4.5.0-rc.1-jito -> proceeds, with the recommendation's warning" "$UPRRC|$(lines_with CHOSEN "$UPR")|$(lines_with WARN "$UPR" | grep -c 'v4.5.0-rc.1-jito is below the recommended')" "0|CHOSEN v4.5.0-rc.1-jito|1"
unset -f ask
state_clear mev_mode

echo "== the BAM floor: a box rendered for MEV_MODE=bam is not upgraded below v4.5.1-jito =="
# Its validator.sh names Jito's node registry, which needs jito-solana v4.5.1-jito or later.
_upgrade_fetch_tags() { case "$1" in *jito-solana*) printf 'v4.5.1-jito\nv4.5.0-jito\n';; *agave*) printf 'v4.5.1\n';; esac; }
ask() { REPLY="$UPBAM_TAG"; }
upbam() { UPBAM_TAG=$1; ( upgrade_check_releases && echo "CHOSEN $UPGRADE_TAG" ) >"$WORK/upbam.out" 2>&1
          printf '%s|%s' "$?" "$(grep -c '^CHOSEN ' "$WORK/upbam.out")"; }
state_set jito_tag v4.5.1-jito; state_set mev_mode bam
check "bam box, to v4.5.0-jito -> refused"                    "$(upbam v4.5.0-jito)" "1|0"
check "  the reason, and the tag to choose"                   "$(grep -cF "refusing to upgrade to 'v4.5.0-jito': v4.5.0-jito comes before v4.5.1-jito, and Jito's node registry needs jito-solana v4.5.1-jito or later; with MEV_MODE=bam DeePloy writes the registry as the BAM address. Choose v4.5.1-jito or newer." "$WORK/upbam.out")" "1"
check "  to v4.5.1-rc.1-jito -> refused: a prerelease comes before it" "$(upbam v4.5.1-rc.1-jito)" "1|0"
check "bam box, to v4.5.1-jito -> proceeds"                   "$(upbam v4.5.1-jito)" "0|1"
# docs/UPGRADE.md, "From 0.1.2": such a box has v4.5.0-jito recorded, and the prompt offers that tag.
state_set jito_tag v4.5.0-jito
ask() { REPLY="$2"; }
check "a 0.1.2 box, a bare Enter -> the recorded v4.5.0-jito, refused" "$(upbam -)|$(grep -cF "refusing to upgrade to 'v4.5.0-jito'" "$WORK/upbam.out")" "1|0|1"
ask() { REPLY="$UPBAM_TAG"; }
check "  v4.5.1-jito typed -> proceeds"                       "$(upbam v4.5.1-jito)" "0|1"
state_set jito_tag v4.5.1-jito
state_clear mev_mode
check "no mode recorded: taken for bam, v4.5.0-jito refused"  "$(upbam v4.5.0-jito)" "1|0"
state_set mev_mode relayer
check "relayer box, to v4.5.0-jito -> proceeds: its floor stays v4.2.0-jito" "$(upbam v4.5.0-jito)" "0|1"
check "  the box's recorded mode decides, not MEV_MODE in the environment" "$(MEV_MODE=bam upbam v4.5.0-jito)" "0|1"
unset -f ask
state_clear mev_mode; state_set jito_tag v4.2.1-jito

echo "== R10-1: live-identity guard (getIdentity, fail-closed) =="
# Only system-level seams are mocked — pgrep (is the process up), curl (the
# local RPC) and a solana-keygen stub — so the same cases also run against the
# rc9 guard, which read argv and a staked keypair file. On the box argv is the
# sync identity whatever set-identity did; that guard is red on every case
# below that expects a prompt.
SYNC_PK="SyncPubCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"
STAKED_PK="StakedPubAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
mkdir -p "$WORK/bin"
cat >"$WORK/bin/solana-keygen" <<EOF
#!/bin/bash
[[ "\$1" == pubkey ]] || exit 1
case "\$2" in *sync-identity*) echo "$SYNC_PK";; *) echo "OtherPubDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD";; esac
EOF
chmod +x "$WORK/bin/solana-keygen"
SOLANA_BIN="$WORK/bin"
: >"$WORK/sync-identity.json"
state_set sync_identity "$WORK/sync-identity.json"
PROC_UP=1
pgrep() { [[ "$PROC_UP" == 1 ]] && echo 4242; }
# One answer per getIdentity call — a pubkey, DOWN or GARBAGE; the last repeats.
RPCQ="$WORK/rpc-queue"
rpc_answers() { printf '%s\n' "$@" >"$RPCQ"; }
curl() {
    [[ "$*" == *getIdentity* ]] || return 7
    local a; a=$(head -1 "$RPCQ")
    if (( $(wc -l <"$RPCQ") > 1 )); then tail -n +2 "$RPCQ" >"$RPCQ.next"; mv "$RPCQ.next" "$RPCQ"; fi
    case "$a" in
        DOWN)    return 7 ;;
        GARBAGE) echo '<html>502 Bad Gateway</html>' ;;
        *)       printf '{"jsonrpc":"2.0","result":{"identity":"%s"},"id":1}\n' "$a" ;;
    esac
}
GATES="$WORK/gates"
require_yes() { echo GATE >>"$GATES"; return "${GATE_RC:-1}"; }
gates() { local n; n=$(wc -l <"$GATES"); echo $((n)); }
reset_case() { : >"$GATES"; : >"$CALLS"; GATE_RC=1; PROC_UP=1; }

reset_case; rpc_answers "$SYNC_PK"
GOUT=$( ( upgrade_identity_guard "before the build" ) 2>&1 ); GRC=$?
check "RPC = sync -> proceeds"                     "$GRC" "0"
check "RPC = sync -> no prompt"                    "$(gates)" "0"
check "RPC = sync -> names the sync identity"      "$(grep -c "on the sync identity ($SYNC_PK" <<<"$GOUT")" "1"

reset_case; rpc_answers "$STAKED_PK"
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "RPC = another pubkey -> prompt"             "$(gates)" "1"
check "RPC = another pubkey, non-interactive -> ABORT" "$GRC" "1"
reset_case; rpc_answers "$STAKED_PK"; GATE_RC=0; STAKED_RESTART=0
upgrade_identity_guard >/dev/null 2>&1; GRC=$?
check "RPC = another pubkey, confirmed -> proceed" "$GRC" "0"
check "... and STAKED_RESTART is flagged"          "$STAKED_RESTART" "1"
# README Status: what of this ran on hardware. The sync-identity path ran twice
# (2026-10-13, 2026-10-19); the staked one, behind its typed yes, has not.
check "README: the rc10 upgrades on hardware are named" "$(grep -c 'upgrade. of 0.1.0-rc10 then ran twice' "$ROOT/README.md")" "1"
check "README: the staked-identity path is named as not run" "$(grep -c 'that path has not run on hardware' "$ROOT/README.md")" "1"
check "README: no 'Nothing changed after 0.1.0-rc9'"   "$(grep -c 'Nothing changed after 0.1.0-rc9' "$ROOT/README.md")" "0"

reset_case; rpc_answers DOWN
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "RPC down, process up -> prompt"             "$(gates)" "1"
check "RPC down, process up -> ABORT"              "$GRC" "1"

reset_case; rpc_answers GARBAGE
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "process up, identity unparsable -> prompt"  "$(gates)" "1"

# Under DeePloy's ERR trap a non-zero status inside $( ) prints a stray
# "[FAIL] line N" (ERR-NOISE-SUBST); the probes must stay quiet on failure.
reset_case; rpc_answers DOWN; GATE_RC=0
NOISE=$( ( set -E; deeploy_init_traps; trap - EXIT; upgrade_identity_guard ) 2>&1 )
check "RPC down -> no stray [FAIL] line from the ERR trap" "$(grep -cE '\[FAIL\] line [0-9]+' <<<"$NOISE")" "0"

reset_case; PROC_UP=0; rpc_answers DOWN
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "not running (no answer, no process) -> proceed" "$GRC" "0"
check "not running (no answer, no process) -> no prompt" "$(gates)" "0"

# The node's answer decides, not the argv pattern: pgrep is asked only when
# getIdentity is silent.
reset_case; PROC_UP=0; rpc_answers "$STAKED_PK"
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "no process found, RPC = another pubkey -> prompt" "$(gates)" "1"
reset_case; PROC_UP=0; rpc_answers "$SYNC_PK"
( upgrade_identity_guard ) >/dev/null 2>&1; GRC=$?
check "no process found, RPC = sync -> no prompt"  "$(gates)" "0"

# The whole upgrade: sync before the build, another key right before the
# restart. Build and release check are stubbed inside the subshell only.
reset_case; rpc_answers "$SYNC_PK" "$STAKED_PK"
( require_root() { :; }; upgrade_check_releases() { UPGRADE_TAG=v4.3.0-jito.0; }
  upgrade_build() { JITO_TAG="$UPGRADE_TAG"; echo build >>"$CALLS"; }
  upgrade_run ) >/dev/null 2>&1
check "identity changes during the build -> prompt before the restart" "$(gates)" "1"
check "... non-interactive -> no restart"          "$(grep -c 'systemctl restart solana' "$CALLS")" "0"
check "... the build itself ran"                   "$(grep -c '^build$' "$CALLS")" "1"

# --rollback restarts solana too: same guard, before anything is flipped.
# mk_release <dir>: a release as far as --rollback looks at one
mk_release() { mkdir -p "$1/bin"; : >"$1/bin/agave-validator"; chmod 755 "$1/bin/agave-validator"; }
mk_release "$WORK/rb/old"; mk_release "$WORK/rb/new"; ln -sfn "$WORK/rb/new" "$WORK/rb/active"
state_set previous_release "$WORK/rb/old"
reset_case; rpc_answers "$STAKED_PK"
( require_root() { :; }; ACTIVE_RELEASE="$WORK/rb/active" ROLLBACK=1 upgrade_run ) >/dev/null 2>&1
check "--rollback, RPC = another pubkey -> prompt" "$(gates)" "1"
check "... declined -> no restart"                 "$(grep -c 'systemctl restart solana' "$CALLS")" "0"
check "... declined -> active_release untouched"   "$(readlink "$WORK/rb/active")" "$WORK/rb/new"
reset_case; rpc_answers "$SYNC_PK"
( require_root() { :; }; ACTIVE_RELEASE="$WORK/rb/active" ROLLBACK=1 upgrade_run ) >/dev/null 2>&1
check "--rollback, RPC = sync -> no prompt"        "$(gates)" "0"
check "--rollback, RPC = sync -> restarted"        "$(grep -c 'systemctl restart solana' "$CALLS")" "1"
check "--rollback, RPC = sync -> flipped"          "$(readlink "$WORK/rb/active")" "$WORK/rb/old"
# What an install leaves as the previous release: phase 4 installs the Anza CLI before the build, with a solana and no validator in it.
ANZA="$WORK/rb/releases/4.4.2/solana-release"; mkdir -p "$ANZA/bin" "$WORK/rb/built"; ln -sfn "$ANZA" "$WORK/rb/active"; state_clear previous_release
for f in "$ANZA/bin/solana" "$WORK/rb/built/agave-validator"; do : >"$f"; chmod 755 "$f"; done
JITO_TAG=v4.5.0-jito RELEASES_DIR="$WORK/rb/releases" ACTIVE_RELEASE="$WORK/rb/active" toolchain_install_release "$WORK/rb/built" >/dev/null 2>&1
state_clear solana_bin
JITO="$WORK/rb/releases/v4.5.0-jito"
check "after an install: the build is active, the previous release is the Anza CLI's" "$(readlink "$WORK/rb/active")|$(state_get previous_release)" "$JITO|$ANZA"
rollback() { reset_case; rpc_answers "$SYNC_PK"; RBO=$( ( require_root() { :; }; ACTIVE_RELEASE="$WORK/rb/active" ROLLBACK=1 upgrade_run ) 2>&1 ); RBRC=$?; }
left() { printf '%s|%s' "$(readlink "$WORK/rb/active")" "$(grep -c 'systemctl restart solana' "$CALLS")"; }      # active_release|restarts
rollback
check "--rollback to it -> refused, and it is named" "$RBRC|$(grep -cF "refusing to roll back to $ANZA: there is no bin/agave-validator in it" <<<"$RBO")" "1|1"
check "... before the identity is asked for"         "$(grep -c 'Identity check' <<<"$RBO")" "0"
check "... nothing flipped, nothing restarted"       "$(left)" "$JITO|0"
: >"$ANZA/bin/agave-validator"; chmod 644 "$ANZA/bin/agave-validator"; rollback
check "an agave-validator that cannot be executed -> refused too" "$RBRC|$(left)" "1|$JITO|0"
chmod 755 "$ANZA/bin/agave-validator"; rollback
check "control: one that can -> flipped and restarted" "$RBRC|$(left)" "0|$ANZA|1"
# The hint after an upgrade names --rollback only where it works. A rebuild of the tag the install built keeps what the install recorded.
restarted() { reset_case; rpc_answers "$SYNC_PK"; RBO=$( ( JITO_TAG=v4.5.0-jito upgrade_restart ) 2>&1 ); RBRC=$?; printf '%s|%s' "$RBRC" "$(grep -c 'rollback: deeploy.sh upgrade --rollback' <<<"$RBO")"; }      # rc|hints
state_set previous_release "$JITO"; rm -f "$JITO/bin/agave-validator"
check "after an upgrade, the previous release has no validator -> no hint" "$(restarted)" "0|0"
mk_release "$JITO"
check "... it has one -> the hint"                                        "$(restarted)" "0|1"
state_clear previous_release
check "... there is none -> no hint"                                      "$(restarted)" "0|0"
PROC_UP=0                     # below: the validator is not running

echo "== upgrade_build reuses the toolchain (identical recipe, no drift) =="
BUILDLOG="$WORK/build"; : >"$BUILDLOG"
for f in toolchain_fetch_source toolchain_apply_overlay toolchain_inject_lto_profile \
         toolchain_patch_cargo_script toolchain_compile toolchain_install_release \
         toolchain_write_threshold toolchain_setcap toolchain_verify; do
    eval "${f}() { echo '${f}' >>'$BUILDLOG'; }"
done
UPGRADE_TAG=v4.0.1-jito upgrade_build >/dev/null 2>&1
check "fetch source"        "$(grep -c toolchain_fetch_source "$BUILDLOG")" "1"
check "overlay-aware"       "$(grep -c toolchain_apply_overlay "$BUILDLOG")" "1"
check "compile (pinned flags)" "$(grep -c toolchain_compile "$BUILDLOG")" "1"
check "install_release (keeps previous)" "$(grep -c toolchain_install_release "$BUILDLOG")" "1"
check "5-cap setcap"        "$(grep -c toolchain_setcap "$BUILDLOG")" "1"
check "threshold (overlay-gated)" "$(grep -c toolchain_write_threshold "$BUILDLOG")" "1"
CL=$(grep -n toolchain_compile "$BUILDLOG" | cut -d: -f1)
IL=$(grep -n toolchain_install_release "$BUILDLOG" | cut -d: -f1)
check_true "compile BEFORE install_release" "[[ $CL -lt $IL ]]"
check "jito_tag updated in state" "$(state_get jito_tag)" "v4.0.1-jito"

echo "== rollback: one symlink flip + restart =="
export ACTIVE_RELEASE="$WORK/active"
mk_release "$WORK/releases/v3.1.14-jito"; mk_release "$WORK/releases/v4.0.1-jito"
ln -sfn "$WORK/releases/v4.0.1-jito" "$ACTIVE_RELEASE"
state_set previous_release "$WORK/releases/v3.1.14-jito"
: >"$CALLS"
upgrade_rollback >/dev/null 2>&1
check "active_release flipped to previous" "$(readlink "$ACTIVE_RELEASE")" "$WORK/releases/v3.1.14-jito"
check "restart issued"                     "$(grep -c 'systemctl restart solana' "$CALLS")" "1"
state_clear previous_release
( upgrade_rollback ) >/dev/null 2>&1
check "no previous release -> rollback fails" "$?" "1"

echo "== 7f: _upgrade_fetch_tags — canned GitHub JSON parse; malformed/empty tolerated =="
# Restore the REAL parser (the release-check section mocked it wholesale), then
# drive it with a curl mock returning real-shaped release JSON.
_DEEPLOY_UPGRADE_SOURCED="" source "$ROOT/lib/upgrade.sh"
curl() { printf '[{"tag_name": "v4.0.1-jito", "name": "x"},{"tag_name":"v4.0.0-jito"},{"tag_name":"v3.1.14-jito"}]'; }
check "7f: parses tag_name list from release JSON" "$(_upgrade_fetch_tags jito-foundation/jito-solana | tr '\n' ' ')" "v4.0.1-jito v4.0.0-jito v3.1.14-jito "
curl() { printf 'Not Found'; }                       # GitHub error body, no JSON
OUT7F=$( set -Eeuo pipefail; _upgrade_fetch_tags x/y ); RC7F=$?
check "7f: malformed body -> clean empty, rc0 under -Eeuo" "${RC7F}/${OUT7F}" "0/"
curl() { printf ''; }                                # dead network / empty reply
OUT7F2=$( set -Eeuo pipefail; _upgrade_fetch_tags x/y ); RC7F2=$?
check "7f: empty reply -> clean empty, rc0"                "${RC7F2}/${OUT7F2}" "0/"
# and the tag chooser still defaults to CURRENT when the lists are empty (a box on the pin).
# The sections above replaced ask and then unset it, which took common.sh's own with it: the
# chooser got "command not found", and a REPLY left from the first section stood in for the
# answer. Put the real ask back, and give REPLY a value that is no tag.
eval "$(sed -n '/^ask() {/,/^}/p' "$ROOT/lib/common.sh")"
REPLY=stale
state_set jito_tag v4.5.1-jito
upgrade_check_releases >/dev/null 2>&1
check "7f: empty tag lists -> chooser defaults to current" "$UPGRADE_TAG" "v4.5.1-jito"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
