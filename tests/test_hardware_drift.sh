#!/usr/bin/env bash
# hardware-drift.sh — the line the release notes carry instead of a sentence
# somebody typed. Two things have to hold: the number is DERIVED, and the two
# ways it can fail to answer are told apart.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
DRIFT="$ROOT/hardware-drift.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }

command -v git >/dev/null 2>&1 || {
    printf '  FAIL this suite needs git and there is none — refusing to skip it\n'
    printf 'RESULT: %d passed, %d failed\n' "$PASS" "$((FAIL+1))"; exit 1; }
[[ -x "$DRIFT" ]] || {
    printf '  FAIL hardware-drift.sh is missing or not executable\n'
    printf 'RESULT: %d passed, %d failed\n' "$PASS" "$((FAIL+1))"; exit 1; }
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || {
    printf '  ok   not a git work tree here — the measured cases cannot run\n'
    printf '  FAIL and this suite will not pretend they passed\n'
    printf 'RESULT: %d passed, %d failed\n' "$((PASS+1))" "$((FAIL+1))"; exit 1; }

echo "== the line it prints is derived, not typed =="
# Measured from the anchor before this one. When only documents changed after the
# anchor, the line says "no changes": right, and no proof that it is derived.
OLD=7b5d812
OUT=$(cd "$ROOT" && HW_ANCHOR=$OLD "$DRIFT" 2>&1); RC=$?
check "it measures this tree"              "$RC" "0"
check "  and says 'files changed'"         "$(grep -c 'files changed' <<<"$OUT")" "1"

# Derived: recompute the same statistic here and require the line to carry it.
# Without this the case above passes on a script that prints a fixed sentence.
WANT=$(cd "$ROOT" && git diff --shortstat "$OLD" HEAD -- deeploy.sh lib/ | sed 's/^ *//')
check "  and the printed numbers are that measurement" "$(grep -c -- "$WANT" <<<"$OUT")" "1"
# Control on the control: the recomputation is not vacuous.
check "  control: the recomputation found something" "$(grep -c 'files changed' <<<"$WANT")" "1"

# The reader has to see WHAT the drift is measured from, or the number is a
# number about nothing.
names() { # <commit> <line>: its subject and its date are in the line
    check "it names the subject of $1" "$(grep -cF "$(cd "$ROOT" && git log -1 --format=%s "$1")" <<<"$2")" "1"
    check "it names the date of $1" "$(grep -cF "$(cd "$ROOT" && git log -1 --format=%ad --date=short "$1")" <<<"$2")" "1"
}
names "$OLD" "$OUT"

echo "== and from the anchor of this tree =="
# shellcheck disable=SC2016  # the literal ${HW_ANCHOR:-...} IS the thing being
# matched in the source file; expanding it here would search for its value.
ANCHOR=$(cd "$ROOT" && sed -n 's/^HW_ANCHOR="\${HW_ANCHOR:-\([0-9a-f]*\)}"$/\1/p' hardware-drift.sh)
check "the anchor is readable from one place" "$(printf '%s' "$ANCHOR" | grep -cE '^[0-9a-f]{7,40}$')" "1"
check "  it comes after the one before it" "$(cd "$ROOT" && git rev-list --count "$ANCHOR..$OLD")|$(cd "$ROOT" && [[ "$(git rev-list --count "$OLD..$ANCHOR")" -gt 0 ]] && echo later)" "0|later"
NOW=$(cd "$ROOT" && "$DRIFT" 2>&1); NRC=$?
check "it measures this tree from it"      "$NRC" "0"
names "$ANCHOR" "$NOW"
WANT=$(cd "$ROOT" && git diff --shortstat "$ANCHOR" HEAD -- deeploy.sh lib/ | sed 's/^ *//')
check "  and says what git says, or that nothing changed" "$(grep -cF -- "): ${WANT:-no changes}. The last commit" <<<"$NOW")" "1"
# The page of a release carries that line, and the README says where the anchor ran.
check "the README names the anchor"        "$(grep -qF "$ANCHOR" "$ROOT/README.md" && echo named)" "named"

echo "== a ref can be asked for explicitly =="
# The commit it measures from, so the answer is known: no drift. A commit older than
# that is no fixture: git answers it with the two sides of the diff swapped.
TAGOUT=$(cd "$ROOT" && HW_ANCHOR=$OLD "$DRIFT" "$OLD" 2>&1); TRC=$?
check "a commit is accepted"               "$TRC" "0"
check "  control: it measured from that commit" "$(sed -n 's/^Changes in the deployment path since \([0-9a-f]*\) .*/\1/p' <<<"$TAGOUT")" \
                                           "$(cd "$ROOT" && git rev-parse --short "$OLD")"
check "  and answers about THAT ref"       "$(grep -c 'no changes' <<<"$TAGOUT")" "1"
check "  which differs from HEAD's answer" "$(grep -c 'no changes' <<<"$OUT")" "0"
BADREF=$(cd "$ROOT" && "$DRIFT" no-such-ref 2>&1); check "an unresolvable ref -> cannot measure" "$?" "2"
check "  and says which ref"               "$(grep -c 'no-such-ref' <<<"$BADREF")" "1"

echo "== the two failures are NOT the same failure =="
# CONTRIBUTING rule 3. A depth-1 checkout cannot reach the anchor, and asking
# whether the anchor exists answers the same "no" a rewritten history would.
# CI checks out depth 1 by default, so this is the ORDINARY case on a runner.
GONE=$(cd "$ROOT" && HW_ANCHOR=deadbee "$DRIFT" 2>&1); GRC=$?
check "an anchor this history lacks -> failure" "$GRC" "1"
check "  and it says so"                   "$(grep -c 'not in this history' <<<"$GONE")" "1"
check "  and does NOT blame the clone"     "$(grep -c 'shallow' <<<"$GONE")" "0"

git clone --quiet --depth 1 "file://$ROOT" "$WORK/shallow" 2>/dev/null
check "control: the shallow fixture really is shallow" \
      "$(git -C "$WORK/shallow" rev-parse --is-shallow-repository 2>/dev/null)" "true"
cp "$DRIFT" "$WORK/shallow/hardware-drift.sh"
SHAL=$(cd "$WORK/shallow" && ./hardware-drift.sh 2>&1); SRC=$?
check "a shallow clone -> cannot measure"  "$SRC" "2"
check "  and names the cause"              "$(grep -c 'shallow clone' <<<"$SHAL")" "1"
check "  and names the cure"               "$(grep -c 'fetch-depth: 0' <<<"$SHAL")" "1"
check "  and refuses to call it missing"   "$(grep -c 'not in this history' <<<"$SHAL")" "0"
check "the two exit codes differ"          "$([[ "$GRC" != "$SRC" ]] && echo differs || echo same)" "differs"

echo "== and CI must not be the shallow case =="
# Measured, not assumed: every checkout that later needs the history has to ask
# for it. This is the assertion that would have caught the green-here-red-there.
for wf in .github/workflows/ci.yml .github/workflows/release.yml; do
    n=$(grep -c 'actions/checkout' "$ROOT/$wf")
    d=$(grep -c 'fetch-depth: 0' "$ROOT/$wf")
    check "$(basename "$wf"): every checkout asks for the full history" "$d" "$n"
done

echo "== and the lint list is derived, not typed =="
# hardware-drift.sh was invisible to CI on the day it was added: the lint step
# named deeploy.sh, get-deeploy.sh, run_tests.sh, lib/*.sh and tests/*.sh, and a
# new file at the top level matched none of them. A hand-maintained list of what
# to check is the same defect as a hand-maintained count of what was checked.
for wf in .github/workflows/ci.yml .github/workflows/release.yml; do
    # The step's NAME also contains "shellcheck -x", and matching it instead of
    # the command would assert about a label. Take the line that runs something.
    for what in 'shellcheck -x' 'bash -n'; do
        # The step's NAME also contains the command, and matching it instead of
        # the command would assert about a label. Take a line that runs something.
        line=$(grep -h -- "$what" "$ROOT/$wf" | grep -v '^ *#' | grep -v 'name:' | head -1)
        check "$(basename "$wf"): the '$what' step was found" \
              "$([[ -n "$line" ]] && echo found || echo missing)" "found"
        check "  and it enumerates from git, not by hand" \
              "$(grep -c 'git ls-files' <<<"$line")" "1"
    done
done

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
