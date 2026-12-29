## Upgrades are staked-aware

`deeploy upgrade` lists recent jito-solana and agave releases — the agave list is
for reference only — and lets you **pick/confirm** a jito-solana tag (it never
auto-jumps to latest); a tag of any other shape is refused. It asks the running
node for its identity with `getIdentity` on the local RPC, before the build and
again right before the restart: the staked identity is applied at runtime, so the
process arguments always show the sync one. Anything but the sync identity — the
staked key, an unknown key, or no answer while the validator runs — gets a warning
and **requires an explicit `yes`**, and a non-interactive (fleet/cron) upgrade
**aborts** rather than restart that node (a restart brings it back on the sync
identity and skips its leader slots; prefer the failover path). The previous
release is kept, so rollback is one symlink flip, behind the same check. A
previous release with no `agave-validator` in it is refused: that is the Anza CLI
release, which an install leaves there until the first upgrade.

The tag has the install's floor, and below it the upgrade is refused before
anything is built. The floor follows the `MEV_MODE` that phase 6 recorded on the
box (without a record, the one in the config, and `bam` by default). With `bam`
it is **v4.5.1-jito**, and a prerelease of 4.5.1, such as `v4.5.1-rc.1-jito`, is
below it. With `relayer` it is **v4.2.0-jito**. A tag that clears the floor but
is below the recommended **v4.5.2-jito** only gets a warning (SFDP requires
Agave 4.5.2 or newer from epoch 1129), and the upgrade goes on; a prerelease of
4.5.2 is below the recommendation too.

## From 0.1.2: the client, then the BAM address

A box that DeePloy 0.1.2 installed needs two changes. Its client, v4.5.0-jito, is
below SFDP's minimum from epoch 1124. Its `validator.sh` names a regional BAM
host, `<region>.mainnet.bam.jito.wtf`, and Jito retires those names on the date
its post gives as 02/01/2027
([bam.dev/blog/bam-node-registry](https://bam.dev/blog/bam-node-registry)). The
client goes first: phase 6 refuses to write the registry for a client below
v4.5.1-jito.

Do this while the box runs on its sync identity and the staked key votes on
another node: step 3 restarts the validator.

1. Unpack DeePloy 0.1.3 next to the old checkout
   ([README, "Install"](../README.md)). It reads the state
   that 0.1.2 left in `/opt/deeploy/state`. If you build with a private overlay,
   copy `private/` over as well ([OVERLAY](OVERLAY.md)): without it the build is
   vanilla, and a patch that does not apply to v4.5.2-jito stops it.
2. If the box has `/opt/deeploy/deeploy.conf`, or you pass another file with
   `--config`, set these two lines in it:

   ```bash
   JITO_TAG="v4.5.2-jito"
   BAM_URL="https://mainnet.registry.bam.jito.wtf/v1/nodes"
   ```

   The tag in the file goes before the one recorded on the box. With the old one
   there, step 4 refuses even after the upgrade.
3. Run `sudo ./deeploy.sh upgrade` and type `v4.5.2-jito` at the prompt. A bare
   Enter means the tag the box has now, and with BAM that one is refused. After
   the build it restarts `solana.service`. From this start on the client uses the
   registry: v4.5.2-jito replaces the regional name from `validator.sh` with it
   and logs a warning.
4. Run `sudo ./deeploy.sh install --only 6`. It writes the registry into
   `validator.sh`. Unless `deeploy.conf` sets `COMMISSION_BPS` it asks for the
   commission, and Enter keeps the recorded one. It does not restart the
   validator, so the new file takes effect at the next planned restart, and until
   then `verify` warns that the client replaced the address. Values edited into
   `validator.sh` by hand are lost ([OPERATING](OPERATING.md)). On a bnxt_en NIC
   the phase also applies the ring and offload settings again, then builds and
   runs the XDP test. Beside a running validator that test cannot pass, because the
   validator holds the card's first queue: "Do not start the validator." means
   nothing there.

`upgrade --rollback` after these steps starts v4.5.0-jito with the registry in
`validator.sh`. By its code that client reads such an address
(`core/src/bam_discovery.rs` 87-88 and 267-270 at 3b99039a), but nobody has run
it that way.

With `MEV_MODE="relayer"` there is no BAM address, and steps 1 to 3 are enough.
