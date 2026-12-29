## Hardware & the disk trade-off

Target: a fresh Ubuntu 24.04 x86-64 box (every run so far: 48 threads,
377 GiB RAM, 2× ~1.92 TB data NVMe + a separate system disk).

**Client:** the shipped `deeploy.conf.example` pins `JITO_TAG="v4.5.2-jito"`,
and a bare Enter at the install's tag prompt builds the same tag; a run without
a terminal has to name one. The **recommended** minimum is `v4.5.2-jito`: SFDP
requires Agave 4.5.2 or newer from epoch 1129. The floor the code enforces
depends on `MEV_MODE`. With `bam`, the default, it is **v4.5.1-jito**: DeePloy
writes Jito's node registry as the BAM address, and the registry needs
jito-solana 4.5.1 or later
([bam.dev/blog/bam-node-registry](https://bam.dev/blog/bam-node-registry)). A
prerelease of 4.5.1, such as `v4.5.1-rc.1-jito`, is below it. With `relayer` the
floor is **v4.2.0-jito**. A tag that clears the floor but is below the
recommendation only gets a warning, at the build, the upgrade and the render,
and the run goes on; a prerelease of 4.5.2 is below the recommendation too.
Older clients are refused before the build: where XDP is off, the generated
`validator.sh` passes `--no-xdp`, which does not exist before 4.2.0, so an
older binary would go through a whole build (a build of v4.3.2-jito took 724 s
on the hardware above; the shipped pin has not been timed there) and then refuse
to start. While the build
is still ahead, the tag is checked before the disk phase erases anything: its
form, the floor, and that it exists in the jito-solana repository. The Anza CLI
release phase 4 installs is checked there too: one release, the same for every
tag, for the install's directories and the `PATH` line. What does not exist, and
what cannot be checked, is refused there. After the checkout, the pinned tag
must be at its pinned commit: if the tag has moved, the build is refused. Any
other tag is built, and its commit is printed so it can be compared with the
release page.
The build is made from a git checkout of the tag, submodules included: the `src:`
in `agave-validator --version` is the first eight digits of that commit
(`src:e3e2d5da` for the pin), and a build from a source tarball, or from a
directory without `.git`, prints a random one.

- **Ideal:** **two separate data NVMe** — `accounts` and `ledger` on *different*
  physical disks. This keeps snapshot packaging and accountsdb writes from
  competing for the same spindle/queue. DeePloy formats them XFS and mounts
  `/mnt/accounts` + `/mnt/ledger` (snapshots ride with the ledger disk).
- **Single disk or RAID:** works, but is **suboptimal** — accounts and ledger
  share one volume, and DeePloy warns and recommends separate NVMe. When that
  volume is the system volume (a single disk, or a RAID0 array that also
  carries `/`), DeePloy asks first and you type `yes`. A box that was laid out
  on data disks is not moved onto the system volume, and is not taken for a
  fresh install when its data disks are not mounted: the run refuses, and says
  how to clear the record if the box really is being laid out again. With a data
  RAID volume, jito-solana takes a `SOLANA_HOME` from `deeploy.conf` as it is, even
  when it lies on the system disk: set it to `/mnt/data/solana`, or leave it out.

The disk phase **detects** your disks, shows a table, proposes a mapping, and
**requires you to type `yes`** before wiping anything or using the system
volume. `--yes`/`--post-reboot` never answer that question. A `SOLANA_HOME` set in
`deeploy.conf` is not asked about (above).

---

## Phases

| # | Phase | What it does |
|---|---|---|
| 0 | Preflight | root/OS/CPU/RAM/disk/NIC audit, mainnet genesis guard, the closest block engine by ping, the way to BAM through Jito's node registry |
| 1 | Base | needrestart drop-in, packages, SSH-port change (verify-or-rollback), core ufw; SSH is rate-limited (`ufw limit`: an address with 6 or more new connections in 30 s is refused); DoubleZero (optional, prompted): its packages, env→mainnet-beta, ufw (GRE, BGP, 44880) |
| 2 | Tuning | **dynamic isolation of the XDP cores → GRUB**, performance-tweaks, sysctl, NOFILE → reboot gate |
| 3 | Disk | detect → confirm → blkdiscard + mkfs.xfs + mount + fstab + symlink |
| 4 | Toolchain | rustup, anza CLI, build jito-solana @ tag (LTO, `target-cpu=native`), setcap |
| 5 | Keys | generate the unstaked sync identity; ask where the staked key lives (`file` on the box, or `offbox`); print the hot swap |
| 6 | Validator config | generate `validator.sh` (it reports OS stats with its metrics), `solana.service`, logrotate, NIC setup; remove the PoH-pin units of an older DeePloy |
| 7 | DoubleZero | where DoubleZero is on, a pointer to the separate post-swap `dz-connect` step: ID migration, passport and connect. Phase 1 has prepared DoubleZero, and the reboot step after phase 7 reminds you to disconnect it on the old server |
| 8 | Start | free-disk precheck → start → `catchup 0` → verify → summary |

## CPU isolation

Phase 2 isolates the XDP retransmit cores and their SMT siblings, and nothing
else: the first `XDP_CORES_COUNT` physical cores from CPU 1 up, plus their
siblings. `isolcpus`, `nohz_full`, `rcu_nocbs` and `irqaffinity` go to GRUB.
After `update-grub` phase 2 reads the generated `grub.cfg` back and stops before
the reboot if `isolcpus` or `nohz_full` is not in it; `rcu_nocbs` and
`irqaffinity` are written but not read back. After the reboot the gate compares
`/sys/devices/system/cpu/isolated` with the recorded set and does not start the
validator on a mismatch. With `XDP_CORES_COUNT=0` (no XDP-capable NIC) nothing
is isolated, and GRUB gets only `amd_pstate=passive` and
`nvme_core.default_ps_max_latency_us=0`, which the read-back then checks; the
gate has no set to compare.

CPU 0 is never an XDP core: without `--poh-pinned-cpu-core`, jito-solana
v4.5.2-jito counts CPU 0 as the PoH core (`poh/src/poh_service.rs` 43) and
refuses `--xdp-cpu-cores` that include it
(`validator/src/commands/run/args/xdp_config.rs` 35-42).

There is no PoH core to set. After the Alpenglow migration, jito-solana
v4.5.2-jito does not start PohService (`poh/src/poh_service.rs` 122-131), so
there is no PoH thread to pin, and `POH_CORE` is no longer a setting: a
`deeploy.conf` that still has it gets a warning and the line is ignored.

An older DeePloy isolated a PoH core as well and pinned the PoH thread with
`solana-poh-pin`. Re-running phase 2 replaces the old `isolcpus`, `nohz_full`,
`rcu_nocbs` and `irqaffinity` with the new set; the change takes effect at the
next planned reboot. Re-running phase 6 stops and removes the `solana-poh-pin`
timer and service and the two scripts it used, rewrites `validator.sh` without
`--poh-pinned-cpu-core`, and never restarts `solana.service`: the new
`validator.sh` takes effect at the next planned restart (a staked node: move it
to the standby first).

## Library updates and the validator

On Ubuntu 24.04 the APT hook (`/etc/apt/apt.conf.d/99needrestart`) runs
needrestart in automatic mode: `$nrconf{restart}` is unset, and the default for
the hook is `a` (the comment in `needrestart.conf`; `/usr/sbin/needrestart`
264-273, needrestart 3.6-7ubuntu4.5). A library update then restarts the
services that map the old library, except those its configuration defers. The
validator maps libc, libm, libstdc++ and libgcc_s, and on a test box one
unattended upgrade restarted 13 services within a second.

Where `/etc/needrestart` exists, phase 1 writes
`/etc/needrestart/conf.d/90-deeploy-solana.conf`, the one line
`$nrconf{override_rc}{qr(^solana\.service$)} = 0;` with a comment. needrestart
then lists `solana.service` among the restarts it defers and leaves it running;
the other entries of its configuration stay. Without needrestart phase 1 says so
and writes nothing, and `verify` warns if needrestart is installed and the file
is missing.

The rule: restart `solana.service` at a planned time, after a library update
too. A staked node goes through its standby first.

## MEV (BAM)

BAM is the default (`--bam-url`, commission-bps 0). The BAM address is Jito's
node registry, `https://mainnet.registry.bam.jito.wtf/v1/nodes`: jito-solana
reads the list of BAM nodes there and takes the nearest that answers within
30 ms. Phase 6 writes it unless `deeploy.conf` or the environment sets `BAM_URL`:

- One of Jito's BAM DNS names with no path (`mainnet.bam.jito.wtf`, or a regional
  name under it) becomes the registry, with a warning. Jito retires those names
  on the date its post gives as 02/01/2027
  ([bam.dev/blog/bam-node-registry](https://bam.dev/blog/bam-node-registry)).
- Any other address is written as it is. If it has no path it names one BAM node,
  and phase 6 warns: from v4.5.1-jito on, jito-solana replaces such an address
  with the registry unless `--bam-direct` is set, and DeePloy does not write that
  flag.

Preflight pings the block engines and records the closest one with its shred
receiver. It also tries the way to BAM: it reads the registry's list and opens a
TCP connection to the gRPC port of each node in it, up to 32. It warns when the
list does not come, when no node takes a connection, and when the closest needs
28 ms or more.

`deeploy.sh verify` reads BAM's connection events from the last 10 minutes of
`solana.log` (from the validator's start or the log's first line, if later).
The last event decides: an established connection is ok; a loss, a failed
connect or an attempt that never became healthy is a WARN. The line also counts
the attempts and gives the server's reasons: `Challenge expired` (by the time
the server checked the signed proof, more than its `max allowed` had passed
since it created the challenge; the elapsed p50 is shown) and `not on the
leader schedule` (the proof is signed by the running identity, and a BAM node
refuses one that leads no slot).

With the registry, jito-solana picks no BAM node while its identity is not on the
leader schedule, as on the sync identity before the swap, and no connection event
comes. `verify` then says so, and since when. If the client replaced the address
it was given with the registry at its last start, `verify` gives a WARN that
names both.

> **The block-engine and shred-receiver tables are point-in-time.** Jito
> rotates the shred-receiver IPs periodically (unlike the genesis hash, which is
> stable for years). Re-verify against
> [bam.dev/validators](https://bam.dev/validators/) and
> [docs.jito.wtf/lowlatencytxnsend](https://docs.jito.wtf/lowlatencytxnsend/)
> rather than trusting the built-in tables forever. `import --rescore` re-pings.

## Metrics

The validator's metrics go to mainnet-beta (`metrics.solana.com`) by default. It
is the endpoint Anza's cluster docs give for Mainnet Beta
([docs.anza.xyz/clusters/available](https://docs.anza.xyz/clusters/available)),
and the one Jito's BAM validator guide recommends
([bam.dev/validators](https://bam.dev/validators), step 3, "Enabling Metrics
Collection").
The Solana Foundation Delegation Program (SFDP) requires validators to report
metrics throughout every epoch from January 4, 2027. For Agave clients its API,
read for epoch 1121, names the metric `consensus_pool_ingested_certs.finalize`,
and the validator sends it to this database. Leave `METRICS_TARGET` as it is to
pass that check. `METRICS_TARGET="bam"` in `deeploy.conf` sends the metrics to
the BAM community endpoint instead: a validator set up that way had
`passed: false` in SFDP's API for epochs 1055 to 1061. `export` carries the
choice. `SOLANA_METRICS_CONFIG` in the environment overrides both.
