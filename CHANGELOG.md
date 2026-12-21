# Changelog

All notable changes to DeePloy are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and DeePloy adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0-rc2] - 2026-12-21

A second release candidate for FireBAM. It addresses what a review of 0.2.0-rc1's
release page and docs found, and brings three changes for FireBAM boxes made after
0.2.0-rc1 was frozen. The stable release is 0.1.2.

On 2026-12-20 this code (b1f838ab) ran on the server 0.2.0-rc1 had been tested on,
over what 0.2.0-rc1 had set up there, on the same key without stake. After that run,
806c768e changed the reminder printed after step d, and 7b84f32d moved the command that
runs the bootstrap below both checks, on the release page and in the bootstrap's header;
the commits after those two change only tests and documentation. To make single
phases run again, the test moved DeePloy's records of them aside by hand: a way in for
a test, not a way from 0.2.0-rc1 to this version, and these docs offer none. Before
anything was changed, this version's `verify` on 0.2.0-rc1's unit warned
`coredump_filter = 00000033 (expected 00000010)`, with no failure, and `render` showed
`solana.service` as different by one line, `-CoredumpFilter=elf-headers`: a line
DeePloy writes and that unit lacks. A `--config` or `DEEPLOY_CONF` naming a file that
does not exist, and a `--config` naming a directory, were refused by `install`, and no
state and no log was written. Phase 8 refused to start a unit that names a release
other than the one recorded, and phase 4 refused to build another release over the one
that had started well, before any fetch or build. `MEV_MODE="relayer"` was refused in
phase 0, with no question asked. Phase 6, pointed at an `nsenter` that is not there,
refused from a checkout whose path holds a space, and its message quoted that path.
Phase 2, run again alone, put this version's housekeeping in place, left GRUB as it was
and did not restart FireBAM. Phases 6 and 7 then ran again: phase 6 wrote this
version's unit, phase 7 skipped DoubleZero, and the reboot was put off. The resume unit
ran phase 8, which found FireBAM running since the boot and did not restart it.
FireBAM's RPC gave its first slot after 1169 s of waiting, it had caught up about 21
minutes after the boot, and `verify` ended with no failure and two warnings: the sync
identity, and a vote account that does not exist. The resume unit then disabled
itself. A restart of FireBAM caught up in 248 s. Under this version's unit FireBAM's
process had a core limit of 0 and a `coredump_filter` of 00000010, after the boot and
after the restart; between the two, `render` found no difference. Last, with phase 8
marked undone again, an `install --resume` by hand stopped at the reboot and left the
resume unit enabled; a second found the kernel already started with phase 6's
parameters, ran phase 8 without a reboot or a restart of FireBAM, and disabled the unit.

Not everything ran. At boot `deeploy-fd-hk.service` reported that it turned off no idle
state on CPUs 0 and 32, and a later check read none there, so that run did not turn one
off. No key move ran, and neither start logged a move of a `.bin.swp`
by the start guard. This server run did not test a saved copy of the bootstrap, or any
way to bring a box installed by 0.2.0-rc1 to this version. The gaps of 0.2.0-rc1's
FireBAM test remain: the key move with the staked key, a leader slot, BAM's scheduler
stream, DoubleZero beside FireBAM, network cards other than `i40e`, and a box without
systemd-resolved's stub line in `/etc/resolv.conf`.

### Fixed
- **After a restart, FireBAM's key move says where the newest vote history can be.**
  The reminder after step d and [docs/KEY-MODEL.md](docs/KEY-MODEL.md) said it is this
  box's own `vote_history-<staked-pubkey>.bin`, unless another node has voted since. If
  FireBAM stopped while it was writing its vote history, which it does as it votes and
  not only in a `set-identity`, a `.bin.swp` of the staked key can be newer, and the
  start guard may have moved it to an archive. The reminder after step d now says to
  read the guard's journal and the vote-history directory first and to pass the record
  with the highest slot; KEY-MODEL says how to choose. The guard is unchanged.
- **After phase 8, DeePloy tries to disable an armed resume unit.** Only the automatic
  resume did it, and the README told you to disable it by hand after a manual `install
  --resume`, also when that run had stopped at a reboot still to come. A run that ends
  normally with phase 8 marked done tries to disable the unit when its file is there, a
  reboot is pending or the run is the resume after the reboot. A run that stops at the
  reboot tries to enable the unit. DeePloy goes on when either command fails: `systemctl
  enable` may print an error while DeePloy still says the install will resume by itself,
  and errors from `systemctl disable` are not shown. A run that ends earlier with phase
  8 undone leaves the unit as it was.
- **Printed instructions shell-quote the path to `deeploy.sh`.** The `nsenter` refusal
  and the `Resume:` line printed it as it is, so a path with a space broke the command.
  The refusal now names `--config <path>` with the same path, where it said only
  `--config`.
- **FireBAM's unit gets `CoredumpFilter=elf-headers`, as jito-solana's has it.** It
  sits beside `LimitCORE=0`, and `verify` checks the core limit and `coredump_filter`
  of the running FireBAM as it does jito-solana's. `verify` reads the filter of the
  running process, not the unit: under 0.2.0-rc1's unit on the test server it warned
  `coredump_filter = 00000033 (expected 00000010)`, and `render` showed the line that
  unit lacks.
- **On FireBAM, `MEV_MODE="relayer"` is refused in phase 0.** The refusal came in phase
  6, after phase 3 may already have erased the data disks. On a fresh install phase 0
  now refuses it before phase 3 can erase a disk, and phase 6 still checks it.
- **The housekeeping unit tells a slow idle state by its exit latency, not by its
  name.** The old rule matched names starting with C6 and would miss a deep state
  reported as C2. On the housekeeping CPUs the unit now tries to disable every state
  whose reported exit latency is above 10 µs. The rc2 server run did not turn one off.
- **The release page says what `SHA256SUMS` lists: the tarball alone.** It said the
  manifest covers both files the workflow attaches.
- **The release page and the bootstrap describe the hand-over to root as the bootstrap
  does it.** The bootstrap hands the checkout to root when it runs as root or can call
  sudo; if that does not work, it prints the two commands that do it.
- **The release page, the README and the bootstrap's header say what the bootstrap's
  digest covers.** It leaves out the first line, the one that pins the version: read
  that line. The one-liner fetches the script again, so to run the bytes you checked,
  save the script, check it, and run the saved copy.
  The release page, the README and the bootstrap's header now show the command that runs
  it on its own, after both checks.
- **The line with the figure under the release notes says what the figure is.** Net
  changes since the last install of jito-solana from scratch on hardware; some of them
  have run on hardware since, and code that did not run in that install and has not
  changed since is not counted.

### Changed
- **A config named by `--config` or `DEEPLOY_CONF` has to be there.** A path to no file,
  a mistyped one for example, was passed over without a word: `install` ran with no
  config at all, and `import` refused only later. `install`, `upgrade`, `verify`,
  `import`, `render` and `dz-connect` (also called `dz-finalize`) now stop before they
  do anything. `export` writes to the path it is given, and without either,
  `/opt/deeploy/deeploy.conf` is read when it is there, as before.
- **Once FireBAM has started well, phase 4 refuses to build another release.** It
  reads the release from the path in the unit's `ExecStart`, or takes the recorded one
  when it cannot, and refuses a different one, before any fetch or build, once a good
  start is recorded or while Firedancer runs. Phase 8 refuses to start a unit whose
  `ExecStart` names a release other than the recorded one. Another release is an
  upgrade, which this version does not do.
- **The figure under the release notes counts `share/` too.** It still measures from
  7b5d812.

### Corrections to 0.2.0-rc1
0.2.0-rc1's release page has a Corrections section, added on 2026-12-20. The changes
above address its items 1 to 10. Items 11 and 12 still apply:
- The resume after the reboot runs without your `--config`, so it reads
  `/opt/deeploy/deeploy.conf` if that file is there
  ([docs/OPERATING.md](docs/OPERATING.md)).
- "chrony keeps the clock, in place of ntp" (0.2.0-rc1, Changed) does not always hold.
  If chrony is not already running and the validator is up without confirmed clock
  sync, phase 1 warns and leaves the time daemon as it is. It also warns if chrony fails
  to start or does not confirm the sync, and may then bring the previous daemon back.
  After phase 1, check with `systemctl` which time daemon runs, and with `timedatectl`
  whether the clock is synchronised.

### Known issues
Those of 0.2.0-rc1 stand. The `Resume:` line printed after a stop names no `--config`:
if your run had one, add it, with the same path.

## [0.2.0-rc1] - 2026-12-20

A release candidate: DeePloy can install FireBAM, Jito's build of Firedancer with
BAM. The stable release is 0.1.2.

On 2026-12-19 FireBAM v26.11.4 was installed on one server (AMD EPYC 9354P: 32 cores
and 64 threads, 503 GiB RAM, an X710 card with `i40e`, two 1.92 TB data NVMe), on a
key without stake, and on 2026-12-20 it was tested there. The install ran d412c893,
the revision before the resolv.conf under Added. Four steps were taken by hand, in this
order. Before the first attempt, the bond of two ports that the server's Ubuntu 24.04
came with, which phase 0 refuses, was replaced by one of the ports. Phase 0 then
stopped on the modes of the checkout, and they were set as get-deeploy.sh sets them.
GRUB drop-ins that set the kernel's command line outright, which phase 0 warns of,
were changed, and the install was resumed; phase 4 took 22 seconds. In phase 8 the
first start of FireBAM ended on DNS, and systemd started it again; the reboot DeePloy
had armed for that start was called off by hand, as DeePloy's message says to, and
phase 8 was resumed. The node had caught up about 23 minutes after the first FireBAM
start attempt, a snapshot download included.

On d412c893 FireBAM was started in five tests: the first start, and the starts after
a reboot, a plain kill, a kill on another key and a restart. DNS ended the first
attempt at four of them; only the start after the plain kill went through, and after
each failure systemd's retry started FireBAM. In a separate series, DNS ended 5 of 10
requested restarts. On the same revision `upgrade` and `import` refused. In a test
with another unstaked key the start guard gave the vote history of the sync identity
its name back, and FireBAM came back on that identity after a retry on DNS. In two
60 s samples FireBAM counted 1,235,555 incoming packets, and the receive-drop counters
watched showed none.

At 109d9372, which added the resolv.conf, phase 6 and the first start of phase 8 ran
again on the same server, then 20 restarts, with systemd's count of starts reset
before each, and 3 reboots. FireBAM did not end on DNS in these tests. After each
reboot it came back by itself, and after the third its slot matched the cluster's
within 203 seconds of the boot. `verify` then ended with no failure and two warnings:
the node ran on its sync identity, and its vote account does not exist. `render` found
18 of its 19 files the same as on the server, as it compares them, and every value in
`config.toml` the same. A repeat `install` ran no phase, and the checksums of the 1,190
files under /etc, /usr/local, /opt/firebam and /opt/deeploy were the same before and
after it, its logs, backups, lock and FireBAM's source aside. Last came a kill -9: a
new FireBAM ran 32 s after it (`RestartSec=30`).

Not everything ran in these tests. The server had no stake, so the key move as DeePloy
prints it for FireBAM did not run, and the node had no leader slot. BAM refused this
unstaked node's scheduler stream; the cut-off error points to a leader-schedule check.
DoubleZero was off. Of what phase 6 sets up for a network card only the part for
`i40e` ran, and that part leaves the card's rings as they are. The server's
`/etc/resolv.conf` had the standalone line `nameserver 127.0.0.53`, systemd-resolved's
stub; a box without that line gets no resolv.conf of its own, and none ran in these
tests. Of the changes listed under Changed and Fixed, only
chrony ran: it took the place of systemd-timesyncd, and DeePloy reported the clock
synchronised within 14 seconds.

FireBAM v26.11.3 runs under stake on mainnet validators that were set up by hand;
v26.11.4 does not run on them yet. `render` has run on those validators, on 2026-12-11
at f04c224, and changed nothing there.

### Added
- **`CLIENT="firebam"` installs FireBAM instead of jito-solana**
  ([docs/INSTALL.md](docs/INSTALL.md)). `jito` stays the default, and a box
  keeps the client it was installed with. Phase 0 sorts the hardware into what
  FireBAM has run on under stake, what Firedancer supports, and what is refused.
  Phase 4 builds FireBAM v26.11.4 on the box from its pinned commit, unless
  `FIREBAM_TAG` names another release. Phase 6 has that binary read its config before
  the file is written, and reserves the 1 GiB huge pages the binary asks for. The
  first start has a reboot armed, which is called off once the network is seen to work
  and FireBAM still runs. `verify` reads Firedancer's metrics, journal and RPC.
  `upgrade` and `import` refuse on a FireBAM box in this version. `install`,
  `upgrade`, `import` and `dz-connect` (and its old name `dz-finalize`) refuse while
  DeePloy finds a running Firedancer by its binary's name and has no FireBAM binary of
  its own recorded.
- **Where `/etc/resolv.conf` has the standalone line `nameserver 127.0.0.53`,
  systemd-resolved's stub, phase 6 gives FireBAM a resolv.conf of its own** beside
  `config.toml`, and `solana.service` binds it over `/etc/resolv.conf` for FireBAM
  alone. Its `configure` runs through `/usr/bin/nsenter` in PID 1's mount namespace, so
  that the huge-page mounts it makes stay on the box. For a name, the file gives FireBAM
  15 s over 3 attempts, where FireBAM's default is 5 s over 2. On an X710 (`i40e`) with
  FireBAM v26.11.4, pings to the gateway went unanswered for 0.6 to 1.1 s at each start
  and stop that was measured. With the box's own file, DNS ended the first attempt at 4
  of 5 starts in five tests, and 5 of 10 requested restarts in a separate series; after
  the last of those restarts systemd's own retry failed too, and then the start limit
  kept FireBAM down.
- **`deeploy.sh render --out <dir>`** writes most of the files an install of FireBAM
  would write, not GRUB's, the resume unit or the keys
  ([docs/INSTALL.md](docs/INSTALL.md) names them), and a comparison with a box that
  runs FireBAM already. Choose a new output directory: render creates it and any
  missing parents, then writes the files and the comparison there.

### Changed
- **chrony keeps the clock, in place of ntp.** Phase 1 installed `ntp`, which on
  Ubuntu 24.04 is ntpsec; where systemd-timesyncd was older than the one in the
  archive, apt refused it and the phase ended. Phase 1 now puts chrony in the place
  of the time daemon it finds, adds `time.cloudflare.com` and the pool.ntp.org zone
  of the box's continent to its sources, and gives it 180 s to synchronise the clock.
  If it does not, and the daemon before it had, that one comes back. Beside a running
  validator whose clock is not known to be synchronised nothing is changed: chrony
  steps a clock that is more than a second off when it starts.
- **Only root and the group `doublezero` reach doublezerod's socket.** The package
  opens it to every user of the box, and the daemon behind it may change the network.
  A systemd drop-in closes the directory (0750) from doublezerod's next start. Phase 1
  no longer restarts doublezerod while a tunnel is up: that dropped it.
- **jito-solana on bnxt_en: rings of 2048/512 in place of 512/512.** At 512 one card
  dropped 5-8 % of the packets that reached it (2026-10-25); at 2048/512 the same card
  dropped 0.28 a second (November 2026). The tuning service lowers that request to fit
  the maximums the card reports, and tries 512/512 once if the request fails. The
  offloads go off first, because with hardware GRO on the driver takes 2047 at most.
  What the card refuses now fails `nic-tuning.service`, which hid it before. The
  validator starts all the same. Phase 2 sizes the XDP huge pages for the 2048/512
  target, 40 for two XDP cores; 0.1.2 counted the rings it found, 16 pages at 511/511
  or 512/512. On a box installed by 0.1.x, `install --only 2` and `install --only 6`,
  then a planned reboot, bring both.
- **With jito-solana, phase 6 defers ring and offload changes on a bnxt_en card until
  boot while the validator runs.** A change of the rings resets the card. Phase 6's
  XDP check still runs.

### Fixed
- **Phase 8, `verify` and `upgrade` ask the RPC port DeePloy stored (8899 if none).**
  With an `RPC_PORT` of its own in `deeploy.conf`, `install --config` served RPC there,
  and the probes asked 8899, where nothing answers: phase 8 waited its hour and
  reported a node that is not synced (backlog DEEPLOY-F1). Phase 6 records the port
  when it writes `validator.sh`, and a later run that names none keeps it; an `import`
  can change the stored port before phase 6 runs again.

### Known issues
Those of 0.1.2 stand, but one: on bnxt_en phase 2 now sizes the XDP huge pages for the
2048/512 target (Changed, above), not for the rings it finds.

The BAM address DeePloy picks for both clients is one of BAM's regional DNS names, as
in 0.1.2. Jito retires those names on the date its post gives as 02/01/2027
(bam.dev/blog/bam-node-registry). Neither pinned client can use Jito's new node
registry: jito-solana uses it by default from v4.5.1-jito, and FireBAM has the code
for it from 26.12.0.

With FireBAM:
- `upgrade` and `import` refuse on a FireBAM box, and no box moves from one client to
  the other without a reinstall of the OS.
- On an `ice` card FireBAM v26.11.4 runs XDP in the kernel, without zero-copy: DeePloy
  leaves that choice to Firedancer. Under stake FireBAM has run on `ice` with zero-copy
  only.
- Two builds of one commit gave two different binaries (v26.11.3), so there is no sha256
  to compare yours with. Phase 4 holds the pinned release to its commit, and checks that
  the binary names the release and the commit it was built from.

## [0.1.2] - 2026-12-11

SFDP requires Agave 4.5.0 or newer from epoch 1113, which starts around 01:00
UTC on 2026-12-13. This release moves the shipped jito-solana pin to
v4.5.0-jito.

Nothing in this release has run on hardware, and neither has what 0.1.1 lists
as not run there. The pin, v4.5.0-jito (3b99039a), runs on mainnet nodes,
built there by the operator from the tag; nobody has built it with DeePloy.

### Changed
- **The shipped jito-solana pin is v4.5.0-jito, and so is the recommended
  minimum.** SFDP requires Agave 4.5.0 or newer from epoch 1113 (first slot
  480816000) and 4.5.0-rc.1 in epochs 1110 to 1112; the pin of 0.1.1,
  v4.4.0-jito, is below both. `deeploy.conf.example` names `v4.5.0-jito`, and
  a bare Enter at the install's tag prompt builds it, at commit
  3b99039a9f8c145c4c3cd01db00cba44a5058e5d; a run without a terminal still has
  to name its tag. A tag below `v4.5.0-jito` gets a warning with the reason at
  the build, the upgrade and the render, and the run goes on. The floor,
  `v4.2.0-jito`, still refuses. The client's code was read for what DeePloy
  relies on: the flags in `validator.sh`, the log lines and threads that
  `verify` reads, the commands of the key swap, the build script. Two BAM log
  lines had changed (below).
- **Phase 4 installs the Anza CLI release v4.4.2, whatever the jito-solana
  tag.** It installed the one named by the tag's base. Agave 4.5.0 came out on
  2026-12-08 with no CLI build (its GitHub release has no files, and
  `https://release.anza.xyz/v4.5.0/install` still answered 404 on 2026-12-11),
  so the check before the disk phase would have refused the new pin. It is
  there for the install's directories and the `PATH` line in root's `.profile`:
  the jito-solana build brings its own `solana` and `solana-keygen`, and they
  are the ones in use.

### Fixed
- **`verify` reads the BAM lines of v4.5.0-jito.** That tag words two of them
  another way: `BAM connection not healthy after waiting for …` is now `BAM
  connection to <url> failed: …`, and `BAM connection unhealthy` is now `BAM
  connection to <url> unhealthy, disconnecting`. `verify` found neither: it
  reported a lost connection as connected, and a server that refuses the
  identity, as it refuses the sync identity before the key swap, as no event
  at all. It reads both forms now. The new ones are from the client's code,
  not from a log. The fall back to the Block Engine after `BAM initial builder
  config could not publish a fee snapshot`, in older tags too, now counts as a
  lost connection.
- **A prerelease of the recommended release gets the warning too.** The
  comparison read MAJOR.MINOR.PATCH only, so `v4.5.0-rc.1-jito` would have
  passed for 4.5.0 in silence (a Known issue of 0.1.1). Alpha, beta and rc
  tags now come before their release. Nothing is refused that was not refused
  before.
- **`upgrade --rollback` refuses a release with no validator in it.** On a box
  that was installed and never upgraded, the release recorded as the previous
  one is the Anza CLI release, and it has no `agave-validator`. A rollback
  there pointed `active_release` at it and restarted `solana.service`, and the
  node stayed down until `active_release` pointed at the jito-solana release
  again. The rollback is refused now, before the identity is asked for and
  before anything is changed, and after an upgrade the `rollback:` hint is
  printed only when there is a release to go back to (backlog
  ROLLBACK-NO-VALIDATOR).

### Known issues
Those of 0.1.1 stand, except two: the recommendation note is fixed above, and
v4.5.0-jito asks for a leader's reward certificates before it waits for the
parent block (agave#16258), so a leader's first slot is no longer built
without them for that reason. The other backlog items that 0.1.1 names for
0.1.2 are not in this release.

## [0.1.1] - 2026-11-02

There is no 0.1.0 release: there is no tag `v0.1.0` and no release page for it
(the `[0.1.0]` entry at the end of this file is the version the code declared
from its first commit, on 2026-05-31). The release-candidate series ended at
0.1.0-rc10, and the version after it is 0.1.1.

Mainnet-beta has run Alpenglow since epoch 1064 (2026-10-21). This release
makes DeePloy's key-swap steps, checks and texts match it, and moves the
shipped jito-solana pin to v4.4.0-jito.

What has run on hardware. On 2026-10-23, DeePloy 7b5d812 installed a second
mainnet box from scratch, after Alpenglow became active: phases 0 to 8 (phases
0 to 6 one at a time with `install --only`, a bare `install` up to the reboot,
phase 8 from the resume service after it; phase 7, DoubleZero, was skipped
because it was not enabled), `catchup 0` on the throwaway identity, and
`verify` with the vote account's BLS key and VAT balance read from the chain.
The box built jito-solana v4.3.2-jito (013a4306) and ran it. It did not vote
then. On 2026-10-24 and 2026-10-25 it was moved to the PoH, needrestart and
online-CPU entries below (commits 50e96cf and d0bd90f): phases 1, 2 and 6 were
run again over the running install, then one reboot and phase 8, and DeePloy
restarted the validator process in none of those steps.

Has not run on hardware: the changes after d0bd90f (the stored commission as
the default of a phase 6 re-run, the repeated `--shred-receiver-address` flag
as DeePloy renders it, `jq` in phase 4, and the pin); of the earlier changes,
the needrestart deferral itself (the file was written on the box, no package
was upgraded there), the preflight's online-CPU count and the warning for a
leftover `POH_CORE`; the printed hot swap and cold bring-up, `upgrade` on a
node voting as the staked identity, and `dz-connect`. The pin, v4.4.0-jito
(9a975684), has run on two mainnet nodes since 2026-10-30, built there by the
operator from the same tag; nobody has built it with DeePloy.

### Fixed
- **needrestart defers the validator's restart after a library update.** On
  Ubuntu 24.04 the APT hook runs needrestart (3.6-7ubuntu4.5) in automatic
  mode: `$nrconf{restart}` is unset and the default for the hook is `a`;
  `solana.service` is not in `override_rc`, and the validator maps libc, libm,
  libstdc++, libgcc_s and ld-linux. One unattended upgrade restarted 13
  services within a second on a test box. Where `/etc/needrestart` exists,
  phase 1 now writes `/etc/needrestart/conf.d/90-deeploy-solana.conf` with
  `$nrconf{override_rc}{qr(^solana\.service$)} = 0;`, before the packages.
  Checked on a test machine, Ubuntu 24.04.5 with needrestart 3.6-7ubuntu4.5,
  with a stand-in `solana.service`: a service whose process maps a deleted
  library is listed under "Service restarts being deferred" with the file,
  under "Services to be restarted" without it, and keeps its MainPID. On the
  second box the file was written; no package was upgraded there. `verify`
  warns when needrestart is installed and the file is missing. Restart
  `solana.service` at a planned time; a staked node goes through its standby
  first.
- **Phase 2 and the preflight count the CPUs that are online, not the CPUs of
  the caller's affinity.** `nproc` counts the CPUs the calling process may run
  on, which on a box booted with `isolcpus` is online minus isolated.
  Re-running phase 2 on such a box (a migration re-test on a test box,
  2026-10-24: `nproc` 42, `nproc --all` 48, `/sys/devices/system/cpu/online`
  0-47) read 42 CPUs and wrote `irqaffinity=0,3-24,27-41` into GRUB, which
  leaves CPUs 42-47 out of the default IRQ affinity from the next boot; the
  isolated set was right only because the XDP cores sit below CPU 42. Phase 2
  now takes the highest online CPU + 1 from `/sys/devices/system/cpu/online`,
  the preflight counts the CPUs in that list, and `/proc/cpuinfo` is the
  fallback where the file is missing or is not a list. Present since the first
  commit; the tests used to mock the count.
- **A re-run of phase 6 offers the commission you chose, not the mode
  default.** Phase 6 asks for the MEV commission with a default from the mode
  (BAM 0, relayer 1000) and records the answer as `commission_bps`, but
  nothing read the recorded value back as the default (`lib/config.sh` reads
  it for `export` only). On a re-run the prompt showed the mode default again:
  with 500 recorded, Enter wrote 0 into the state and into `validator.sh`, and
  a non-interactive run took the mode default without asking. The default is
  now the recorded commission when it is a valid number of basis points (an
  integer 0-10000): Enter keeps it, a new value can be typed, and a
  non-interactive run takes it. A recorded value that is not valid is ignored
  and the mode default applies. `COMMISSION_BPS` from the environment or
  `deeploy.conf` is unchanged: it skips the question and wins over the
  recorded value. A first run asks as before. Present since the first commit.
- **The `validator.sh` DeePloy renders with DoubleZero multicast starts on
  v4.4.** It passed two values to one `--shred-receiver-address` (`"<jito>"
  "233.84.178.1:7733"`). v4.4.0-rc.1-jito defines the flag with
  `number_of_values(1)`, so the second value is a stray argument and the
  validator does not start. The flag is now repeated, one line per address,
  which v4.3.2-jito.0 reads too. Read from the code of both tags (clap
  2.33.3). On 2026-10-30 the v4.4.0-jito binary refused to parse the two-value
  form on a mainnet node (`The subcommand '233.84.178.1:7733' wasn't
  recognized`) and parsed the repeated form; that node has run on a
  `validator.sh` edited by hand to the repeated form since its restart onto
  v4.4.0-jito. DeePloy has not rendered it on hardware.
- **`install --only 4` on a host that phase 1 never configured now installs
  `jq`.** `scripts/cargo-install-all.sh` pipes `cargo build --unit-graph` into
  `jq` (`check_dcou`), and DeePloy's build flags do not pass
  `--no-build-dcou-bins`, so the script also builds the DCOU binaries
  (`dev-bins/Cargo.toml`) and first checks that they activate `dcou`. Without
  `jq` that check fails and the build stops with `dcou feature activation is
  incorrectly deactivated!` (read from the script, not run). Phase 1 installs
  `jq` with the base packages, phase 4 did not. It is now in the build
  dependencies of phase 4.

### Changed
- **The shipped jito-solana pin is v4.4.0-jito, the stable release of the
  4.4.0 line, and a tag below SFDP's minimum warns.** SFDP requires Agave
  4.4.0-rc.1 or newer from epoch 1073 (first slot 463536000), so the
  recommended tag is `v4.4.0-rc.1-jito`: it is SFDP's minimum, and the pin may
  be ahead of it, never below it. `deeploy.conf.example` names `v4.4.0-jito`
  (0.1.0-rc10 named `v4.3.0-jito.0`), and a bare Enter at the install's tag
  prompt builds it; a run without a terminal still has to name its tag. A tag
  at or above the floor, `v4.2.0-jito`, and below the recommended one gets a
  warning with the reason, at the same three checks (build, upgrade, render),
  and the run goes on; the floor still refuses. The Jito release page calls
  v4.4.0-jito a stable Mainnet-beta release, recommended for 20% adoption. The
  build recipe is unchanged. A build must come from a git checkout of the tag,
  submodules included: from a tarball the version string carries a random
  `src:`.
- **The printed swap moves the vote history, for Alpenglow.** The hot swap in
  phase 5 and in the final summary copies `vote_history-<staked-pubkey>.bin`
  into the new box's ledger instead of the TowerBFT tower, puts the staked key
  in as the authorized voter before the identity, and runs `set-identity`
  without `--require-tower`. `set-identity` refuses without the vote history.
  Step b waits until the latest `set-identity` line in the old node's log is
  the switch away from the staked key, and until two sha256 readings of its
  `vote_history-<staked-pubkey>.bin` 2 s apart agree; the file then goes
  through `sudo -n` at both ends to a temporary name, is compared and moved
  in. A new step d checks, through `sudo -n`, that the file in this ledger
  changes within about 15 s and that the log, back to its latest
  `set-identity` line, holds none of the three lines of a node that does not
  vote. The swap says when `set-identity` refuses without the file: while the
  vote account names that identity and has voted past the Alpenglow genesis.
  `KEY-MODEL.md` quotes the refusal.
- **A cold bring-up waits for the vote account's `lastVote` to settle.** Of
  the steps DeePloy prints, only the cold bring-up passes
  `--do-not-require-vote-history`, and only when the old validator is stopped,
  with no process at all, and the finalized slot is past the vote account's
  `lastVote`. Two readings of `lastVote` 30 s apart must agree first: under
  Alpenglow `lastVote` comes from certificates in later blocks and still moves
  after the old node has stopped.
- **Metrics go to mainnet-beta by default.** `solana.service` sent the metrics
  to the BAM community endpoint by default. Anza's cluster docs give the
  mainnet-beta endpoint for Mainnet Beta, and Jito's BAM validator guide
  recommends the same one. `METRICS_TARGET` in `deeploy.conf` (`mainnet-beta`
  or `bam`) is the choice, and `export` carries it. `SOLANA_METRICS_CONFIG` in
  the environment still overrides both. An existing box keeps its metrics
  until `install --only 6` renders `solana.service` again; that render sends
  them to mainnet-beta unless `METRICS_TARGET="bam"`. SFDP's metric-reporting
  check used to count hours of `optimistic_slot.slot` in the mainnet-beta
  database; under Alpenglow the validator no longer sends it, and the SFDP API
  lists the exemption `metric-reporting-ignored` for epochs 1062 and 1063
  (read 2026-10-22, for one validator).
- **The validator reports its OS stats.** `validator.sh` no longer passes the
  four `--no-os-*-stats-reporting` flags; network, memory, CPU and disk stats
  go out with the rest of its metrics.
- **The local snapshot age is a setting, default 10240 slots.** `validator.sh`
  passed `--maximum-local-snapshot-age 4000`, below the incremental interval
  of 5120 slots. On 2026-10-13 a restart found the cluster's next incremental
  already 4882 slots ahead, refused its local snapshot as too old and went to
  the network for one, and that download looped. The age is now
  `MAX_LOCAL_SNAPSHOT_AGE` in `deeploy.conf`, default two incremental
  intervals, and the render refuses a value at or below
  `INCREMENTAL_SNAPSHOT_INTERVAL_SLOTS`. Too large, and a start can load a
  snapshot so far behind that the missing slots must come in through repair.
  On 2026-10-19 a restart 1960 slots behind loaded its snapshot and caught up
  in about 9 minutes.
- **DeePloy no longer sets a PoH core or pins a PoH thread.** After the
  Alpenglow migration, jito-solana v4.3.2-jito (013a4306) does not start
  PohService: the `solPohTickProd` thread logs "Post Alpenglow migration, not
  starting PohService" and returns (`poh/src/poh_service.rs` 121-129), so the
  pin at 155-165 is never reached. On the one box where this was measured, a
  fresh install of 7b5d812 on 2026-10-23, there was no `solPohTickProd`
  thread, the block creation loop's thread `solBlkCreatLoop`
  (`core/src/block_creation_loop.rs` 107-108) ran unpinned on CPUs that were
  not isolated, the isolated PoH core and its sibling sat idle,
  `set_poh_affinity.sh` failed with exit status 1 every hour, so
  `solana-poh-pin.service` stayed failed, and `verify` warned that the thread
  was not found.
  - Phase 2 isolates the XDP cores and their SMT siblings and nothing else:
    the first `XDP_CORES_COUNT` physical-core primaries from CPU 1 up. CPU 0
    is never an XDP core: with no `--poh-pinned-cpu-core` the build counts CPU
    0 as the PoH core (`poh_service.rs` 43) and refuses an `--xdp-cpu-cores`
    that includes it (`validator/src/commands/run/execute.rs` 1515-1532). With
    no XDP cores nothing is isolated: GRUB keeps `amd_pstate=passive` and
    `nvme_core.default_ps_max_latency_us=0`, `isolated_set` stays empty, and
    the read-back and the reboot gate take the empty set. `POH_CORE` is no
    longer a setting (prompt, state, config key, example); a `deeploy.conf`
    that still has it gets one warning and the run goes on.
  - Phase 6 renders no `--poh-pinned-cpu-core`, no `POH` block and no
    `ExecStartPost`, and writes no `set_poh_affinity.sh`,
    `wait_and_pin_poh.sh`, `solana-poh-pin.service` or `solana-poh-pin.timer`.
    Phase 8 pins nothing. `verify` drops the PoH affinity and timer checks,
    warns about a PoH-pin file or unit that an older DeePloy left, and checks
    for the `solBlkCreatLoop` thread.
  - Over an older install, re-running phase 2 replaces the old `isolcpus`,
    `nohz_full`, `rcu_nocbs` and `irqaffinity` (the change takes effect at the
    next planned reboot), and re-running phase 6 disables and stops the timer
    and the service, removes the four files, one line each, and runs
    `daemon-reload`. Phase 6 does not restart or reload `solana.service`: the
    new `validator.sh` takes effect at the next planned restart, and a staked
    node goes to its standby first.
- **Alpenglow is active, and the texts say so.** `verify`'s VAT warning and
  `OPERATING.md` no longer speak of the time before it; the tag
  recommendation's reason is SFDP's requirement alone.

### Added
- **`verify` checks the vote account for Alpenglow.** It reads the vote
  account from the public RPC and warns when the account does not exist, when
  it has no BLS key (`blsPubkeyCompressed`), and when it holds less than its
  rent-exempt minimum plus one epoch of the validator admission ticket (0.8
  SOL). The rent is read from the RPC for the account's size. No answer from
  the RPC is reported, not warned about.

### Security
- **The pinned tag must be at its pinned commit.** Right after the checkout, a
  build of the pin refuses unless the tag checks out
  9a9756848e20745ab5e720741fef6c81dacbf455, the commit DeePloy pinned it to: a
  tag can be moved after it was pinned, a commit cannot. Any other tag is
  built, and its commit is printed and recorded. Nothing else DeePloy
  downloads is checked this way.

### Docs & UX
- **Run a swap over one ssh connection.** Phase 1 rate-limits SSH with `ufw
  limit`, which refuses an address with 6 or more new connections in 30 s, and
  a swap run as a chain of `ssh` and `scp` calls can reach that halfway.
  `INSTALL.md` names the limit, `KEY-MODEL.md` item 6 gives the ControlMaster
  recipe, and `FAILOVER.md` points there.
- **README Status after the 0.1.0-rc10 upgrades and the second box.** It names
  the two runs of the 0.1.0-rc10 `upgrade` on the first mainnet box, both
  while the box was on its sync identity: on 2026-10-13 to 4.3.0-jito.1 with a
  private overlay, and on 2026-10-19 to 4.3.2-jito with none; the install of
  the second box on 2026-10-23 and the phases run on it again on 2026-10-24
  and 2026-10-25; and what has not run on hardware. Status discloses three
  things it did not before: on bnxt_en a failed AF_XDP check only warns, and
  phase 8 starts the validator; a RAID data volume gets no
  `RequiresMountsFor`, and its mounts are `nofail`; the printed hot swap and
  cold bring-up have not been run as this version prints them. Two lines are
  narrower: `upgrade` has not run on hardware on a node voting as the staked
  identity (it said only that `upgrade` is beta), and the pinned jito-solana
  tag is named as the one download that is checked. It no longer calls DeePloy
  a release candidate, and its status badge says pre-1.0.

### Known issues
- **On bnxt_en the NIC's interrupts are not moved off the isolated XDP
  cores.** Neither `isolcpus=…managed_irq` nor `irqaffinity=` moves the
  driver's IRQs. On the one bnxt_en box measured, after the reboot of
  2026-10-25 the NIC's 12 IRQs sat one-to-one on CPU 0-11 with one-CPU masks,
  and the two on the XDP cores (CPU 1 and 2) stayed there. For mlx5 there is
  an IRQ-affinity service and `verify` checks the IRQs; for bnxt_en there is
  neither (`lib/nic.sh`, `lib/verify.sh` check mlx5_core only). On a node that
  votes those two cores take NIC interrupts that the isolation was meant to
  keep off them; what that costs was not measured (backlog IRQ-AFFINITY-BNXT,
  0.1.2).
- **A leader's first slot can be built without a reward certificate**
  (agave#16258; its backport to v4.4, agave#16304, was still open on
  2026-11-01 and is not in v4.4.0-jito). The leader then loses that slot's
  inflation reward; the PR's author saw it on about 2 % of leaders' first
  slots on mainnet. v4.3.2-jito.0 does the same: the request is sent after the
  wait for the parent and read with a non-blocking `try_recv`
  (`certs_requestor.rs` differs between the two tags, the behaviour read from
  the code does not). The node logs `<identity> trying to receive cert failed,
  channel is empty` when it happens.
- **`verify` checks the vote account against rent plus 0.8 SOL; the node's own
  check in v4.4.0-jito adds the vote state's `pending_delegator_rewards`.**
  The node logs the result as `VAT Health Check`: a warning when the account
  falls short of what it needs for the next epoch. `verify` reads neither that
  line nor the pending amount, and does not say which boundary decides the
  admission (backlog VAT-HEALTH-PENDING, 0.1.2).
- **The recommendation note does not warn about 4.4.0 prereleases.** It
  compares MAJOR.MINOR.PATCH only, so the 4.4.0 alpha, beta and rc.0 tags (the
  repository has `v4.4.0-alpha.2-jito` to `v4.4.0-beta.1-jito` and
  `v4.4.0-rc.0-jito`, all below SFDP's 4.4.0-rc.1) get no warning at the
  build, the upgrade or the render. `INSTALL.md`, `UPGRADE.md` and
  `deeploy.conf.example` say so (backlog RECOMMENDATION-PRERELEASE, 0.1.2).
- **With XDP cores asked for, an offline CPU can be taken as one.** Phase 2
  walks the CPU ids from 0 up to the CPU count, not the online list, so an
  offline CPU among the lowest physical-core primaries can be taken as an XDP
  core. Not seen on a real box: the one measured had all 48 CPUs online.
  `tests/test_tuning.sh` pins the behaviour by name, with a fixture that has a
  hole in the online list (backlog ISOLATION-OFFLINE-CPU, 0.1.2).
- **A dry-run still prints some lines as if it had acted,** such as phase 3's
  "XFS tuning written (…) and applied" and `upgrade --dry-run`'s "Upgraded to
  …". Listed in 0.1.0-rc10, unchanged.
- **The XDP huge pages are counted once, in phase 2,** from the ring sizes at
  that time; rings changed later need a recount. One NUMA node is the only
  layout measured. Listed in 0.1.0-rc10, unchanged.
- **On a data RAID array kept as one volume, a `SOLANA_HOME` set outside
  `/mnt/data` takes the ledger off the array.** Phase 3 mounts the array at
  `/mnt/data`, then creates the ledger, accounts and snapshots under
  `SOLANA_HOME`, with no question. `deeploy.conf.example` sets
  `SOLANA_HOME="/root/solana"`, on `/`; with a data RAID array, leave it
  unset. Listed in 0.1.0-rc10, unchanged.
- **`dz-connect` reports multicast from the tunnel status, not from
  delivery.** With both BGP sessions up and `edge-solana-shreds` in the
  multicast groups, it prints "publishing shreds to edge-solana-shreds".
  Whether shreds reach the group is not checked, and it was not measured.
  Listed in 0.1.0-rc10, unchanged.

## [0.1.0-rc10] - 2026-10-11

0.1.0-rc9 ran on one mainnet box on 2026-10-05: from its release tarball,
`install --dry-run`, then an install from phase 0 to `catchup 0` on the
throwaway identity, `verify`, `upgrade --dry-run`, an `upgrade` that applied
a private overlay, and `verify` again. On 2026-10-06 the staked key was
swapped in by hand, hot: the old validator's tower was copied over and the
key was fed on stdin over ssh to `set-identity --require-tower`. The box has
voted as that validator since. On 2026-10-08 it was connected to DoubleZero
by hand with the `doublezero` CLI, not with `dz-connect`: IBRL, then
multicast as a publisher of `edge-solana-shreds`. Whether its shreds reach
that group was not measured. The fixes below come from that run and from
reading the code around it.

None of the changes in this release has been executed on hardware.

### Fixed
- **`upgrade` asks the node which identity it runs on.** The guard before a
  restart read `--identity` from the process's command line, and that always
  names the sync identity: `set-identity` swaps the key at runtime. Measured
  on 2026-10-05: after a `set-identity`, the guard printed the sync pubkey
  while `getIdentity` returned another key. A process whose command line could
  not be parsed was let through, and `upgrade --rollback` restarted solana
  without the check. The guard now asks `getIdentity` on the local RPC before
  the build, again right before the restart, and in `--rollback` before the
  release is switched. A validator that is not running, and one on the sync
  identity, pass without a prompt. The staked key, an unknown key, and a
  running process that gives no answer need a typed `yes`, which a run
  without a terminal refuses. `upgrade` no longer reads the staked keypair
  file.
- **The printed key swap moves the tower with the identity.** The swap steps
  said "No tower transfer needed"; see the correction below. Phase 5 and the
  final summary now print the hot swap with the tower. The old validator stops
  voting first, and a restart of it must come back unstaked: its startup
  `--identity` points at the unstaked key, and failover automation is off. Its
  `tower-1_9-<staked-pubkey>.bin` is copied to this box's ledger, and the
  vote-history file too once the vote account has Alpenglow votes. Then
  `set-identity --require-tower`, which refuses without the tower, and
  `authorized-voter add`. A cold bring-up is printed with its condition: the
  old validator stopped, and the cluster's finalized slot at least 300 slots
  past the vote account's `lastVote`. `docs/KEY-MODEL.md` point 3 says the
  same.
- **The build's tag is checked before phase 3 erases disks.** The 0.1.0-rc9
  entry lists this as a known issue. Phase 3 now starts, while the build is
  still ahead, by checking the jito tag: its form, the version floor, and that
  it exists both in the jito-solana repository and as an Anza CLI release for
  its Agave base. A tag that does not exist, and a tag whose existence could
  not be checked, are refused before phase 3 changes anything.
- **A data disk without a filesystem UUID no longer leads to a ledger on the
  system disk.** When `blkid` gave no UUID for a data disk, phase 3 wrote no
  fstab line for its mount point and said nothing. `mount -a` then left the
  point a plain directory on `/`, and the data directories were created and
  recorded there. agave creates a missing ledger directory itself, so the
  validator would have written its ledger to the system disk. An empty UUID
  now refuses before its fstab line is written, and after `mount -a` each
  mount point must be mounted from its own device before the data directories
  are created under it or their paths recorded. A data RAID array mounted
  somewhere else is refused; it used to be a warning.
- **The emergency layout and a RAID0 array that carries `/` ask before the
  ledger goes on the system volume.** Both put the ledger, accounts and
  snapshots under `/root/solana` on the system volume without a question.
  Both now ask for a typed `yes`; `--yes` does not answer it, and without a
  terminal the run refuses. A box laid out on data disks refuses instead, and
  the refusal says how to clear the record for a deliberate re-layout. The
  record is a new state key, `data_layout`, written only by the data layouts
  after their mount check, and not exported. On a box laid out by 0.1.0-rc9
  or older, phase 3 done with the accounts path on a data mount counts as
  laid out.
- **A laid-out box whose data filesystems are not mounted is not a first
  install.** Phase 3 took nothing mounted at `/mnt/accounts` and `/mnt/ledger`
  for a first install. On a box laid out on two data disks that happens when
  neither filesystem mounts at boot (`nofail` lets the boot go on) or someone
  unmounted both; with both disks there, the disk menu offered them, the one
  with the ledger included, and then asked to erase. Phase 3 now checks the
  record before the disk menu and any question about the disks: such a box
  refuses, says what to mount, and says how to clear the record for a
  deliberate re-layout. A box laid out on a data RAID array refuses the same
  way when `/mnt/data` is not mounted.
- **A dry-run plans with what earlier phases decided.** It wrote no state, so
  on a fresh box later steps read defaults instead of what earlier ones had
  decided. Measured on 2026-10-05: a dry-run planned no XDP cores on an mlx5
  NIC with zero-copy, left DoubleZero's packages and firewall rules out after
  a "y", and refused in phase 6 because the region scan's answer was lost.
  Phase 1 also limited ufw to port 22, the port sshd was still on, after a
  move to another SSH port was planned. A dry-run now keeps its state in a
  temp dir under `$TMPDIR`, or `/tmp`, reads it before the real state, never
  writes the real state, and removes the temp dir on exit; if it cannot make
  one, it refuses. It asks phase 1's "Proceed with SSH port change" question
  as a real run does, and on a yes plans ufw and the fail2ban jail for the
  new port. A full dry-run ends at the reboot question, as a real run does; a
  yes prints `[dry-run] systemctl reboot`. It still reads the network: phase
  0's genesis check and region probe, the bandwidth probe with `--net-test`,
  and the tag check. It no longer reports the sysctl files it plans as
  missing.
- **The performance governor holds on every CPU.** cpufrequtils, a base
  package, sets the CPUs' governor at boot; on that box, with no
  `/etc/default/cpufrequtils`, it set ondemand. Nothing ordered it against
  `performance-tweaks.service`: after a reboot on 2026-10-05, 32 of 48 CPUs
  were on ondemand, the PoH core and an XDP core among them. Phase 2 now
  leaves exactly one `GOVERNOR="performance"` line in
  `/etc/default/cpufrequtils` and keeps the file's other lines, and
  `performance-tweaks.service` runs after cpufrequtils. `verify` read cpu0
  only; it now reads every CPU with a cpufreq governor and names the ones
  that are not on performance.
- **mlx5: no IRQ of the NIC stays on an isolated CPU.** The IRQ script carried
  a map written for one CPU layout. On 2026-10-05 it left `mlx5_comp34` on
  CPU 34, the PoH core's SMT sibling, at 259.7 IRQ/s, and on a dual-port card
  it could take the other port's IRQ. The map is now computed at boot from the
  kernel's isolated set: every IRQ of the default-route NIC whose effective
  CPU is isolated, XDP cores included, moves round-robin to a non-isolated CPU
  other than CPU 0, which keeps `mlx5_comp0`. IRQs are matched by the NIC's
  PCI address. `verify` warns on any IRQ of that NIC on an isolated CPU.
- **XDP gets its huge pages.** Each XDP queue asks for 2 MiB huge pages for
  its UMEM and falls back to regular pages with a warning. None were reserved:
  on 2026-10-05 every start logged "huge page alloc failed, falling back to
  regular page size" once per XDP queue. With XDP on, phase 2 now sets
  `vm.nr_hugepages` in `/etc/sysctl.d/21-agave-validator.conf` to twice what
  the XDP queues map, counted from the NIC's ring sizes: 32 for two XDP cores
  with rings of 1024/1024. `verify` checks `HugePages_Total`, and the fallback
  line since the validator's last start.
- **The catchup waits report while the node is behind, and can time out.**
  The phase 8 wait, `verify` and `wait_and_pin_poh.sh` each took the first
  line of `solana catchup --our-localhost`. Once the node's RPC answered,
  that command printed nothing through a pipe until the node had caught up,
  so each blocked in that one call and the 3600 s timeout could not fire: on
  2026-10-05, with the node 190 slots behind, it printed nothing in 30 s.
  They now make two `getSlot` calls at "confirmed", the cluster's from the
  public RPC and then the node's, each capped at 5 s, and log a line on every
  poll. A node at most 4 slots behind counts as caught up. `solana catchup`
  accepts at least that lag: up to 4 at the 400 ms target slot time, about 6
  at the 268.8 ms per slot measured on mainnet on 2026-10-05, and about 8 at
  the roughly 218 ms per slot measured there since 2026-10-09. In the 26
  "has caught up" lines of 2026-10-05 and 2026-10-06 the node was at most 3
  slots behind.
- **`dz-connect` says what the passport request did.**
  `doublezero-solana passport request-validator-access` (0.5.12, the version
  on that box) exits 0 and sends nothing when its own checks fail.
  `dz-connect` then printed "Passport access requested" and waited for a pass
  that could not come; a re-run stopped at the passport while a request was
  pending. It now reads the outcome from the CLI's output: sent only when the
  CLI prints the request's transaction; "Access request already exists" goes
  on to connect; "Errors found:" stops with nothing sent; anything else stops
  as not confirmed and names `doublezero-solana passport fetch
  --access-request` to check before a re-run.
- **A failing probe no longer ends a run before its own message.** Under
  DeePloy's error trap, a check that failed inside a command substitution
  printed a stray `[FAIL] line N`, and in some places ended the run: phase 0's
  port check when `ss` writes after `awk` has exited, phase 0 without
  `/etc/os-release` or where `ethtool -i` does not answer for the NIC, and
  phase 5 when the sync identity or a file at the real-key path cannot be
  read. Each now reaches its own message. In `file` mode an unreadable file at
  the real-key path stops phase 5 with "Could not read a pubkey from the key
  at the real-key path", and says to fix the file or move it off that path.

### Changed
- **`solana-sysctl.service` runs before `solana.service`.** It re-applies
  `21-agave-validator.conf` at boot and had no order against the validator,
  so the two could start side by side. It is ordering only: if the re-apply
  fails, the validator still starts.
- **The release notes count changes since the tree that ran on hardware.**
  `hardware-drift.sh` counted the changes to `deeploy.sh` and `lib/` since
  676be33 (2026-06-15), a lower bound for the last tree run on hardware. Its
  anchor is now 1729f1e, the commit tagged 0.1.0-rc9, which ran on the box
  above. Its comment lists what ran there and what did not.
- **The build time given is the one measured.** The README said "30-90
  min" and `docs/INSTALL.md` "30-90 minutes". On 2026-10-05 the build of
  v4.3.0-jito.0 took 664 s in phase 4 and 712 s in an `upgrade` that applied
  a private overlay, on a box with 48 threads; every run so far was on that
  hardware. Both now say about 11-12 minutes, with that condition; smaller
  machines were not measured. Code and test comments no longer carry a
  number.

### Added
- **An `offbox` mode for the staked key** (`STAKED_KEY_MODE`, asked in phase
  5). `file`, the default, is the behaviour so far. In `offbox` the keypair
  never has to be on the box: DeePloy keeps only its pubkey, checks no path for
  it, and prints the swap as commands that feed the key on stdin over ssh. In
  `dz-connect` you sign the passport message where the key lives and pass the
  signature with `--dz-signature`; the sync identity pays for the request,
  which is simulated first and sent only when the simulation passes.
  `docs/KEY-MODEL.md` lists every read of the key in `file` mode: in
  `dz-connect` it signs the passport message and the request transaction.
- **Phase 5 checks the staked pubkey against the vote account,** where it
  knows the pubkey: a vote account that names another validator identity
  on-chain is a warning. Once the staked pubkey is recorded, `verify` warns
  while the node is not on it.
- **A core dump of the validator carries no heap or stack.** The validator's
  memory holds the identity key. `solana.service` sets `LimitCORE=0` and
  `CoredumpFilter=elf-headers`: with a pipe `core_pattern` the kernel hands a
  core to the helper whatever the limit, and the filter keeps the heap and
  the stacks out of it. Measured on 2026-10-05, before this change: core limit
  0 soft, unlimited hard, and `coredump_filter` 0x33, which includes them.
  `verify` checks both on the running process. A box already installed gets
  the lines when phase 6 renders the unit again, from the next start of the
  validator.
- **`verify` reports BAM connection events** from `solana.log`, unless the MEV
  mode is relayer. In the 10 minutes up to the log's last line, or since the
  validator's start or the log's first line if later, the last event decides:
  established is ok; a loss, a failed connect or an unhealthy attempt is a
  warning. The line also counts the events, and the server's "Challenge
  expired" and "Validator is not on the leader schedule" answers. Measured on
  2026-10-05: 2507 "Challenge expired" in 68 minutes (p50 31.15 ms against a
  30 ms limit), and 845 "Validator is not on the leader schedule" since the
  validator's first start that day. Before the swap the second is expected:
  the proof is signed by the running identity.

### Known issues
- **A dry-run still prints some lines as if it had acted,** such as phase 3's
  "XFS tuning written (…) and applied" and `upgrade --dry-run`'s "Upgraded
  to …".
- **The XDP huge pages are counted once, in phase 2,** from the ring sizes at
  that time; rings changed later need a recount. One NUMA node is the only
  layout measured.
- **On a data RAID array kept as one volume, a `SOLANA_HOME` set outside
  `/mnt/data` takes the ledger off the array.** Phase 3 mounts the array at
  `/mnt/data`, then creates the ledger, accounts and snapshots under
  `SOLANA_HOME`, with no question. `deeploy.conf.example` sets
  `SOLANA_HOME="/root/solana"`, on `/`; with a data RAID array, leave it
  unset.
- **`dz-connect` reports multicast from the tunnel status, not from
  delivery.** With both BGP sessions up and `edge-solana-shreds` in the
  multicast groups, it prints "publishing shreds to edge-solana-shreds".
  Whether shreds reach the group is not checked; on the box above it was
  not measured.

### Correction to 0.1.0 through 0.1.0-rc9
Every release before this one printed in the key-swap steps, in phase 5 and in
the final summary, "No tower transfer needed: a fresh node rebuilds its vote
floor from the cluster." (`lib/start.sh:147`, and in other words
`lib/keys.sh:115`, as of 0.1.0-rc9). The key model said the same, "the safe
path for a first bring-up": in the README through 0.1.0-rc5, and in
`docs/KEY-MODEL.md:18-21` from 0.1.0-rc6. That holds for a cold bring-up only,
with the old validator stopped and the cluster's finalized slot at least 300
slots past the vote account's `lastVote`. In a hot swap the old validator
switches seconds before: its votes that have not landed are missing on the
new node, and their lockouts can be violated. Fixed in this release.

### The correction to 0.1.0-rc8, fixed
The 0.1.0-rc9 entry corrects 0.1.0-rc8: on a box whose system volume is a
RAID0 array, phase 3 could place the ledger and accounts on the system volume
without a prompt. It ends "Not fixed in this release." This release fixes it:
that path now asks for a typed `yes`, and a box laid out on data disks
refuses.

## [0.1.0-rc9] - 2026-10-05

rc8 could not install `v4.3.0-jito.0`, the jito-solana release marked Mainnet:
phase 4 stopped at the Anza CLI download. This release names the Anza CLI
release by the tag's Agave base, refuses a tag that does not have the
jito-solana form, and pins `v4.3.0-jito.0`.

Nothing in this release has been executed on hardware.

### Fixed
- **A jito tag ending in `.N` stopped phase 4.** Phase 4 installs the Anza CLI
  release named by the jito tag's Agave base. It used to strip a trailing
  `-jito`, which leaves `v4.3.0-jito.0` whole, and
  `https://release.anza.xyz/v4.3.0-jito.0/install` is a 404. Phase 4 stopped
  there, after phase 3, which on a two-NVMe layout has already formatted the
  data disks. The base of `v4.3.0-jito.0` is now `v4.3.0`. `--dry-run` returns
  before the download, so it did not show this, and it still does not check
  that the release exists. This is the install path; `upgrade` does not install
  the Anza CLI.

### Changed
- **A tag that does not have the jito-solana form is refused, in `install` and
  in `upgrade`,** before it is recorded or anything is built. The form is
  `vMAJOR.MINOR.PATCH[-alpha.N|-beta.N|-rc.N]-jito[.N]`. A tag without the
  `-jito` suffix used to be only warned about, and the same warning fired on
  `v4.3.0-jito.0`. The jito-solana repository carries bare Agave tags such as
  `v4.3.0`. Such a tag clears DeePloy's version floor on its numbers, and
  Agave's `validator/src` at `v4.3.0` defines none of the Jito-only flags
  DeePloy writes into `validator.sh`: `--block-engine-url`, `--relayer-url` or
  `--bam-url`, the tip and merkle-root flags, `--commission-bps` and
  `--shred-receiver-address`. On a box whose recorded tag has another form,
  `upgrade` now refuses a bare Enter at the tag prompt, where it used to warn
  and rebuild.
- **Pinned client: `v4.2.1-jito` → `v4.3.0-jito.0`,** the latest jito-solana
  release marked Mainnet, in `deeploy.conf.example` and `docs/INSTALL.md`, and
  as the example in the tag prompt of phase 4.
- **`--limit-ledger-size` is deprecated in 4.3.** Per the `v4.3.0-jito.0`
  source, the flag is hidden from `--help` and reported once as a warning at
  startup; its default (200,000,000 shreds) and minimum (50,000,000) are
  unchanged. DeePloy keeps passing it because `--limit-blockstore-size` does
  not exist in `v4.2.0-jito`, the oldest client DeePloy supports. Not yet
  observed on hardware.

### Known issues
- **The tag is still checked in phase 4,** after phase 3 has formatted the data
  disks on a two-NVMe layout. A tag of the wrong form now stops there with a
  refusal. A tag of the right form that does not exist still stops at the
  Anza CLI download or at the jito-solana checkout.

### Correction to 0.1.0-rc8
The 0.1.0-rc8 entry says "A box laid out on data disks never falls back to the
system disk." and "If the recorded layout is `two-nvme` or `raid-volume` and no
eligible data disk is visible, the run refuses and changes nothing." Phase 3
reaches that refusal only when `/proc/mdstat` lists neither a RAID0 array nor
an array that the system is not on and whose members are all NVMe. It asks
about the second kind first (`lib/disk.sh:377-378`). When there is none and no
data disk is eligible, it uses the first RAID0 array listed as a single volume
(`:382-384`), in the branch before the refusal (`:385-396`), and that array can
be the one the system itself is on (`:170`). In that case the ledger and
accounts are placed under `/root/solana` on the system volume (`:360-363`,
`:540-550`), with a warning and no prompt. Only a box whose system volume is a
RAID0 array can be affected. Line numbers are as of 0.1.0-rc8; `lib/disk.sh` is
unchanged in this release. Not fixed in this release.

## [0.1.0-rc8] - 2026-09-23

One check rc7 added refused too much, and one check that was never there let
an install destroy data. Both were found by reading the code, not by a box
failing.

Nothing in this release has been executed on hardware.

### Fixed
- **Phase 0 no longer demands packages phase 1 can install.** It refused to
  start without `mdadm`, `mkfs.xfs`, `setcap` or `getcap`. Phase 3 does need
  `mdadm` and `mkfs.xfs` after the disks are erased and phase 4 needs
  `setcap`/`getcap`, but phase 1 runs first and installs the base packages, so
  it could have installed all of them — and `mdadm` was required even on a box
  whose data disks are not in an array. Phase 1 now installs `xfsprogs`,
  `mdadm` and `libcap2-bin`. The assertion stays; what changed is when absence
  is a refusal. Before phase 1 has run it is expected and the run continues,
  naming what phase 1 will install. Once phase 1 is marked done it means the
  install did not happen, and the refusal returns pointing at
  `install --only 1`, which covers a resume whose phase 1 was completed by a
  version that did not carry these packages.
- **A mounted data disk is refused at three points, not unmounted at one.** An
  NVMe that passed the other checks — at least 400 GB, not part of a data
  array — and was mounted anywhere other than `/`, `/boot`, `/boot/efi`, swap
  or the filesystem holding the checkout was offered for erasure; phase 3
  printed a warning just before the confirmation prompt and, on `yes`,
  unmounted it and erased it. A warning that arrives in the same breath as the
  prompt is not a gate. The menu does not offer such a disk, the backstop that
  validates a disk named in a config file refuses it, and the erase itself
  refuses a disk that is mounted, where the automatic `umount` used to stand.
  `--yes` answers none of them: the menu does not ask, and the other two are
  failures rather than prompts. This is older than rc7 and rc7 did not touch
  it — `_disk_wipe_report`, `_disk_umount_if_mounted`, `_disk_subtree_has_system`
  and `_disk_two_nvme` are byte-identical in rc2, rc3, rc5, rc6 and rc7.
- **A re-run is recognised before any disk is classified.** "Which disk may be
  erased?" and "is this our own box again?" are different questions, and
  answering the first one first was wrong. If `/mnt/accounts` and `/mnt/ledger`
  are both mounted, the devices are taken from those mounts — each must be a
  whole non-system NVMe carrying XFS, and the two must differ — the layout is
  adopted, and nothing is classified, offered or erased. One mounted without
  the other, a partition, a bind mount, the wrong filesystem or both on one
  device each refuse with the reason rather than guessing.
- **A re-run can no longer cross the two mount points in `/etc/fstab`.** This
  one reached real releases. `_disk_finalize_two_nvme` writes fstab keyed by
  MOUNT POINT, so `ensure_line` replaces that mount's line with whatever disk
  the menu answer named. A re-run asked the menu again, and answering in the
  opposite order left `/mnt/accounts` carrying the ledger's UUID and
  `/mnt/ledger` the accounts UUID — to take effect at the next boot, on
  filesystems that were never erased. Measured on a fixture. Taking each device
  from the mount it is actually on cannot produce it.
- **A box laid out on data disks never falls back to the system disk.** The
  emergency layout writes no filesystem, but it rewrites `solana_home`,
  `ledger_path`, `snapshots_path` and `accounts_path` through
  `_disk_record_paths`, so a validator would come back pointed at
  `/root/solana` with its real ledger on a disk nothing references. If the
  recorded layout is `two-nvme` or `raid-volume` and no eligible data disk is
  visible, the run refuses and changes nothing. A first install, and a box
  already recorded as emergency, are unaffected.

### Added
- **Every release page states how much of it has never been on hardware, and
  the figure is computed.** `hardware-drift.sh` reports the files and lines
  changed in `deeploy.sh` and `lib/` since the last tree known to have run on
  metal, naming the commit it measures from and its date, and saying that the
  commit is a lower bound rather than the run itself. The release workflow
  refuses to compose notes if the figure cannot be produced.
- **Every version literal a stranger can act on is checked on every push.** The
  README's install commands, `get-deeploy.sh` (including the usage examples in
  its header) and the worker's default must all equal `v$DEEPLOY_VERSION`. The
  same comparison existed, but only in steps that run on a tag — after the
  irreversible move. The worker's default is read by running the module, not by
  grepping it. Its error-message example had been naming `v0.1.0-rc6` for two
  releases; the new suite found it on its first run.
- **Two known limitations that were true and unlisted** are in the README: the
  build fetches and executes rustup-init and the anza installer, clones
  jito-solana at a tag that can move and the XDP helper with no pin at all, all
  as root and without checking a checksum or a signature; and
  `upgrade --rollback` does not reach the staked-identity guard.

### Changed
- **The test aggregator could finish green having measured nothing.** Its guard
  for a suite that never reported was keyed on `grep` returning empty, and an
  inverted `grep` never returns empty. The result line is now found and parsed
  by bash itself, and a run that ends green with zero assertions is refused.
- **CI enumerates what it checks from `git ls-files`** rather than from a
  hand-written list of paths, and every checkout fetches the full history
  because the suites now measure against it.

### Development note
The mounted-disk refusal was first written to apply before the re-run was
recognised, which made a re-run of an already-installed box fall through to
the emergency layout. That was caught on `main` and fixed before this
release; no published release ever carried it.

## [0.1.0-rc7] - 2026-09-21

`deeploy.sh` had never carried its executable bit. `git archive` packs tracked
files and preserves index modes, so every release tarball unpacked it 100644 and
the README's own first command after `cd` gave `Permission denied`. That was the
mild half. The install writes a systemd unit whose `ExecStart=` is that same
path, `systemctl enable` does not look at the bit, and the failure therefore
lands at the reboot as `status=203/EXEC` — after the disks have been erased and
after the 30-90 minute build. The June hardware runs completed, so the bit was
set by hand on those boxes and never recorded.

Fixing the bit took one commit. The rest of this release is the question that
followed it: what else does the install depend on that nothing checks, and which
of those failures land after the point of no return.

### Added
- **Tools the install needs after the disks are erased are asserted in phase 0.**
  `mkfs.xfs` was invoked one line after `blkdiscard`, came in no package DeePloy
  installs, and was verified nowhere; a box without `xfsprogs` lost both data
  disks and then died on "command not found". The list is derived, not
  remembered: CI re-derives it from the `run()` call sites in every module at or
  after the point of no return and fails when it differs. It also asserts the
  phase ordering the two subtractions rest on, rather than assuming it.
- **The disk holding the checkout is never offered as a wipe target.** A clone
  onto a spare data NVMe passed every filter — not a system disk, is NVMe, over
  the size floor — and phase 3 would have erased the installer mid-run. Resolved
  the way system disks already were, by mount point through `lsblk` holders, so
  RAID and LVM come for free. Every way of not knowing is a refusal: no
  `findmnt`, no answer, or no `DEEPLOY_DIR` each stop the run.
- **The generated `grub.cfg` is read back before any reboot is armed.**
  `grub-mkconfig` sources `/etc/default/grub.d/*.cfg` after `/etc/default/grub`,
  so a drop-in that assigns `GRUB_CMDLINE_LINUX_DEFAULT` replaces the CPU
  isolation DeePloy just wrote while `update-grub` still exits 0. Phase 0 warns
  about such drop-ins, naming the ones on your box; phase 2 refuses if the
  isolation is not in the generated file. Not finding a `grub.cfg` is also a
  refusal — the path depends on BIOS or EFI, so an empty search is an unanswered
  question, not a check that does not apply.
- **A non-executable entry point is refused twice.** In phase 0, where the
  question costs nothing, and again at the reboot boundary, because the bit can
  be lost between them. Neither replaces the gates: those read this repository
  and cannot see a checkout someone unpacked with a umask of their own.
- **Gates that carry the controls proving they can go red.** Every
  documented `./x.sh` must be executable. Every `ExecStart=` that points into the
  checkout must name an executable file, with the claim that the others are
  generated at 0755 asserted rather than written down. And every in-page link
  must point at a heading that exists — which the removal of this release's own
  known-issue section would otherwise have broken silently.

### Changed
- **The root-execution surface is the whole surface.** The checkout check asked
  about the directory and `deeploy.sh`; the boot-time unit runs `deeploy.sh` as
  root and `deeploy.sh` sources every module first. A writable `lib/disk.sh` was
  the same root-persistence vector, one directory down. Globbed, never listed.
- **The README test badge is derived.** It had drifted to 19 against 20 suites on
  disk. A suite counts the files now — the first version of that check lived in
  the workflow, pulled every digit out of `tests-22%20suites`, found the 20
  inside the encoded space, and went red on a badge that was correct.

### Fixed
- `deeploy.sh` is `100755` in the index, so the tarball ships it executable.

## [0.1.0-rc6] - 2026-09-18

Packaging and presentation. The deployment logic, the gates around destructive
steps and the key model are untouched: the tree that deploys is the tree rc5
shipped. What changed is how you get it, how you check what you got, and how
much of the front page you have to read before you know what this does.

### Added
- **`get-deeploy.sh` and a one-command install.** It fetches the pinned release,
  checks the tarball against its `SHA256SUMS`, unpacks, hands the checkout to
  root, and stops. It never runs `deeploy.sh`. Two places a bootstrap is usually
  unsafe are closed: no hash tool means it refuses rather than skipping, and
  `DEEPLOY_INSTALL_TAG` is validated in the script and not only in the route
  that serves it.
- **`worker/index.mjs` and `wrangler.toml`** — the `zim.one/deeploy` endpoint as
  files rather than dashboard clicks. The worker holds no install logic: it
  serves `get-deeploy.sh` from this repository at the tag in the URL and
  prepends one line pinning the version, so the one-liner and the file you read
  are provably the same bytes.
- **`tests/test_bootstrap.sh` and `tests/test_worker.sh`** — 19 suites now. The
  bootstrap suite mocks with executable stubs on a restricted PATH, because the
  subject is a separate `sh` process and a shell function does not cross that
  boundary. `test_worker.sh` requires node and fails without it instead of
  reporting a skip.
- **`docs/`** — six files carved out of the README, moved byte for byte.
- **`.github/` templates and `CODEOWNERS`.** The PR checklist asks for a test
  that fails on the old code, a truthful `--dry-run`, no real identifiers,
  destructive behaviour unchanged or declared, the corrected claim grepped
  across the tree, and which platform the gate was run on.
- **Release notes that verify two different things.** The tarball against its
  manifest catches a damaged download; `get-deeploy.sh` against the digest
  published in the notes is the one check that speaks to provenance, because the
  bootstrap arrives over a different channel. That digest is computed by the
  workflow, never typed.
- **Four new CI gates**, each replacing something that was previously a line in
  a checklist: the bootstrap's default tag must equal the tag being released,
  the worker's default tag must too (determined by importing and running the
  worker, not by grepping its source), the tag must match the pattern both
  consumers accept, and the README must not link a file `git archive` will not
  ship.

### Fixed
- **Three false claims on the README front page.** "Nothing of DeePloy runs
  afterwards" — five units of its own run at every boot, and
  `deeploy-resume.service` is left enabled after a manual `install --resume`.
  "It does read the keypair file, twice" — five reads across three commands.
  "What you need: validator-grade hardware" — the numbers exist and describe
  what this was proven on, not a minimum.
- **Every hand-maintained count.** The test badge carried `1117 across 17
  suites` and was wrong five times inside this batch alone; it carries the suite
  count now. The same number lived in the README feature list and in the CI job
  name. The verify section's `# 44 files` is gone, replaced by what the reader
  is actually looking for in that listing.
- **Release notes no longer call a published release a draft.** The word was
  left over from when the workflow always created one. It is derived from the
  tag now, so a fixed "Release candidate" cannot become the same lie one version
  later.
- **`get-deeploy.sh` pins `LC_ALL=C`.** Bracket ranges are resolved by collation,
  so under bash 3.2 in a UTF-8 locale an accented character passed the tag check
  that guards a string bound for a URL.
- **The worker copies bytes, not text.** `Response.text()` strips a BOM and
  turns invalid bytes into U+FFFD, silently, into a body that is piped into a
  shell. It also reads the body inside the try, validates the path before
  redirecting, and logs the reason for a 502.
- **`mkbin` refuses to build a sandbox it cannot build correctly** — a tool that
  is missing, or a name that resolves to a builtin rather than a path, now fails
  the suite instead of producing a PATH quietly short one tool.

### Conventions
- The rule "grep the whole tree when you correct a claim" now says where it
  stops. CHANGELOG entries record what was true at a point in time; editing one
  into agreement with the present destroys the only question it answers.

### Notes
- The `zim.one/deeploy` worker is deployed after the tag, not before. It serves
  `get-deeploy.sh` by tag, so until the tag exists there is nothing to serve and
  debugging runs against an absent file.
- Green on one platform is not green. A sandbox PATH without `gzip` passed on
  macOS and failed on ubuntu, because `tar -xzf` is one process under BSD tar
  and two under GNU tar.

## [0.1.0-rc5] - 2026-09-16

The public-release cut: the front page, the honest limitations list, and the
release machinery needed to publish an artifact anyone can verify. No change to
the deployment logic — the tree that ships is the tree rc3 tested.

### Added
- **README front page for a public repository** — a centered header with status
  badges (CI, test count, `shellcheck`, release-candidate status, latest
  release, licence) and a "What it does" list, so the first screen answers what
  this is and whether it is maintained.
- **"Verify what you downloaded"** — how to check a release tarball
  (`sha256sum -c`, `tar tzf`), what is pinned in the supply chain (actions by
  commit SHA, `shellcheck` 0.11.0 sha256-verified, a secret scan over the full
  history), and the caveat that a checksum proves integrity, not provenance.
- **"Status & known limitations"** — what is *not* proven: the 4.2 client bump
  has not run on metal, `upgrade` is beta, `dz-connect` hands a keypair path to
  a third-party binary DeePloy does not pin, disk eligibility is validated on a
  limited set of layouts, the `mlx5` IRQ map is static, no warranty. It is
  placed where someone about to run this as root will see it.
- **`workflow_dispatch` on the release workflow.** A tagged release can be
  rebuilt without deleting and re-pushing its tag. The tag comes in as an
  input, the tree is checked out from that tag, and the version gate still
  decides whether the build may proceed — so a rebuild cannot attach one tag's
  tarball to another tag's release. A release that is already published is
  refused outright.

### Fixed
- **CONTRIBUTING no longer claims tags are GPG-signed.** They are annotated and
  unsigned; the README now says so plainly, and the two documents would
  otherwise have contradicted each other in public with the wrong one making
  the stronger promise. Signing remains a separate, later task.
- The README test-count badge is recorded as hand-maintained, so a change in
  suite or assertion counts updates it in the same commit instead of drifting
  silently.
- **One honest staked-key claim everywhere it is made.** Four places said
  DeePloy "will not touch" / "never touches" / "never reads" the staked key —
  the README front page, the `step()` banner in `keys.sh` one line above an
  already-corrected `warn()`, the swap banner in `start.sh`, and the `keys.sh`
  module header, which denied reading the key 87 lines above the code that
  reads it. It does read that file, locally and read-only, in exactly two
  places: to derive the public key, and to sign one DoubleZero passport
  message. All four now say that.
- **The hardware claim is dated instead of implied.** The status section said
  the full cycle "has been proven end to end on two production boxes" and then
  named the 4.2 bump as the one thing unvalidated — which reads as "everything
  else is metal-proven". The run was in June 2026; nothing since, this revision
  included, has been executed on hardware, and the 4.2 bullet is now the
  sharpest instance of that rather than the sole exception.
- **The private-overlay paragraph described the previous release.** rc3 made a
  present-but-inapplicable overlay a hard stop and listed it as breaking; the
  README still promised a warning and a vanilla build. An operator with a
  private patch was planning against behaviour that no longer existed.
- **Two retracted claims that had survived elsewhere**: CONTRIBUTING still
  carried "gzip is not byte-reproducible" after the workflow had retracted it,
  and the release workflow header claimed a "FULL CI gate" it does not run
  (the secret scan lives in `ci.yml`, which the same tag push triggers).
- **README precision pass**: `tar tzf` printed 49 lines beside a comment
  claiming 44; the security-contact line pointed at an address `SECURITY.md`
  does not contain; "a pinned tag" was the shipped config's pin rather than
  anything the code enforces (a floor is); and "no daemons" became what it
  actually means — DeePloy leaves nothing of its own running.

### Conventions
- Commits in this repository carry **no `Co-Authored-By` trailers**, and
  correcting a claim means grepping the whole tree for it rather than the file
  it was noticed in. Both are recorded in `CONTRIBUTING.md`; the second is the
  defect this repository has repeated most often.

### Notes
- This repository's history was rewritten before publication to remove operational
  identifiers from test fixtures. No functional code was changed: the published
  tree is the tree that was tested.

## [0.1.0-rc3] - 2026-08-17

Client version bump to `v4.2.1-jito`, and the compatibility work that bump
forces. Not yet hardware-validated.

### Breaking
- **The minimum supported client is now `v4.2.0-jito`.** Anything older is
  refused at three points — the build (phase 4), `deeploy upgrade`, and the
  phase-6 render — instead of failing at validator start after a 30-90 minute
  build. If your `deeploy.conf` pins an older tag (e.g. `v4.0.0-jito`), the
  install now stops in phase 4 with an explicit message. On a box already
  running an older client: run `deeploy upgrade` to `v4.2.0-jito` or newer,
  then regenerate `validator.sh` (`deeploy install --only 6`).
  The floor is not a preference — the rendered flags below do not exist earlier.
- **A private overlay that does not apply is now a hard stop, not a warning.**
  Previously a patch broken by tag drift was skipped with a warning and the
  build continued VANILLA, producing a binary the operator believed was patched.
  Either update the patch for the new tag, or move it out of the overlay
  directory to build vanilla on purpose. No overlay at all is unchanged: that is
  the normal public path and stays silent.

### Changed
- Pinned client: `v4.0.0-jito` → **`v4.2.1-jito`** (Agave 4.2 is the
  mainnet-recommended line; the 4.2 feature activation has landed).
- The generated `validator.sh` now **always states the XDP decision** —
  `--xdp-cpu-cores` (+ `--xdp-zero-copy`), or `--no-xdp`. Agave 4.2.0 inverted
  the default from opt-in to opt-out, so emitting nothing no longer means
  "disabled": it would silently enable XDP on a box where DeePloy decided
  against it.
- Current flag spellings replace the deprecated `experimental-*` ones:
  `--poh-pinned-cpu-core`, `--xdp-cpu-cores`, `--xdp-zero-copy`. The old names
  still work in 4.2.x but are slated for removal in 4.3.
- `JITO_TAG` is now parsed and validated (`vMAJOR.MINOR.PATCH`); values like
  `latest` or `v4.2` used to be substituted straight into the anza CLI URL.

## [0.1.0-rc2] - 2026-07-02

Server-free hardening: resume reliability, key-invariant enforcement, SSH/GRUB
read-write coherence, and the release mechanics for the public flip. The last
static batch before the next hardware run.

### Security
- The DoubleZero ID migration now **refuses to install the staked validator
  keypair** (pubkey comparison on both copy paths) — closing the one code path
  where the tool itself could duplicate staked key material or register the
  staked pubkey as a DZ ID on-chain.
- The two env-only render vectors are gated fail-closed before they land in
  systemd units: `SOLANA_METRICS_CONFIG` (no shell/unit metacharacters) and
  `DZ_ENV` (strict `mainnet-beta|testnet|devnet` enum).
- The post-reboot resume unit refuses a non-root-owned or group/world-writable
  checkout (a boot-time root-persistence vector) and quotes its ExecStart path.
- Test fixtures use synthetic identifiers (throwaway base58 ids, RFC 5737
  TEST-NET IPs); the internal ops journal (HANDOFF.md) is no longer tracked.
- The private-overlay directory is anchored to the checkout — a run started
  from any other cwd used to silently miss it and build vanilla — and
  `**/mostly_confirmed_threshold` is git-ignored anywhere in the tree.

### Reliability
- A failed DoubleZero restore can no longer kill the post-reboot resume
  service before the validator starts: `fail`/exit inside `dz_resume` is
  isolated in a subshell — warn and continue to phase 8 (the staked node must
  come up unattended even if the tunnel does not).
- `--only` validates its phase (0-8): an unmatched value used to run nothing
  and still print the success banner. `--only`/`--config` without a value fail
  cleanly, and the generated validator.sh header now advertises the runnable
  `install --only 6` form.
- sshd port handling is read/write coherent: the effective port(s) are read
  via `sshd -T` (which sees `sshd_config.d` Include drop-ins) with a file-parse
  fallback; the write leaves exactly ONE `Port` directive; multiple effective
  ports hit an explicit typed-`yes` gate (ignores `--yes`) before any change,
  and the firewall opens every port sshd will actually listen on.
- The SSH verify-or-rollback listener check now requires the listener to BE
  sshd when process info is readable — any daemon parked on the port used to
  pass the check. Port-only fallback when `-p` yields nothing; still
  fail-closed when `ss` is absent.
- GRUB cmdline read/write symmetry: both quote styles are parsed (single-quoted
  provider values used to lose `console=...`), and duplicate
  `GRUB_CMDLINE_LINUX_DEFAULT` lines collapse to one on write.
- The boot sysctl unit runs `sysctl -e -p`: kernels without
  `net.ipv4.tcp_low_latency` (removed in 4.14) or the `westwood` module no
  longer fail the unit on every boot.
- A malformed config now applies **nothing** (atomic parse-then-commit) — the
  "ignoring malformed config" message is finally true.
- `COMMISSION_BPS` is bounded 0-10000 (new `bps` type) at the prompt, the
  config parser, and the render gate.
- `state_set` writes atomically (temp file + rename — a mid-write kill can no
  longer truncate a state entry); the fail2ban sshd jail follows the realized
  SSH port via a `jail.d` drop-in (never clobbering an operator-owned
  jail.local); a missing data mount now fails the phase-8 free-space precheck
  closed (warn + 0 GB) instead of silently skipping it.
- A run lock (`flock`, auto-released on exit) serializes mutating commands: a
  second concurrent `install`/`upgrade`/`import`/`dz-connect` fails fast
  naming the holder; `verify`/`export`/`--dry-run` bypass.
- `performance-tweaks.service` is ordered `Before=solana.service`.

### Tests / CI / Release
- Destructive-path coverage: negative eligibility on an OS-on-NVMe topology
  (the mutation-testing escapee — the system-mount filter now has independent
  negative coverage), the raid-volume destructive path, `require_yes` ignoring
  `--yes`, the preflight hard gate, the `_load_config` trust split, the
  `--only 8` isolation gate driven through the real `start_run`, and an
  `_upgrade_fetch_tags` release-JSON fixture. Suite 843 → 1016.
- CI: least-privilege `permissions`, concurrency cancellation, timeouts, the
  checkout action pinned to a full commit SHA, and a pinned + sha256-verified
  gitleaks full-history secret scan.
- Release mechanics: SECURITY.md (private disclosure, scope, supported
  versions), CONTRIBUTING.md (the gate, per-finding commits, signed tags), and
  a tag-triggered release workflow that re-runs the full gate, builds
  `deeploy-<tag>.tar.gz` + `SHA256SUMS` (the README's verification step now has
  a producer), and creates a draft release. CI asserts the tag matches
  `DEEPLOY_VERSION`, and the integration test derives its version pin from the
  source instead of hardcoding it.

## [0.1.0-rc1] - 2026-06-25

Security & release-hardening pass — the config-execution cluster + safe-static
batch, on top of the audit Sprint-1 + F-series work.

### Security
- **S2** — config files are parsed, never `source`d, at BOTH load sites: a poisoned
  deeploy.conf / `--config` can no longer execute as root. Typed whitelist validates
  every key by type.
- **X1** — the generated `validator.sh` validates + quotes every interpolated value;
  no shell injection via config/state into the root-run start script.
- **X4** — the DoubleZero passport signature is redacted from logs.
- **S3** — restrictive files (the 0600 config) are created private from birth (umask),
  closing a world-readable TOCTOU window.

### Reliability
- **X5** — the SSH-listener verify fails closed when `ss` is unavailable (no silent
  lockout risk on the port change).
- **R9** — removed a module-scope `SOLANA_BIN` pre-seed that shadowed the
  $HOME-independent resolution.
- Fixed a `BASH_REMATCH` clobber in the portrange validator under `set -u`.

### Docs & UX
- Corrected the staked-key safety wording: the key is read read-only to derive its
  pubkey and to sign one DoubleZero passport message — never generated, copied, moved,
  or transmitted. Runnable recovery footer; accurate phase-7 description;
  `--rescore`/`--rollback` documented; `--net-test` wired.

### Tests / CI
- Suite 757 → 843. Added GitHub Actions CI (bash -n + shellcheck + 17 suites).

**Not yet hardware-validated at this HEAD** (pending an on-box run): X2 (disk
eligibility of non-OS mounts), R5/H2 (mount-safety), R2 (bnxt XDP gate), and the
`upgrade` subcommand.

## [0.1.0] - 2026-05-31

First tagged version: an interactive, idempotent installer that deploys, tunes,
and upgrades an Agave + Jito-BAM Solana mainnet validator on a fresh EPYC box to
`catchup 0`, ready for a manual staked-key swap.

### Fixed (real-box, final-run round)
- **Phase 8 start is idempotent — never restarts a running node.** Two paths
  reach Phase 8 (the post-reboot resume service AND a manual `install --resume`);
  the old unconditional `systemctl restart solana` restarted an already-running
  node mid-snapshot-download, throwing away progress (the operator lost ~20%).
  Now `start_enable_service` ADOPTS an already-running validator (systemd active
  + a live `agave-validator` process) and only `systemctl start`s if it isn't
  running — "ensure running", not "restart".
- **Printed commands are runnable.** Summaries/pointers said `deeploy dz-connect`
  / `deeploy export` (incl. the generated `deeploy.conf` header), but there is no
  `deeploy` in PATH. New `DEEPLOY_CMD` (= the absolute `$DEEPLOY_SELF` on a real
  run, else `./deeploy.sh`) is used in all operator-facing text.
- **The old-server gate tolerates dirty input.** Surrounding whitespace no longer
  aborts `dz-connect`: the gate trims, matches the WHOLE trimmed reply strictly
  (y/yes → proceed, n/no/empty → fail), and RE-PROMPTS on anything else
  ("Please answer y or n") instead of failing. It deliberately does NOT take "the
  last token of a phrase" — a conflict-safety gate must never auto-proceed on an
  ambiguous multi-word answer like "maybe y". Still ignores `--yes` (safety
  gate) and still fails non-interactively.
- **`doublezero latency` shows only the nearest devices.** The full table is
  ~150 rows; the display now prints the top `DZ_LATENCY_TOPN` (default 8) by
  lowest avg latency, then the nearest-device line.
- **`doublezero status` polls until BOTH tunnels are up.** The Multicast BGP
  session (`doublezero1`) can lag IBRL's (`doublezero0`); the status display now
  polls up to ~3 min for both to reach "BGP Session Up" instead of snapshotting
  once right after connect, and warns specifically if multicast is still pending.

### Changed
- **DoubleZero work is placed by what it needs.** Principle: the post-swap step
  (`dz-connect`) is MINIMAL — only what genuinely requires the staked key + a
  running node. Everything staked-key-independent happens early, gated on a single
  `dz_enabled` decision:
  - **Phase 1** (with the base system): the single VISIBLE "Enable DoubleZero?"
    prompt (records `dz_enabled` — fixes the earlier invisible redirected prompt),
    package install (`doublezero`+`doublezero-solana`, testnet→mainnet repo swap),
    `-env mainnet-beta` (+metrics, enabled on boot), and ALL firewall in one place
    (core ufw + DZ GRE/BGP/**44880**).
  - **Phase 5** (Keys): a SOFT DZ-ID presence check/reminder — NON-blocking (a
    reboot + staked-key swap come before connect, so there's a window to place it).
  - **Phase 6**: the 2nd shred-receiver address (`233.84.178.1:7733`) is added to
    `validator.sh` iff `dz_enabled` — read from state, no prompt.
  - **Reboot gate**: an early, informational old-server-disconnect reminder.
  - **Phase 7** (install): a no-op pointer to `dz-connect` (prepare already done).
  - **`dz-connect`** (manual, post-swap): HARD DZ-ID migration (mkdir + install to
    `~/.config/doublezero/id.json` + validate) → poll `passport find-validator`
    until in the leader schedule → BLOCKING old-server gate → passport
    prepare/sign/request (Path 1, primary only; the one intentional staked-key
    read) → `connect ibrl` → `connect multicast` (no validator restart — the shred
    address is already in `validator.sh`, live) → two verification displays:
    `doublezero latency` (highlights the nearest device by lowest Avg) and
    `doublezero status` (parses both tunnels, IBRL `doublezero0` + Multicast
    `doublezero1`, and confirms "BGP Session Up" + `P:edge-solana-shreds`).
  `dz-connect`'s guard is `dz_enabled` + binaries actually installed
  (`command -v doublezero`/`doublezero-solana`) + staked-key present — the direct
  binaries-check replaces the retired `dz_prepared` flag (which used to imply
  installation). `dz_resume` is gated on `dz_connected` (no-op until connect ran).
  `dz-finalize` remains a back-compat alias for `dz-connect`. Passport requires
  the validator in gossip + the leader schedule — only true after the manual
  staked-key swap, which is why connect is a separate manual step. Old-server
  reminders (the same DZ ID can't be live on two machines): the informational
  heads-up (reboot gate) + the BLOCKING gate in `dz-connect` before connect
  (ignores `--yes`; fails clearly non-interactively). DeePloy runs no local
  `doublezero disconnect` (a no-op on a fresh box; the disconnect that matters is
  on the old server, which DeePloy can only remind about).

### Fixed
- **DoubleZero is now an interactive prompt, not a silent skip.** It was gated on
  a `DZ_ENABLED` default of `false` overridable only via env/config — an
  interactive operator who left the config alone got no DZ and no question. The
  single "Enable DoubleZero?" prompt (Phase 1, default N) now asks when
  `DZ_ENABLED` isn't explicitly set; env/config still override; `--yes` does NOT
  auto-enable (a tunnel + possible key migration is never set up unattended). The
  decision is recorded to state so later phases read it and the post-reboot resume
  never re-prompts. The single `dz_enabled` decision drives multicast too (no
  separate multicast prompt). (Also fixed a latent bug: the summary pointer keyed
  on `dz_multicast` instead of `dz_enabled`.)
- **Single throwaway identity (was two).** Phase 5 generated both `mvkfake` (the
  sync `--identity`) and a separate `unstaked-identity.json`. Collapsed to ONE
  key — `unstaked-identity.json`, which the node syncs under and which doubles as
  the failover safe-harbor. State var is `sync_identity` (role-based);
  `validator.sh --identity` points to it; the `fake != unstaked` check is gone
  while `vote != identity` and `staked != sync` remain. The `deeploy.conf` key
  stays `UNSTAKED_KEYPAIR` (matches the file name).
- **`solana config` prints once.** `keys_config_cli` made two `config set` calls
  (url, then keypair), each echoing the full config block. Combined into one.
- **DoubleZero ID is always migrated, never generated.** The DZ ID is shared
  across the operator's cluster, so DeePloy never creates one — the operator
  places their existing key. Phase 5 does a SOFT presence check (place it at
  `/root/solana/dz-keypair.json`, or give a path to copy; warns but does NOT block
  — there's a reboot + staked-key swap before connect). `dz-connect` does the HARD
  migration: it installs the key to `~/.config/doublezero/id.json` and validates
  it with `doublezero address`, re-prompting in a loop until a valid key is
  present; a non-interactive run with no key fails with a clear pointer instead of
  hanging. (Earlier drafts had a `DZ_KEY_MODE=migration|fresh` prompt with a
  generate-fresh branch — removed; there is no fresh-generate path.)
- **Environment under systemd is now resolved explicitly (cargo PATH + `$HOME`).**
  Two bugs of one class — env vars present interactively but absent under systemd:
  - *cargo PATH:* `rustup` installs `cargo`/`rustc` to `~/.cargo/bin`; Phase 4
    sourced `~/.cargo/env` only in its own context, so Phase 6's bnxt XDP
    self-check hit `cargo: command not found` (and on `--resume`, Phase 4 is
    skipped, so nothing put it on PATH). New shared `ensure_cargo_env` sources the
    env and puts `~/.cargo/bin` on PATH exactly once; the toolchain build and the
    nic XDP test both call it. The XDP test fails cleanly (`return 1`,
    do-not-start) if cargo is genuinely absent.
  - *empty `$HOME`:* the systemd resume service starts with an empty environment,
    so `SOLANA_BIN="$HOME/.local/..."` collapsed to `/.local/...` and Phase 8's
    catchup-verify loop ran a non-existent path. The resume service unit now sets
    `Environment=HOME=/root` and a full `PATH` (incl. `/root/.cargo/bin`), and
    `SOLANA_BIN` is resolved `$HOME`-free via shared `deeploy_solana_bin` (explicit
    > state-recorded `solana_bin` > `/root` default) in start/verify/keys/
    doublezero/upgrade. `toolchain_install_release` records the absolute bin path
    to state. (The generated `wait_and_pin_poh.sh` already baked an absolute path
    at generation time, so PoH pinning was unaffected.)
- **XFS sysctl no longer aborts Phase 2 on a fresh box.** `fs.xfs.xfssyncd_centisecs`
  was in Phase 2's `/etc/sysctl.d/21-agave-validator.conf`, but `/proc/sys/fs/xfs/`
  doesn't exist until an XFS filesystem is mounted — so `sysctl -p` returned
  non-zero and, under `set -Eeuo pipefail`, aborted the install before Phase 3.
  The XFS tuning now lives in Phase 3 (`disk.sh`), applied after `mkfs.xfs`, via a
  dedicated `/etc/sysctl.d/22-agave-xfs.conf` plus a `modules-load.d` xfs preload
  so it re-applies on every boot (the isolation reboot would otherwise drop a live
  value, and `systemd-sysctl` runs before fstab mounts). Phase 2's sysctl file now
  holds only always-valid kernel/net/vm keys. Belt-and-suspenders: all sysctl
  drop-ins are now applied key-by-key (`apply_sysctl_file`) so any not-yet-present
  key warns and is skipped instead of failing the run.
- **Phase 3 no longer treats system disks as wipe candidates.** System-disk
  detection is now by mount and resolves RAID/LVM to physical members: a disk is
  a *system* disk if anything in its block subtree carries `/`, `/boot`,
  `/boot/efi`, or swap — including through an `md`/LVM holder. Previously a root
  on `/dev/md0` was reduced to the string `"md"`, so the real RAID members (e.g.
  `sda`/`sdb`) slipped through as data candidates and could be proposed for
  erasure. (`require_yes` still blocked the actual wipe, but the proposal itself
  was wrong.)
- **Preflight RAID warning corrected.** A software-RAID *system* volume is now
  reported as normal (its members are excluded; the data disks are the separate
  NVMe) instead of the misleading "Phase 3 will use a single-volume root
  layout". A RAID on non-system disks is reported as what Phase 3 actually does.
  The data-disk count is now RAID-aware and reflects eligible NVMe.

### Changed
- **accounts/ledger candidates must be NVMe.** SATA/SAS disks are shown in the
  storage table for transparency but marked not-eligible and are not selectable
  (random I/O can't sustain a mainnet validator). Two independent filters —
  system-mount AND device-type — so a system disk cannot slip through even if
  RAID detection missed it.
- **Disk picking is a numbered menu** over eligible NVMe instead of free-form
  `/dev/...` entry, so system and non-NVMe disks can't be typed in.
  `_disk_assert_eligible` (not-root + not-system + NVMe) is enforced as a
  backstop even for `--config`-provided paths.
- **Placement strategy, by priority:** ≥2 eligible NVMe → separate
  accounts/ledger volumes; else an existing RAID0 → single shared volume on that
  array (never creates one); else an *emergency* single-disk layout with a loud
  "not recommended for mainnet" warning. If two data NVMe are themselves joined
  in a RAID with the OS elsewhere, the operator is prompted to break it into two
  volumes, use it as one, or cancel.

- **`set -e`/`pipefail` errexit hardening across all phases.** The installer
  runs under `set -Eeuo pipefail`, but two shapes aborted it on real hardware:
  (1) a function whose last statement is a `while read … done` loop returns the
  loop's EOF status (1); (2) a `var=$(pipeline)` where a stage legitimately
  returns non-zero (`grep` no match, `blkid` on an unformatted device, and —
  most importantly — `solana catchup`, which is non-zero the entire time the
  node is syncing). The latter would have killed the post-reboot resume service
  at Phase 8, right where it should be calmly polling. Hardened every such site
  in `start.sh` (catchup poll), `preflight.sh`, `region.sh`, `verify.sh` (all
  probes), `upgrade.sh`, and `doublezero.sh`, plus the disk-detection loops.

### Added
- `DEEPLOY_VERSION` (0.1.0), a `--version` / `-V` flag, the version recorded to
  run-state at the start of `install`, and stamped into the header of
  `deeploy export` output.
- A `set -Eeuo pipefail` harness in the integration test that re-runs the full
  install path under the exact production flags, plus a Phase 8 regression that
  proves the catchup loop polls through a non-zero `catchup` instead of
  aborting — so this whole error class is caught in CI from now on.
- This changelog.
