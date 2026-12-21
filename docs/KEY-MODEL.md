## ⚠️ Read this first — the staked-key model

DeePloy never **generates, copies, moves, or transmits** your real staked
validator key, and never places it on the box for you. The node syncs on a
throwaway identity and you swap the staked key in manually (step 2). Where the
key lives is your choice, made once at install (`STAKED_KEY_MODE`):

- **`file`** (the default): you place the keypair on the box. DeePloy reads it
  read-only, in exactly these places, and never writes, copies, or sends it:
  - phase 5 (keys): it checks whether the file exists, and if it does, derives
    the **public** key, which must not be the sync identity. If you hand it a
    DoubleZero ID to copy, it derives the staked public key again first: a
    DoubleZero ID must never be the staked key.
  - `dz-connect`: it checks that the file exists, derives the public key for
    that DoubleZero-ID check before each attempt to install the ID, and once
    more for the passport's validator ID. `solana sign-offchain-message -k
    <file>` signs the passport message, and `doublezero-solana passport
    request-validator-access -k <file>` loads it as the wallet that signs the
    request transaction and pays for it.

  The solana CLI's default keypair is set to the file's path — a path string,
  not a read.
- **`offbox`**: the keypair never has to be on the box. DeePloy keeps only its
  public key (`STAKED_PUBKEY`). It never reads, pipes, prompts for, or stores
  the key, and checks no path for it. You pipe the key to `set-identity` over
  ssh from the machine that holds it. In `dz-connect` you sign the passport
  message there and pass the signature with `--dz-signature`, and the sync
  identity pays for the request (after a `--dry-run`).

Understand the flow before you run it; this is what separates "fine on testnet"
from "I know what I'm doing on mainnet":

1. DeePloy brings the node up on a **throwaway "fake" identity** and lets it sync.
2. The **real staked key is swapped in manually by you**, at the end, with the
   printed commands: `set-identity` with the keypair path (`file`), or the same
   commands fed the key on stdin over ssh, so that it never touches the box's
   disk (`offbox`). The swap changes the running process only, so in both modes
   any restart of solana — a crash, a reboot, an upgrade — brings the node back
   on the sync identity, and it does not vote until you repeat the two
   commands. `deeploy.sh verify` warns while the node is not on the staked
   identity (in `file` mode, once DeePloy has derived the staked pubkey).
3. **In a hot swap the vote history moves with the identity.** While the old
   validator is still running, it stops voting first (`set-identity` to its
   unstaked key), and a restart of it must come back unstaked too: its startup
   `--identity` (argv or symlink) points at the unstaked key, and failover
   automation is off. Otherwise a crash or a restart brings it back staked, and
   two nodes vote. Its `vote_history-<staked-pubkey>.bin` is copied into this
   box's ledger. Then the staked key goes in as the authorized voter first and as
   the identity second, so the identity is never staked while nothing can sign
   its votes. `set-identity` refuses to take the identity without the vote
   history while the vote account names that identity and has voted past the
   Alpenglow genesis; the refusal reads `Unable to load vote history file for
   identity <pubkey>: <error>. The vote account <vote account> has prior
   Alpenglow votes. Ensure the vote history file is present or (dangerous) use
   --do-not-require-vote-history if you know what you're doing`. Without the vote
   history, the votes the old node cast are unknown here, and this node could
   cast conflicting ones. The old node's votor keeps rewriting the
   file after every vote until it has handled the identity change, so the copy
   waits until the latest `set-identity:` line in the old node's log reads
   `from <staked-pubkey> to …` and until two sha256 readings 2 s apart agree, goes
   under a temporary name, and is moved into place when its sha256 matches the
   source's; and once the identity is in, the file in this ledger must change
   within about 15 s while the log has none of `Failed to generate vote message`,
   `No authorized voter keypair matches` or `Rank-map node pubkey mismatch` after
   its latest `set-identity:` line, which must be the switch to the staked key. A
   **cold bring-up** has
   no vote history to move: only when the old validator is stopped — no process at
   all, not just unstaked — the vote account's `lastVote` has stopped changing
   (two readings 30 s apart agree) and the cluster's finalized slot is past it,
   the same two commands run with `set-identity --do-not-require-vote-history`.
   Under Alpenglow `lastVote` is written from the reward and finalization
   certificates in the blocks, and the reward certificate for a slot comes in the
   block 8 slots later, so it still moves after the old node has stopped. A hot
   swap never passes that flag.
4. The node uses `--private-rpc` bound to `127.0.0.1`; RPC is never exposed.
5. **No core dumps.** The validator's memory holds its identity key, so a crash
   must not write that memory to disk. `solana.service` sets `LimitCORE=0`
   (soft and hard) and `CoredumpFilter=elf-headers`: with a pipe `core_pattern`
   such as apport's, the kernel hands the core to the helper whatever the limit,
   and the filter keeps the heap and stack out of it. `deeploy.sh verify` checks
   both on the running process. This holds for both clients, jito-solana and
   FireBAM ("On a FireBAM box", below), and in both modes: a core would be one
   more copy of the key even where a file exists.
6. **Run a swap over one ssh connection.** Phase 1 rate-limits SSH with
   `ufw limit`, which refuses an address that has opened 6 or more connections
   in the last 30 seconds (ufw(8)). A swap run as a chain of `ssh` calls can hit
   that halfway: the printed `offbox` steps alone make five connections to the box,
   and step d's login a sixth, before any check of your own. Open one multiplexed
   connection first and run every step over it:
   `X="ssh -o ControlMaster=auto -o ControlPath=$HOME/.ssh/cm-%C -o ControlPersist=600 -o ServerAliveInterval=5 <box>"`,
   then `$X true` as a command of its own — inside `$( )` it hangs, because the
   master keeps that output open — then
   `ssh -o ControlPath=$HOME/.ssh/cm-%C -O check <box>`, and only then the steps,
   each as `$X '…'`.

If you don't want a node to come up and start voting on a fresh identity, **do not
run the final start phase on a key that is already staked elsewhere.**

There is **no warranty.** You are responsible for your keys, your stake, and your
slots. Read the source.

---

## On a FireBAM box

The model is the same: FireBAM syncs on the throwaway identity, DeePloy reads the
staked key in the places listed above and in no other, and you move it in by hand.
The commands are Firedancer's. Phase 5 prints them with the paths of your box, and
so does the end of the install. In DeePloy's tests nobody ran the printed staked-key
move.

1. **The old validator stops voting first**, as above, whichever client it runs.
2. **Its vote history comes here, to a path of its own.** On an Agave validator the
   file is `vote_history-<staked-pubkey>.bin` in the ledger; on a Firedancer one that
   has just given the identity up it is `vote_history-<staked-pubkey>.bin.bak`, in
   its vote history directory. Copy it when it has stopped changing, and compare the
   sha256. Not into FireBAM's own data directory: the files there are FireBAM's.
3. **The staked key goes in together with that file:**
   `firedancer set-identity <key> --vote-history-file <file> --config <config>`.
   With `-` in place of the key Firedancer reads it from standard input, so it can be
   piped over ssh and never touches this disk (`offbox`). **Never leave out
   `--vote-history-file`:** Firedancer would take the identity for one that has never
   voted, and could vote against the votes the old validator cast.
4. **Check it.** `firedancer get-identity --config <config>` names the identity, and
   the vote account's last vote moves on.

Any restart of FireBAM, after a crash or a reboot, brings it back on the sync
identity, and it does not vote until you repeat step 3. Firedancer refuses to start
while the sync identity's vote history is set aside, as it is after a key move;
`deeploy-fd-guard.service` runs before every start and tries to put it back.

Before you repeat step 3, find the newest record of the staked key's votes. Firedancer
writes vote history to a `vote_history-<staked-pubkey>.bin.swp` before making it the
`.bin`, as it votes, before it leads a window and in a `set-identity`. A stop in between
can leave a `.bin.swp` with a higher slot than this box's `.bin`, even after a completed
`set-identity`; the two records can also cover the same window, or the `.bin` may be
absent. The guard tries to move a `.bin.swp` it recognises to
`<vote-history-dir>-vh-archive-<UTC>/` when its highest slot is above that of every
`.bin` and `.bin.bak` it recognises for the key in the vote-history directory, or when
it recognises none. Each attempt goes to its journal, with the result and both highest
slots, or with "no other is here" in place of the second:

    journalctl -u deeploy-fd-guard.service

When a recognised `.bin` or `.bin.bak` of the key there reaches the same slot or higher,
the guard says nothing about the key's `.bin.swp`, so look in the vote-history directory
too. If the move failed (`NOT moved`), copy the file somewhere safe before you retry.
The guard does not compare with earlier archives, with a copy you saved, with the file
you passed to the first `set-identity`, or with other nodes: check those yourself, any
node that has voted since included. Repeat `set-identity` only after voting elsewhere
has stopped, and pass a copy of the valid record with the highest slot, from outside
FireBAM's data directory, with `--vote-history-file`. DeePloy's tests exercise the
guard's move of a `.bin.swp`; neither start in the rc2 server run logged one.

Against core dumps item 5 holds here too: `solana.service` sets `LimitCORE=0` and
`CoredumpFilter=elf-headers`, and `deeploy.sh verify` checks the core limit and
`coredump_filter` of the running FireBAM. With its default settings FireBAM's sandbox
also sets the core limit to 0 and clears the dumpable bit. Phase 1 points
`core_pattern` at a file, sets `fs.suid_dumpable=0` and disables apport, which would
be handed a core whatever the limit.
