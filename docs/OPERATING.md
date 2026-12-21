## Commands

```
deeploy.sh install        # the phased deploy (resumable, --dry-run-able)
deeploy.sh upgrade        # jito-solana: rebuild to a new tag; keeps the previous for rollback
deeploy.sh upgrade --rollback   # jito-solana: flip active_release back to the previous release
deeploy.sh verify         # run the post-install verification block on demand
deeploy.sh export         # write deeploy.conf (paths/pubkeys/settings only)
deeploy.sh import         # jito-solana: load deeploy.conf into state (import --rescore re-pings region)
deeploy.sh render --out <dir>   # FireBAM: what an install would write, beside what this box has
deeploy.sh dz-connect     # DoubleZero connect: passport + ibrl + multicast (run AFTER the manual staked-key swap)
deeploy.sh dz-connect --dz-signature <sig>   # offbox: the passport signature, made where the staked key lives
```

Flags: `--dry-run`, `--resume`, `--only <phase>`, `--force`, `--yes`,
`--config <path>`, `--out <dir>`, `--rescore`, `--rollback`, `--dz-signature <sig>`.

`deeploy.sh verify` also reads the vote account from the public RPC. It warns
when the account does not exist, when it has no BLS key (`blsPubkeyCompressed`),
and when it holds less than its rent-exempt minimum plus one epoch of Alpenglow's
validator admission ticket (0.8 SOL). Alpenglow has been active on mainnet-beta
since epoch 1064, so the ticket's minimum applies.

## Config (`deeploy.conf`)

A single bash-env file (see [`deeploy.conf.example`](deeploy.conf.example)) holding
**paths, pubkeys, and settings only — never key material**, `chmod 600`.
`deeploy export` writes it; on a jito-solana box `deeploy import` validates it (and
**refuses any file that contains embedded key material**) before loading it. This is the
"reproduce an identical box without re-typing" path — and what a DoubleZero
migration carries over.

A command reads the file that `--config <path>` names, else the one `DEEPLOY_CONF`
names, else `/opt/deeploy/deeploy.conf` if that file is there. A file named by
`--config` or `DEEPLOY_CONF` has to exist: if it does not, or is not a file,
`install`, `upgrade`, `verify`, `import`, `render` and `dz-connect` stop before they
do anything. `export` is the exception, because that path names the file it writes.
The loader skips lines it cannot parse, settings it does not know and empty values. If a
value fails the type check of its setting, a run that names the file stops; in
`/opt/deeploy/deeploy.conf` the loader warns and applies nothing from the file. `import`
checks its input separately, and a phase can still refuse a value the loader accepts.
The resume after the reboot (`deeploy-resume.service`) runs
`install --resume --post-reboot` with neither, so it reads `/opt/deeploy/deeploy.conf`
if that file is there. If that file is valid and its `CLIENT` differs from the client
the box was installed with, the resume stops.

On a jito-solana box `install --only 6` regenerates `validator.sh` from these
settings, so a value edited into `validator.sh` by hand is lost there; set it in
the conf instead. To regenerate it from a file of your own, pass that file again:
`install --only 6 --config <path>`. For the snapshot age and intervals, phase 6
uses the values that file sets, then the environment, then the defaults.
`MAX_LOCAL_SNAPSHOT_AGE` (jito-solana; default 10240 slots, two incremental
intervals) is how far a local snapshot may lag the newest one the cluster offers
and still be loaded at start instead of downloading one. Too small, and a restart
refuses its own snapshot and goes to the network for one (with 4000, on
2026-10-13, that download looped). Too large, and the node can start from a
snapshot so far behind that every missing slot has to come in through repair. On
2026-10-19 a restart 1960 slots behind loaded its own snapshot and caught up in
about 9 minutes. It must exceed `INCREMENTAL_SNAPSHOT_INTERVAL_SLOTS` (default
5120), or phase 6 refuses.

On a FireBAM box `upgrade` and `import` refuse, and `install --only 6` regenerates
`config.toml`, `solana.service` and, where `/etc/resolv.conf` has the standalone line
`nameserver 127.0.0.53`, FireBAM's own resolv.conf: an edit by hand there is lost too.
The new files take effect at the next start of `solana.service`.
