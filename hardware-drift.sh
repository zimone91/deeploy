#!/usr/bin/env bash
# How far the deployment path has drifted from the last tree that ran on metal.
#
# Prints one line, computed. It exists because a release page that says what
# changed is written by a person and a person can be wrong about it: the rc7
# notes ended "Deployment logic, the gates around destructive steps and the key
# model are unchanged" one paragraph after listing three new gates, two of them
# around the disk wipe. A number derived from the history cannot make that
# mistake, whatever the prose above it says.
#
# Usage: hardware-drift.sh [<ref>]     (default HEAD)
# Exit:  0 = measured   1 = the anchor is not in this history   2 = cannot measure
set -uo pipefail

# ---------------------------------------------------------------------------
# THE ANCHOR. One place, one line of provenance, and it is not a guess.
#
# 7b5d812 — "verify, constants: Alpenglow is active, so say so, not "until
# then"", 2026-10-22. An archive of this commit installed a second mainnet box
# from scratch on 2026-10-23, after Alpenglow became active (epoch 1064,
# 2026-10-21): phases 0-8 (7 skipped: DoubleZero was not enabled) with the
# reboot between 7 and 8, to catchup 0 on the throwaway identity, and verify
# with the vote account's BLS key and VAT balance read from the chain. The box
# has a bnxt_en NIC and did not vote then.
#
# Those runs did not include dz-connect, export, import, upgrade in any mode,
# the printed key swap, or anything that reads the staked key: it was not on
# the box then. On 2026-10-24 and 2026-10-25 phases 1, 2 and 6 were run on it again
# at 50e96cf and d0bd90f, then a reboot and phase 8; those two commits are in
# the figure, so it overstates by them.
#
# The anchor before it was 1729f1e ("version: 0.1.0-rc9", 2026-10-05): its
# release tarball ran on one mainnet box with an mlx5 NIC, install to catchup 0
# on the throwaway identity, verify, and an upgrade with a private overlay.
# Before that, 676be33 (2026-06-15, the last commit before the F series) was a
# lower bound: the June hardware round closed at a HEAD the rewritten public
# history no longer carries.
#
# When a later tree runs on the box, this is the one line to edit.
# ---------------------------------------------------------------------------
HW_ANCHOR="${HW_ANCHOR:-7b5d812}"

die() { printf 'hardware-drift: %s\n' "$*" >&2; exit "${2:-1}"; }

command -v git >/dev/null 2>&1 || die "git is not installed — cannot measure" 2
git rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository — cannot measure" 2

# A shallow clone is the answer that looks like the other one: the anchor is not
# reachable, and asking whether it EXISTS returns the same no as a history that
# really lost it. CI checks out with depth 1 by default, so this is the ordinary
# case on a runner, and it must not be reported as a rewritten history.
if [[ "$(git rev-parse --is-shallow-repository 2>/dev/null)" == "true" ]]; then
    die "shallow clone — the anchor cannot be reached from a depth-limited checkout. Use fetch-depth: 0. NOT MEASURED, and not a claim that the anchor is gone" 2
fi

git cat-file -e "${HW_ANCHOR}^{commit}" 2>/dev/null \
    || die "anchor ${HW_ANCHOR} is not in this history — it was rewritten, or the anchor is wrong. The history is complete here, so this is a real failure" 1

ref="${1:-HEAD}"
git rev-parse --verify --quiet "${ref}^{commit}" >/dev/null || die "cannot resolve ref '${ref}'" 2

subject=$(git log -1 --format=%s "$HW_ANCHOR")
date=$(git log -1 --format=%ad --date=short "$HW_ANCHOR")
short=$(git rev-parse --short "$HW_ANCHOR")
# share/ too: the guard, the housekeeping and the IRQ pinning in it run on the
# box as root, as deeploy.sh and lib/ do.
stat=$(git diff --shortstat "$HW_ANCHOR" "$ref" -- deeploy.sh lib/ share/)
[[ -n "$stat" ]] || stat="no changes"

# The figure is the net change of two trees, the anchor's and this one, in
# deeploy.sh, lib/ and share/. Some of what it counts has run on hardware since
# the anchor (a later tree can run on a box before anyone edits the anchor, and
# this line goes onto every release page); code that did not run at the anchor
# and has not changed since is not in it. The line says so, and it names the
# anchor's install as it was: from scratch, phase 7 skipped (above), not full.
# It has to be true on its own, without the text around it on the page.
printf 'Net changes in deeploy.sh, lib/ and share/ since %s ("%s", %s), the last install of jito-solana from scratch on hardware: %s. Some of them have run on hardware since. Code that did not run in that install and has not changed since is not counted.\n' \
    "$short" "$subject" "$date" "$(printf '%s' "$stat" | sed 's/^ *//')"
