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
# aeef5a8 — "base: the ssh step ends an sshd that systemd has lost", 2026-12-30,
# the code of 0.1.3 with the ssh step mended. An archive of this commit installed
# a test server from scratch on that day, on kernel 6.8.0-155-generic: phases 0-8
# (7 skipped: DoubleZero was not enabled) with the reboot between 7 and 8, to
# catchup 0 on the throwaway identity, and verify with no FAIL. Before that the
# ssh step of phase 1 ran 80 times on the server's image. The node had no stake.
# Its network is a bond of two ports driven by ice.
#
# Those runs did not include XDP (validator.sh carries --no-xdp there, and no
# CPU is isolated), DoubleZero, a connection to a BAM node (the client picks
# none while the identity is not on the leader schedule), an upgrade to another
# tag, dz-connect, export, import, or the printed key swap.
#
# The anchor before it was fe84eaa ("docs: the v4.5.2-jito pin, and what SFDP's
# metrics check reads", 2026-12-24), from which lib/base.sh alone differs. An
# archive of it installed the same server from scratch on 2026-12-29, phases 0-8
# to catchup 0. Then install again, which changed nothing, phase 6 over a
# validator.sh that named a regional BAM host, and two restarts of the client. On
# 2026-12-30 it installed the server once more: phase 1 stopped at the ssh step,
# no new login was answered until a reboot, and install --resume went on to
# catchup 0. That node then voted with a staked identity for 84 minutes, with no
# leader slot of its own in that time.
#
# The anchor before it was 7b5d812 ("verify, constants: Alpenglow is active, so
# say so, not "until then"", 2026-10-22). An archive of it installed a second
# mainnet box from scratch on 2026-10-23, after Alpenglow became active (epoch
# 1064, 2026-10-21): phases 0-8 (7 skipped: DoubleZero was not enabled) with the
# reboot between 7 and 8, to catchup 0 on the throwaway identity, and verify
# with the vote account's BLS key and VAT balance read from the chain. The box
# has a bnxt_en NIC and did not vote then. dz-connect, export, import, upgrade in
# any mode, the printed key swap and anything that reads the staked key did not
# run there: the key was not on the box. On 2026-10-24 and 2026-10-25 phases 1, 2
# and 6 were run on it again at 50e96cf and d0bd90f, then a reboot and phase 8.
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
HW_ANCHOR="${HW_ANCHOR:-aeef5a8}"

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
stat=$(git diff --shortstat "$HW_ANCHOR" "$ref" -- deeploy.sh lib/)
[[ -n "$stat" ]] || stat="no changes"

# The line says "no earlier than", not "the last commit run on hardware": a
# later tree can run on the box before anyone edits the anchor, and this line
# goes onto every release page. Worded so, it stays true, and the figure can
# only overstate. It counts changes since the anchor; what did not run on
# metal even at the anchor is listed above, not counted here.
printf 'Changes in the deployment path since %s ("%s", %s): %s. The last commit run on hardware is no earlier than %s, so these figures can only overstate what has not run on hardware.\n' \
    "$short" "$subject" "$date" "$(printf '%s' "$stat" | sed 's/^ *//')" "$short"
