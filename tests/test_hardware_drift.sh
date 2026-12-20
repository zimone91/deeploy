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
OUT=$(cd "$ROOT" && "$DRIFT" 2>&1); RC=$?
check "it measures this tree"              "$RC" "0"
check "  and says 'files changed'"         "$(grep -c 'files changed' <<<"$OUT")" "1"

# Derived: recompute the same statistic here and require the line to carry it.
# Without this the case above passes on a script that prints a fixed sentence.
# shellcheck disable=SC2016  # the literal ${HW_ANCHOR:-...} IS the thing being
# matched in the source file; expanding it here would search for its value.
ANCHOR=$(cd "$ROOT" && sed -n 's/^HW_ANCHOR="\${HW_ANCHOR:-\([0-9a-f]*\)}"$/\1/p' hardware-drift.sh)
check "the anchor is readable from one place" "$(printf '%s' "$ANCHOR" | grep -cE '^[0-9a-f]{7,40}$')" "1"
WANT=$(cd "$ROOT" && git diff --shortstat "$ANCHOR" HEAD -- deeploy.sh lib/ share/ | sed 's/^ *//')
check "  and the printed numbers are that measurement" "$(grep -c -- "$WANT" <<<"$OUT")" "1"
# Control on the control: the recomputation is not vacuous.
check "  control: the recomputation found something" "$(grep -c 'files changed' <<<"$WANT")" "1"

# The reader has to see WHAT the drift is measured from, or the number is a
# number about nothing.
SUBJ=$(cd "$ROOT" && git log -1 --format=%s "$ANCHOR")
DATE=$(cd "$ROOT" && git log -1 --format=%ad --date=short "$ANCHOR")
check "it names the anchor's subject"      "$(grep -cF "$SUBJ" <<<"$OUT")" "1"
check "it names the anchor's date"         "$(grep -cF "$DATE" <<<"$OUT")" "1"
# What the figure is, and no word on which way it errs: some of it has run on hardware since, and code that did not run
# at the anchor and is unchanged is not in it at all. The line is true on its own, leaning on no text around it, and the
# anchor's install skipped phase 7: from scratch, not "full".
SHORT=$(cd "$ROOT" && git rev-parse --short "$ANCHOR")
check "it says what the figure is: the net change in deeploy.sh, lib/ and share/ since the last install from scratch" \
      "$(grep -cF "Net changes in deeploy.sh, lib/ and share/ since $SHORT (\"$SUBJ\", $DATE), the last install of jito-solana from scratch on hardware: $WANT." <<<"$OUT")" "1"
check "  that some of it has run on hardware since, and what is not counted" \
      "$(grep -cF 'Some of them have run on hardware since. Code that did not run in that install and has not changed since is not counted.' <<<"$OUT")" "1"
check "  and not that it can only overstate, not a full install, no lead to other text" \
      "$(grep -c 'overstate' <<<"$OUT")|$(grep -c 'full install' <<<"$OUT")|$(grep -c 'release text' <<<"$OUT")" "0|0|0"

echo "== share/ is in the figure: the guard and the other scripts there run on the box =="
# A history of its own, so the answer does not depend on which commit the suite runs at.
FX="$WORK/fx"; mkdir -p "$FX/lib" "$FX/share"
( cd "$FX" && git init -q && git config user.email t@example.invalid && git config user.name t \
    && printf 'a\n' >deeploy.sh && printf 'b\n' >lib/l.sh && printf 'c\n' >share/s.sh && git add -A && git commit -qm anchor \
    && printf 'c\nd\n' >share/s.sh && git commit -qam share-only ) >/dev/null 2>&1
check "control: the fixture is the anchor and one commit on it" "$(git -C "$FX" rev-list --count HEAD 2>/dev/null)" "2"
FA=$(git -C "$FX" rev-parse --short HEAD~1 2>/dev/null)
FXOUT=$(cd "$FX" && HW_ANCHOR="$FA" "$DRIFT" 2>&1); FRC=$?
check "a change in share/ alone is counted" \
      "$FRC|$(grep -c 'Net changes in deeploy.sh, lib/ and share/ since .*: 1 file changed, 1 insertion(+)\. ' <<<"$FXOUT")" "0|1"
( cd "$FX" && printf 'e\n' >other.txt && git add other.txt && git commit -qm outside ) >/dev/null 2>&1
FXOUT=$(cd "$FX" && HW_ANCHOR="$FA" "$DRIFT" 2>&1)
check "  control: a change outside the three paths is not" "$(grep -c ': 1 file changed, 1 insertion(+)\. ' <<<"$FXOUT")" "1"

echo "== a ref can be asked for explicitly =="
# The anchor's own commit, so the answer is known: no drift. A commit older than
# the anchor is no fixture: git answers it with the two sides of the diff swapped.
TAGOUT=$(cd "$ROOT" && "$DRIFT" 7b5d812 2>&1); TRC=$?
check "a commit is accepted"               "$TRC" "0"
check "  control: that commit is the anchor" "$(cd "$ROOT" && git rev-parse '7b5d812^{commit}')" \
                                           "$(cd "$ROOT" && git rev-parse "${ANCHOR}^{commit}")"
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
