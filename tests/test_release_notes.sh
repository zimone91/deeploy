#!/usr/bin/env bash
# The "Compose the release notes" step, extracted from release.yml and RUN.
#
# A release page has to state how much of what it ships has never been on
# hardware, and that figure has to be computed. Asserting that the workflow
# MENTIONS the helper would be a check on text; this runs the step's own script
# against a stubbed helper and watches what it does with each exit code.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
WF="$ROOT/.github/workflows/release.yml"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }

for t in jq sha256sum; do
    command -v "$t" >/dev/null 2>&1 || {
        printf '  FAIL this suite needs %s and there is none — refusing to skip it\n' "$t"
        printf 'RESULT: %d passed, %d failed\n' "$PASS" "$((FAIL+1))"; exit 1; }
done
[[ -f "$WF" ]] || { printf '  FAIL %s is missing\n' "$WF"
    printf 'RESULT: %d passed, %d failed\n' "$PASS" "$((FAIL+1))"; exit 1; }

# --- extract the step's script ------------------------------------------------
# Bounded at the NEXT step, not at a fixed number of lines: a window that reads
# forward from a match and stops counting is the defect CONTRIBUTING names.
# The step's name and its "run: |" are looked for only before the script begins: a
# line of the script that held "run: |", such as 'sh ./get-deeploy.sh  # run: |',
# was taken for one and left out of the page (Astra RC2-DOCS-3, 15).
extract_step() {                                  # <step name> -> its run: script
    awk -v want="- name: $1" '
        inrun {
            if ($0 !~ /^ *$/ && $0 !~ /^          /) exit
            sub(/^          /, ""); print; next
        }
        !instep && index($0, want) { instep=1; next }
        instep && /^      - name: / { exit }
        instep && /run: \|/ { inrun=1; next }' "$WF"
}
extract_step "Compose the release notes" > "$WORK/step.sh"

echo "== the extraction took the step, and only the step =="
check "the step's script was found"      "$([[ -s "$WORK/step.sh" ]] && echo yes || echo no)" "yes"
check "  and it is the notes step"       "$(grep -q 'RELEASE_NOTES.md' "$WORK/step.sh" && echo yes || echo no)" "yes"
# Control: the window stopped at the next step rather than running on.
check "  and it stopped before the next step" "$(grep -c 'Create the DRAFT' "$WORK/step.sh")" "0"

# --- a sandbox the step can run in --------------------------------------------
LEDE='DeePloy 0.1.0-rcX
A lede long enough to pass the length floor the step enforces on tag messages.'
mkbox() {                                         # <drift-exit> -> sandbox dir
    # Two statements on purpose: in `local a=$1 b=$a` the expansion of $a runs
    # before a is assigned, so under set -u this function died with "rc: unbound
    # variable" and returned nothing, and without set -u it would have built
    # every sandbox at the same path.
    local rc=$1
    local d="$WORK/box$rc"
    rm -rf "$d"; mkdir -p "$d/bin"
    cp "$WORK/step.sh" "$d/step.sh"
    printf 'boot script\n' > "$d/get-deeploy.sh"
    cat > "$d/hardware-drift.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/drift.argv"
[ "$rc" -eq 0 ] || exit $rc
printf 'DRIFTLINE for %s — 15 files changed, 1233 insertions(+), 144 deletions(-).\n' "\$1"
EOF
    chmod +x "$d/hardware-drift.sh"
    cat > "$d/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *--jq*)      printf '%s\n' '$LEDE' ;;
  *git/ref/tags/*) printf '{"object":{"type":"tag","sha":"deadbeefcafe"}}\n' ;;
  *)           printf '{}\n' ;;
esac
EOF
    chmod +x "$d/bin/gh"
    echo "$d"
}
run_step() {                                      # <sandbox> -> exit code, output in $OUT
    OUT=$(cd "$1" && PATH="$1/bin:$PATH" TAG=v9.9.9-rcX GITHUB_REPOSITORY=o/r \
          bash -e ./step.sh 2>&1); return $?
}

echo "== the helper is called for the tag being built =="
D=$(mkbox 0); run_step "$D"; RC=$?
check "the step succeeds when the helper does"  "$RC" "0"
check "  and it called the helper once"         "$(wc -l < "$D/drift.argv" | tr -d ' ')" "1"
check "  with the tag under build"              "$(cat "$D/drift.argv")" "v9.9.9-rcX"
check "  and the figure reached the notes"      "$(grep -c 'DRIFTLINE for v9.9.9-rcX' "$D/RELEASE_NOTES.md")" "1"
# Position: its own paragraph directly under the lede, not buried in the body.
check "  as its own paragraph under the lede" \
      "$(awk '/^DRIFTLINE/{print NR; exit}' "$D/RELEASE_NOTES.md")" "4"
check "  with a blank line after it" \
      "$(awk 'NR==5 && $0==""{print "blank"}' "$D/RELEASE_NOTES.md")" "blank"

echo "== what the page says the files are =="
# The page as composed, one paragraph a line: what the manifest lists.
para() { awk 'BEGIN { RS = ""; ORS = "\n" } { gsub(/\n/, " "); print }' "$D/RELEASE_NOTES.md"; }
# shellcheck disable=SC2016  # the backticks are the page's markdown
check "the workflow builds both files, and SHA256SUMS lists the tarball alone" \
      "$(para | grep -cxF 'Two: `deeploy-v9.9.9-rcX.tar.gz` and `SHA256SUMS`. The release workflow builds both, and `SHA256SUMS` lists the tarball alone.')" "1"
check "  and the manifest is not said to cover both"  "$(para | grep -c 'what the manifest covers')" "0"
# shellcheck disable=SC2016  # the backticks are the page's markdown
check "Install: the checkout goes to root as root or with sudo; if not, the two commands" \
      "$(para | grep -cF 'This downloads the release, verifies it against `SHA256SUMS` and stops. It hands the checkout to root when it runs as root or can call sudo; if that does not work, it prints the two commands that do it. **It does not deploy anything.**')" "1"
check "  and not that it always does"                  "$(para | grep -c 'hands the checkout to root and stops')" "0"
check "the bootstrap's own header says the same"       "$(grep -c 'SHA256SUMS, hands the checkout to root, and stops' "$ROOT/get-deeploy.sh")|$(tr '\n' ' ' <"$ROOT/get-deeploy.sh" | grep -cF 'It hands the checkout to root when it runs as root or # can call sudo; if that does not work, it prints the two commands that do it.')" "0|1"

echo "== the bootstrap's digest: what it covers, and how the checked bytes are run =="
# The digest covers what follows the first line; the first line pins the version and is read. The one-liner
# fetches the script again, so the checked bytes are the saved copy's, and sh <file> runs them. The run is a block
# of its own, after the digest and a line that says to run only if both match: a block pasted whole must not run the
# script before anyone has compared them (Astra RC2-DOCS-1, 38).
lines_of() { grep -n -x -F -e "$2" "$1" | cut -d: -f1 | tr '\n' ' ' | sed 's/ $//'; }   # <file> <exact line> -> its numbers
# <file> <curl> <head> <tail> <lines between the check and the run, in order> <the run> <the line before it> <after it>
ran_apart() {
    local f=$1 c h t s x n prev
    c=$(lines_of "$f" "$2"); h=$(lines_of "$f" "$3"); t=$(lines_of "$f" "$4"); s=$(lines_of "$f" "$6")
    for x in "$c" "$h" "$t" "$s"; do [[ "$x" =~ ^[0-9]+$ ]] || { echo "a line is not there once: [$c] [$h] [$t] [$s]"; return; }; done
    (( h == c + 1 && t == h + 1 )) || { echo "the check is not three lines in a row"; return; }
    prev=$t
    while IFS= read -r x; do
        n=$(lines_of "$f" "$x")
        if ! [[ "$n" =~ ^[0-9]+$ ]] || (( n <= prev || n >= s )); then
            echo "[$x] is not there once, between the check and the run"; return
        fi
        prev=$n
    done <<<"$5"
    [[ "$(sed -n "$((s - 1))p" "$f")|$(sed -n "$((s + 1))p" "$f")" == "$7|$8" ]] || { echo "the run is not a block of its own"; return; }
    echo "the check, then the run alone"
}
# shellcheck disable=SC2016  # the backticks are the page's markdown
check "save, read the first line, compare the rest; the run alone, after the digest, only if both match" \
      "$(ran_apart "$D/RELEASE_NOTES.md" 'curl -sSfL https://zim.one/deeploy/v9.9.9-rcX -o get-deeploy.sh' \
            "head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v9.9.9-rcX'" \
            'tail -n +2 get-deeploy.sh | sha256sum   # or, without coreutils: ... | shasum -a 256' \
            "$(printf 'boot script\n' | sha256sum | cut -d' ' -f1)"$'\n''If the first line and the digest match, run the copy you checked:' \
            'sh get-deeploy.sh' '```sh' '```')" "the check, then the run alone"
check "  and no run in the block of the check" \
      "$(grep -A1 -x -F 'tail -n +2 get-deeploy.sh | sha256sum   # or, without coreutils: ... | shasum -a 256' "$D/RELEASE_NOTES.md" | grep -c -x -F 'sh get-deeploy.sh')" "0"
# shellcheck disable=SC2016  # the backticks are the page's markdown
check "  the first line is read, the digest does not cover it" \
      "$(para | grep -cF 'The first line is the one the endpoint prepends to pin the version, and the digest does not cover it: read it. Everything after it is `get-deeploy.sh` from this tag, byte for byte. The one-liner under Install fetches the script again, so the bytes you checked are the ones in the saved copy, and `sh get-deeploy.sh` runs those.')" "1"
check "  and the digest is that of the bootstrap"     "$(grep -c -x "$(printf 'boot script\n' | sha256sum | cut -d' ' -f1)" "$D/RELEASE_NOTES.md")" "1"
check "  no check of a second download"               "$(grep -c 'deeploy/v9.9.9-rcX | tail -n +2' "$D/RELEASE_NOTES.md")|$(para | grep -c 'the one-liner and the file you read are the same file')" "0|0"

# The bootstrap's own header shows the same check, with the version it pins.
# shellcheck disable=SC2016  # the literal ${DEEPLOY_VERSION:-...} IS what is matched in lib/common.sh
V=$(sed -n 's/^DEEPLOY_VERSION="\${DEEPLOY_VERSION:-\([^}]*\)}"$/\1/p' "$ROOT/lib/common.sh")
check "the bootstrap's own header: save, read the first line, compare the rest; the run alone, only if both match" \
      "$(ran_apart "$ROOT/get-deeploy.sh" "#   curl -sSfL https://zim.one/deeploy/v$V -o get-deeploy.sh" \
            "#   head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v$V'" \
            '#   tail -n +2 get-deeploy.sh | sha256sum   # must print the digest in the release notes' \
            '# If both match, run the copy you checked:' '#   sh get-deeploy.sh' '#' '#')" "the check, then the run alone"
check "  and no run in the lines of the check" \
      "$(grep -A1 -x -F '#   tail -n +2 get-deeploy.sh | sha256sum   # must print the digest in the release notes' "$ROOT/get-deeploy.sh" | grep -c -x -F '#   sh get-deeploy.sh')" "0"
# The two checks above look at one line after the tail line, for the exact run line: another line there, such as
# 'sh ./get-deeploy.sh', with the run still in a block of its own, passed them, and a block pasted whole would run
# the script (Astra RC2-DOCS-2, 15). So the whole block of the check, from the fence before the curl line to the one
# after it (in the header, from the '#' line before it to the one after), is these three lines and nothing else.
# The fences stand on the line before the curl line and on the third line after it, exactly: an empty line after the
# tail line moved the closing fence down, and $(...) dropped that line from the block (Astra RC2-DOCS-3, 15).
# On the page the fence before the curl line has to open a block, too: a '```sh' and a run line put above it opened
# one there, that fence became a line of it, and Markdown showed five lines, the run first (Astra RC2-DOCS-4, 15).
# So the fences above it are counted, from the first line of the page, and an odd count refuses the block.
# <file> <the line that opens the block> <the line that closes it> <curl> <head> <tail> [<a Markdown fence's mark>]
only_check() {
    local b
    b=$(O=$2 Z=$3 C=$4 M=${7:-} awk '{ l[NR] = $0 } $0 == ENVIRON["C"] { n++; at = NR }
        END { if (n != 1) { print "the curl line is there " n + 0 " times"; exit }
              s = at - 1; while (s > 0 && l[s] != ENVIRON["O"]) s--
              e = at + 1; while (e <= NR && l[e] != ENVIRON["Z"]) e++
              if (s < 1 || e > NR) { print "no fence around it"; exit }
              if (s != at - 1 || e != at + 3) { print "the fences stand on lines " s " and " e ", not " at - 1 " and " at + 3; exit }
              if (ENVIRON["M"] != "") {
                  k = 0
                  for (i = 1; i <= at - 2; i++) { x = l[i]; sub(/^ ? ? ?/, "", x); if (index(x, ENVIRON["M"]) == 1) k++ }
                  if (k % 2) { print "a block is open already at line " at - 1 ": " k " fences above it"; exit }
              }
              for (i = s + 1; i < e; i++) print l[i] }' "$1")
    if [[ "$b" == "$4"$'\n'"$5"$'\n'"$6" ]]; then echo "curl, head, tail"; else echo "${b//$'\n'/ | }"; fi
}
# shellcheck disable=SC2016  # the backticks are the page's markdown
check "The Markdown block containing curl starts immediately before it and contains only curl, head and tail piped to sha256sum. The bootstrap header shows the same three commands." \
      "$(only_check "$D/RELEASE_NOTES.md" '```sh' '```' 'curl -sSfL https://zim.one/deeploy/v9.9.9-rcX -o get-deeploy.sh' \
            "head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v9.9.9-rcX'" \
            'tail -n +2 get-deeploy.sh | sha256sum   # or, without coreutils: ... | shasum -a 256' '```')|$(only_check "$ROOT/get-deeploy.sh" '#' '#' \
            "#   curl -sSfL https://zim.one/deeploy/v$V -o get-deeploy.sh" \
            "#   head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v$V'" \
            '#   tail -n +2 get-deeploy.sh | sha256sum   # must print the digest in the release notes')" "curl, head, tail|curl, head, tail"
check "  the first line is read, the digest does not cover it, the saved copy is run" \
      "$(sed -n 's/^# \{0,1\}//p' "$ROOT/get-deeploy.sh" | tr '\n' ' ' | grep -cF 'The first line is the one the endpoint prepends to pin the version, and the digest does not cover it: read it. The one-liners above fetch the script again, so the bytes you checked are the ones in the saved copy, and sh get-deeploy.sh runs those.')" "1"
check "  and no check of a second download in it"     "$(grep -c 'deeploy/v[^ ]* | tail -n +2' "$ROOT/get-deeploy.sh")" "0"
check "  control: the version read is the one the bootstrap pins" "$(grep -c "^TAG=\"\${DEEPLOY_INSTALL_TAG:-v$V}\"\$" "$ROOT/get-deeploy.sh")" "1"

echo "== neither refusal is swallowed =="
# exit 1 (anchor gone) and exit 2 (could not measure) are different answers, and
# CONTRIBUTING keeps them apart — but for a release they mean the same thing:
# no figure, no notes. The step must not treat either as a reason to continue.
for rc in 1 2; do
    D=$(mkbox "$rc"); run_step "$D"; RC=$?
    check "helper exit ${rc} -> the step fails"  "$([[ "$RC" -ne 0 ]] && echo fails || echo continued)" "fails"
    check "  and names the exit code"            "$(grep -c "exited ${rc}" <<<"$OUT")" "1"
    check "  and writes no notes to publish"     "$(grep -c 'DRIFTLINE' "$D/RELEASE_NOTES.md" 2>/dev/null || echo 0)" "0"
done

echo "== the dead Known issue block is gone =="
# It tested for deeploy.sh at mode 100644. tests/test_modes.sh asserts 100755 and
# the gate runs before this step, so the condition could never be true again: a
# guard that cannot fire reads as protection that is not there.
check "release.yml no longer branches on the 100644 mode" \
      "$(grep -c '100644' "$WF")" "0"
check "  and carries no Known-issue heredoc"    "$(grep -c "<<'KNOWN'" "$WF")" "0"
# Control: this search can find such a block — plant one and see it counted.
cp "$WF" "$WORK/planted.yml"
printf "          if [ \"\$(git ls-files -s deeploy.sh | cut -d' ' -f1)\" = \"100644\" ]; then\n" >> "$WORK/planted.yml"
check "  control: the search finds a planted one" "$(grep -c '100644' "$WORK/planted.yml")" "1"
# And the mode it used to test for is not the mode the tree has.
check "  deeploy.sh is 100755 in the index"     "$(cd "$ROOT" && git ls-files -s deeploy.sh | cut -d' ' -f1)" "100755"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
