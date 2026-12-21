## Hardware & the disk trade-off

Target: a fresh Ubuntu 24.04 x86-64 box (every run with jito-solana: 48 threads,
377 GiB RAM, 2× ~1.92 TB data NVMe + a separate system disk).

**Client:** the shipped `deeploy.conf.example` pins `JITO_TAG="v4.5.0-jito"`,
and a bare Enter at the install's tag prompt builds the same tag; a run without
a terminal has to name one. The pin is also the **recommended** minimum: SFDP
requires Agave 4.5.0 or newer from epoch 1113. A tag below it gets a warning at
the build, the upgrade and the render, and the run goes on; a prerelease of
4.5.0, such as `v4.5.0-rc.1-jito`, is below it. The code enforces a floor of
**v4.2.0-jito**.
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
(`src:3b99039a` for the pin), and a build from a source tarball, or from a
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
  how to clear the record if the box really is being laid out again.

The disk phase **detects** your disks, shows a table, proposes a mapping, and
**requires you to type `yes`** before wiping anything or using the system
volume. `--yes`/`--post-reboot` never answer that question.

---

## Phases

| # | Phase | What it does |
|---|---|---|
| 0 | Preflight | root/OS/CPU/RAM/disk/NIC audit, mainnet genesis guard, closest-region scoring |
| 1 | Base | needrestart drop-in, packages, chrony for the clock, SSH-port change (verify-or-rollback), core ufw; SSH is rate-limited (`ufw limit`: an address with 6 or more new connections in 30 s is refused) |
| 2 | Tuning | **dynamic isolation of the XDP cores → GRUB**, performance-tweaks, sysctl, NOFILE → reboot gate |
| 3 | Disk | detect → confirm → blkdiscard + mkfs.xfs + mount + fstab + symlink |
| 4 | Toolchain | rustup, anza CLI, build jito-solana @ tag (LTO, `target-cpu=native`), setcap |
| 5 | Keys | generate the unstaked sync identity; ask where the staked key lives (`file` on the box, or `offbox`); print the hot swap |
| 6 | Validator config | generate `validator.sh` (it reports OS stats with its metrics), `solana.service`, logrotate, NIC setup; remove the PoH-pin units of an older DeePloy |
| 7 | DoubleZero | (optional, prompted) PREPARE only: packages, env→mainnet-beta, ufw (GRE, BGP, 44880) + old-server-disconnect reminder + pointer — ID-migration, passport, and connect are the separate post-swap `dz-connect` step |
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
v4.5.0-jito counts CPU 0 as the PoH core (`poh/src/poh_service.rs` 43) and
refuses `--xdp-cpu-cores` that include it
(`validator/src/commands/run/args/xdp_config.rs` 35-42).

There is no PoH core to set. After the Alpenglow migration, jito-solana
v4.5.0-jito does not start PohService (`poh/src/poh_service.rs` 122-131), so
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

BAM is the default (`--bam-url`, commission-bps 0). The closest region is scored
by latency in preflight (BAM URL, block-engine URL, and shred receiver are chosen
independently).

On a jito-solana box, when the recorded MEV mode is BAM or unset,
`deeploy.sh verify` reads BAM's timestamped connection events from up to ten minutes
ending at the last timestamp in `solana.log` (from the validator's start or the
log's first line, if later), and skips the check if the last 1,000 lines have no
timestamp. DeePloy ignores fractional seconds and includes both ends of the window.
The last event decides: an established connection is ok; a loss, a failed connect or
an attempt that never became healthy is a WARN. The line also counts the attempts
and gives the server's reasons: `Challenge expired` (by the time the server checked
the signed proof, more than its `max allowed` had passed since it created the
challenge; the elapsed p50 is shown) and `not on the leader schedule`. The proof is
signed by the running identity, so on the sync identity, before the swap, the second
one is expected. On a FireBAM box `verify` reads no such events: it gives the round
trip to BAM from Firedancer's metrics, a WARN at 28 ms and more, and until the round
trip has been measured it says only that.

> **The BAM / block-engine / shred-receiver tables are point-in-time.** Jito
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
SFDP's metric-reporting check used to read one core metric,
`optimistic_slot.slot`, from that database. Under Alpenglow the validator
no longer sends it: in jito-solana v4.5.0-jito the metric has one source, the
optimistic-confirmation verifier, and the vote listener drops that verifier once
Alpenglow is enabled. SFDP's API, read on 2026-10-22 for one validator, shows
`optimistic_slot.slot` for epoch 1060 and the exemption
`metric-reporting-ignored` for epochs 1062 and 1063.
`METRICS_TARGET="bam"` in `deeploy.conf` sends them to the BAM community
endpoint instead, and `export` carries that choice. `SOLANA_METRICS_CONFIG` in
the environment overrides both.

## FireBAM

`CLIENT="firebam"` in `deeploy.conf` installs FireBAM, Jito's build of Firedancer
with BAM, in place of jito-solana. The phases, the typed `yes` before a disk is
erased, the one reboot and the key model are the same; this section is about what
differs. Phase 0 records the client, and the box keeps it: DeePloy does not move a
box from one client to the other.

**One server has been installed this way, without stake** (2026-12-19 and 2026-12-20:
an AMD EPYC 9354P with 32 cores, an X710 card with `i40e`). What ran there and what
did not is in the [CHANGELOG](../CHANGELOG.md). The settings are those of mainnet
validators that run FireBAM v26.11.3 under stake and were set up by hand, but for two:
on an `ice` card DeePloy leaves the mode of XDP to Firedancer, and v26.11.4 runs it in
the kernel, without zero-copy; and FireBAM's own resolv.conf (below), which DeePloy
writes since 0.2.0-rc1. FireBAM v26.11.4, the release DeePloy builds, does not run on
them yet.

### The hardware

Phase 0 puts each item into one of three tiers. Tier 1 is what FireBAM has run on
under stake. Tier 2 is what Firedancer supports and FireBAM has not run on under
stake: phase 0 warns, and asks for one typed `yes`. The rest is refused.

| | Tier 1 | Tier 2 | Refused |
|---|---|---|---|
| CPU | AMD Zen 4; Intel with Ice Lake server's AVX-512 | AMD Zen 2, 3 and 5; other Intel with AVX2 | anything else |
| Cores | 24 with SMT, thread *n* beside *n*+24 | 24 and more | fewer than 24; more than one NUMA node |
| RAM | 251 GiB and more | less, with 64 GiB left beside the huge pages | less than that |
| Network card of the default route (driver) | `ice`, `mlx5_core`, `bnxt_en` | `i40e`, `ixgbe` | any other; a bond, or a port of one |
| Data disks | two NVMe, or a data RAID array; 700 GB for the accounts | | the system volume: FireBAM's user cannot enter `/root` |

The network card needs a public IPv4 address. A BAM node 28 ms away or farther gets
a warning: BAM checks a limit of 30 ms at every login.

### What each phase does

| # | On a FireBAM box |
|---|---|
| 0 | the tiers above, and the target FireBAM is built for |
| 1 | also: the system user `firedancer`, no unattended upgrades, no core dumps |
| 2 | sysctl, the governor, the housekeeping CPUs: CPU 0 and its SMT sibling, for everything but FireBAM's tiles. GRUB waits for phase 6 |
| 3 | also: the data directories, `/mnt/ledger/firedancer` and `/mnt/accounts/firedancer`, or `/mnt/data/firedancer` |
| 4 | builds FireBAM from source into `/opt/firebam/<tag>/bin/firedancer`; `solana` and `solana-keygen` come from the Anza CLI release |
| 5 | the same; it prints FireBAM's key move |
| 6 | `config.toml`, which FireBAM's own binary reads before it is written; `solana.service`; where `/etc/resolv.conf` has the standalone line `nameserver 127.0.0.53` (systemd-resolved's stub), FireBAM's own resolv.conf (below); the start guard; the network card; GRUB: the isolated CPUs, and as many 1 GiB huge pages as the binary asks for, with a few to spare for the next release |
| 7 | where DoubleZero is on, the steps for after the key move; phase 1 has prepared DoubleZero |
| 8 | checks what the reboot brought, makes the first start (below), waits until FireBAM has caught up, verifies |

`FIREBAM_TAG` names the release to build. Without it that is the pin, v26.11.4,
which has to be at its pinned commit; any other tag is built as it is. Once a start
has gone well, or while Firedancer runs, phase 4 refuses a tag other than the one in
the unit's `ExecStart` path, or the recorded one when it cannot read one there: that
would be an upgrade, which is not in
this version. Below v26.11.1 a tag is refused, and below v26.11.2 it gets a warning:
SFDP requires Firedancer 26.11.2 or newer from epoch 1113. FireBAM takes its blocks
from BAM, so `MEV_MODE="relayer"` is refused, in phase 0. `FD_TELEMETRY="true"` turns
on the diagnostics that Firedancer sends to its developers by default; DeePloy turns
them off.

### The first start

Firedancer changes the channels of the network card when it starts. Should that
cut the network on a box without a console, nobody can log in and undo it. So until
one start has gone well,
`solana.service` does not start at boot, and phase 8 arms a reboot in 10 minutes
before it starts FireBAM. The reboot is called off, and the unit enabled, when XDP
is on the card, a connection to one of three public addresses opens, three times in
a row, and FireBAM still runs after that. Otherwise the armed reboot fires, unless it
is called off by hand as DeePloy's message says, and after it FireBAM stays down;
`install --only 8`, at a terminal, tries again. To try another release instead, make
sure Firedancer has stopped, set `FIREBAM_TAG` in your config, and run `install --only
4 --config <path>`, then `install --config <path>` with the same path,
`/opt/deeploy/deeploy.conf` included.
Once phase 4 has built the other release, phase 6 runs again for it.

### What stays on the box

- `solana.service`: after a crash systemd waits 30 seconds, then starts FireBAM again.
  A fourth start within an hour is refused, and FireBAM stays down: `systemctl
  reset-failed solana` clears the count, and `systemctl start solana` starts it.
- `/opt/firebam/<tag>/resolv.conf`, where `/etc/resolv.conf` has the standalone line
  `nameserver 127.0.0.53` (systemd-resolved's stub) when phase 6 runs: the `nameserver`
  lines of `/etc/resolv.conf`, and one `options` line, its options with
  `timeout:15 attempts:3` in place of theirs; no `search` line. For a name, that gives
  FireBAM 15 s over 3 attempts, where its default is 5 s over 2. On an X710, pings to
  the gateway went unanswered for 0.6 to 1.1 s at each start and stop of FireBAM that
  was measured, and 4 of 292 test queries to systemd-resolved, all begun in such a gap,
  took 5.1 to 5.3 s. `solana.service` binds the file over `/etc/resolv.conf` for
  FireBAM alone. It runs FireBAM's `configure` through `/usr/bin/nsenter`, in the mount
  namespace of PID 1, so that its huge-page mounts stay on the box: with the bind and
  without `nsenter`, FireBAM did not start after a reboot. Where `/usr/bin/nsenter` is
  not a file that can be run, phase 6 refuses before it records a setting of FireBAM's
  or writes a file of its own, and says how to go on: where phase 6 is not marked done,
  run the `Resume:` line printed under the refusal; where it is, run
  `install --only 6`, as the refusal prints it. The refusal and the `Resume:` line
  print DeePloy's path quoted, so a path with a space can be copied as it is. Run
  either command as root, and add `--config <path>` with the same path, and
  `--dry-run`, only if the run that refused had them. `render` does not check for
  `nsenter`. Without that line in `/etc/resolv.conf` the unit binds nothing, and
  FireBAM reads the host's file.
- `deeploy-fd-guard.service`, before every start: after a crash on the staked
  identity Firedancer does not start until the vote history of the sync identity
  has its name back, and this tries to give it back. Where it recognises a `.bin.swp`
  of another identity with a higher slot than every `.bin` and `.bin.bak` it recognises
  for that identity in the vote-history directory, or recognises none of those, it
  tries to move the file to `<vote-history-dir>-vh-archive-<UTC>/`, and its journal
  says what it did ([KEY-MODEL.md](KEY-MODEL.md)).
- `deeploy-fd-irqpin.service`, after every start: a CPU for each receive channel of
  the network card.
- `deeploy-fd-hk.service`, at boot: on the housekeeping CPUs it tries to disable the
  idle states whose reported exit latency is above 10 µs.
- `deeploy-fd-nic.service`, at boot, on `ice` and `bnxt_en`: the card's rings. On
  `ice` the module `irdma` is blacklisted too, because Firedancer does not start
  while it is bound to the card. Do not unload it by hand: that can take the
  network with it.

Firedancer takes its packets from the card before the firewall sees them, so ufw
neither protects nor blocks its ports. Its RPC listens on 127.0.0.1 only.

### What this version does not do

`upgrade` and `import` refuse on a FireBAM box.

### `render`

`deeploy.sh render --out <dir>` is for a box that runs FireBAM already, one set up by
hand for example. On such a box `install` refuses if DeePloy finds a running
Firedancer by its binary's name and has no FireBAM binary recorded. Under
`<dir>/files` render writes what phases 1, 2, 3 and 6 put on a FireBAM box: the
settings of apt, needrestart, chrony, fail2ban, sysctl, XFS and the governor, the one
that turns off core dumps, `config.toml`, `solana.service` and the rotation of its
log, FireBAM's own resolv.conf where `/etc/resolv.conf` has the standalone line
`nameserver 127.0.0.53`, and the units and scripts of the start guard, the
housekeeping CPUs and the interrupts. On `ice` and `bnxt_en` it adds the unit of the
network card, and on `ice` the blacklist of `irdma`; where DoubleZero is on, both of
its drop-ins, the one for its environment and the one for its socket's directory.
GRUB's file, the resume unit and the keys are not among them. `<dir>/compare.txt`
holds the comparison with what the box has, and for GRUB what DeePloy would change on
the kernel's command line. Choose a new output directory: render creates it and any
missing parents, then writes the files and the comparison there. On a box DeePloy did
not install, it needs these settings, in a `deeploy.conf` for example: `CLIENT`,
`VOTE_ACCOUNT_PUBKEY`, `BAM_URL`, `BLOCK_ENGINE_URL` and `SHRED_RECEIVER_ADDRESS`. It
needs the data mounted where it can tell the layout, on `/mnt/ledger` and
`/mnt/accounts` or on `/mnt/data`, and the public key of the sync identity, which it
reads from the keypair with the `solana-keygen` in the Solana CLI directory DeePloy
uses. The keypair is `unstaked-identity.json` under `SOLANA_HOME` (normally
`/root/solana`); `UNSTAKED_KEYPAIR` overrides it.
