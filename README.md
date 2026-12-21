<h1 align="center">DeePloy</h1>

<p align="center">
  <em>Bare Ubuntu box → synced Solana mainnet-beta validator, in one interactive run.</em>
</p>

<p align="center">
  <a href="https://github.com/zimone91/deeploy/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/zimone91/deeploy/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="tests" src="https://img.shields.io/badge/tests-41%20suites-brightgreen">
  <img alt="shellcheck" src="https://img.shields.io/badge/shellcheck%200.11.0-clean-brightgreen">
  <img alt="status" src="https://img.shields.io/badge/status-pre--1.0-orange">
  <a href="https://github.com/zimone91/deeploy/releases"><img alt="release" src="https://img.shields.io/github/v/release/zimone91/deeploy?include_prereleases&sort=semver"></a>
  <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

DeePloy takes a fresh Ubuntu 24.04 server to a synced Agave + Jito-BAM
mainnet-beta validator at `catchup 0`. It builds the client from source, tunes
the box for it, and leaves the staked-key swap to you. It can also install FireBAM,
Jito's build of Firedancer, in place of jito-solana (see below). One server has been
installed that way, without stake.

### What you need

```
Ubuntu 24.04 x86-64 · root · two data NVMe + a system disk
one reboot · a disk wipe you confirm by typing yes · ~11-12 min build of jito-solana
every run with jito-solana: 48 threads, 377 GiB RAM, 2× 1.92 TB data NVMe — the build time too
the run with FireBAM: 64 threads, 503 GiB RAM, 2× 1.92 TB data NVMe — phase 4 took 22 s
```

## ⚠️ Your staked key

DeePloy never generates, copies, moves, or transmits your staked key, and it
won't put the key on the box for you. The node syncs on a throwaway identity;
you swap the real key in yourself at the end.

In `file` mode, the default, DeePloy reads the keypair file you place on the
box, from two commands. In phase 5, `install` checks whether the file is
there; if it is, it derives the public key once, to check it is not the sync
identity, and once more if you hand it a DoubleZero ID to copy. `dz-connect`
derives it before each attempt to install the DoubleZero ID and once more for
the passport, and signs one passport message with it. Those reads are local
and read-only. In `offbox` mode there is no keypair file on the box for
DeePloy to read: it keeps only the public key, and you pipe the key to
`set-identity` over ssh from the machine that holds it.

In `file` mode, `dz-connect` then passes the keypair path to
`doublezero-solana`, which DeePloy does not control. That handoff, and the
reasoning behind each read, are in [docs/KEY-MODEL.md](docs/KEY-MODEL.md).
Skip DoubleZero and it never happens.

## Install (one command)

    sh -c "$(curl -sSfL https://zim.one/deeploy/v0.2.0-rc2)"

That downloads the pinned release and its `SHA256SUMS`, checks the tarball
against the manifest, and unpacks it into `./deeploy-v0.2.0-rc2`. It refuses to
start if that directory already exists. It hands the checkout to root when it
runs as root or can call `sudo`; if that does not work, it prints the two
commands that do it.

Then it stops. DeePloy wipes disks, rewrites GRUB and reboots the box, so you
read the checkout and start the install yourself:

```bash
cd deeploy-v0.2.0-rc2
sudo ./deeploy.sh install --dry-run   # the plan, up to the reboot
sudo ./deeploy.sh install
```

The dry-run asks the questions the install asks, the typed `yes` before a
disk is erased among them, so it needs a terminal, as the install does. It
ends where the install reboots to apply the CPU isolation, and it changes
nothing outside a temp dir that it removes on exit.

The paranoid path, which is the one to take for a tool that runs as root:

    curl -fsSLO https://raw.githubusercontent.com/zimone91/deeploy/v0.2.0-rc2/get-deeploy.sh

Read it, check that `sha256sum get-deeploy.sh` prints the digest in the release
notes, then run `sh get-deeploy.sh`: that runs the copy you read. Or from source:

    git clone --branch v0.2.0-rc2 https://github.com/zimone91/deeploy
    cd deeploy
    sudo chown -R root:root . && sudo chmod -R go-w .
    sudo ./deeploy.sh install --dry-run

The `chown` there is not tidiness. The post-reboot resume service runs this
checkout as root at boot, so phase 0 refuses to install it out of a directory
another local user could write to.

The `chmod` is not tidiness either. Under some umasks — `002` is the common one
— a fresh clone or an unpacked tarball comes out group-writable, and the same
two commands above remove it.

## FireBAM in place of jito-solana

FireBAM is Jito's build of Firedancer, with BAM. With `CLIENT="firebam"` DeePloy
installs FireBAM and no jito-solana. It builds FireBAM 26.11.4 on the box, from
source, from its pinned commit, unless `FIREBAM_TAG` names another release. The
phases, the typed `yes` before a disk is erased, the single reboot and the key model
are the same. In the checkout:

```bash
# The install asks for some of what is missing. Not for the MEV endpoints: where
# phase 0's region scan finds none, phase 6 stops, and they go in this file.
echo 'CLIENT="firebam"' > ~/firebam.conf
sudo ./deeploy.sh install --config ~/firebam.conf --dry-run
sudo ./deeploy.sh install --config ~/firebam.conf
```

Phase 0 checks the hardware before the install goes on. Hardware that FireBAM has run
on under stake passes. If Firedancer supports it but FireBAM has not run on it under stake, you type
`yes` once to go on. Phase 0 refuses the rest, for example a box with fewer than 24
physical cores, with more than one NUMA node or with no data disks apart from the
system's, or one whose default route goes through a bond, a port of a bond, or a
network card whose driver is not `ice`, `mlx5_core`, `bnxt_en`, `i40e` or `ixgbe`.

Firedancer changes the channels of the network card when it starts. If that cut
the network on a box without a console, nobody could log in and undo it. So right
before the first start DeePloy sets a reboot for 10 minutes later, and calls it off
once it has seen the network work and FireBAM still running. If the reboot fires, the
box comes back with FireBAM down.

### What has run

On 2026-12-19 DeePloy installed FireBAM on one server (AMD EPYC 9354P: 32 cores and
64 threads, 503 GiB RAM, an X710 card with `i40e`), from Ubuntu 24.04 until the node
had caught up, on a key without stake, and on 2026-12-20 it was tested there. The
[CHANGELOG](CHANGELOG.md) lists the hand steps and the revisions tested. A repeat
`install` ran no phase. FireBAM came back by itself after each of 3 reboots and after
a kill -9. Killed while it ran on another key, it came back on the sync identity.
FireBAM 26.11.3 runs under stake on mainnet validators that were set up by hand;
26.11.4 does not run on them yet.

On 2026-12-20 revision b1f838ab of this version ran on the same server, over what
0.2.0-rc1 had set up, still on the key without stake. After that run two texts
changed: the reminder printed after step d, and where the command that runs the
bootstrap stands. To make single phases run again, the test moved
DeePloy's records of them aside by hand: a way in for a test, not one these docs
offer. After a reboot the resume unit ran phase 8 and disabled itself, and a manual
`install --resume` after the reboot disabled it too. Under this version's unit
FireBAM's process had a core limit of 0 and a `coredump_filter` of 00000010, after
the boot and after a restart. A `--config` that names no file, `MEV_MODE="relayer"`
in phase 0, and another FireBAM release after a good start were refused.

### What has not run

In these tests FireBAM ran on a key without stake, so the key move as DeePloy prints
it did not run, and the node had no leader slot. BAM refused this unstaked node's
scheduler stream; the cut-off error points to a leader-schedule check. DoubleZero was
off. Of what DeePloy sets up for a network card, only the part for `i40e` ran. The
server's `/etc/resolv.conf` had the standalone line `nameserver 127.0.0.53`,
systemd-resolved's stub: no box without that line ran FireBAM in these tests. The
mode of XDP on `ice` has not run under
stake either: DeePloy leaves it to Firedancer, and 26.11.4 runs XDP in the kernel,
without zero-copy. Under stake FireBAM has run on `ice` with zero-copy.

The rc2 server run did not exercise three parts of this version. On the housekeeping
CPUs, `deeploy-fd-hk.service` now tries to disable the idle states whose reported
exit latency is above 10 µs; on the test server it reported turning off none at
boot, and a later check read no idle state there. The start guard tries to move a
`.bin.swp` aside in one case ([docs/KEY-MODEL.md](docs/KEY-MODEL.md)); no key move
ran, and neither start logged such a move. The server run
did not test a saved copy of the bootstrap, the one under "Verify what you
downloaded" below, or any way to bring a box that 0.2.0-rc1 installed to this
version.

### What this version cannot do

`upgrade` and `import` refuse on a FireBAM box. Moving a box from one client to the
other takes a reinstall of the OS. FireBAM works with BAM, so `MEV_MODE="relayer"` is
refused: on a fresh install phase 0 refuses it before phase 3 can erase a data disk,
and phase 6 checks it again. Once FireBAM has started well, phase 4 refuses to build
another `FIREBAM_TAG`, because that would be an upgrade. DeePloy does not install
Firedancer's own releases, the ones without BAM.

[docs/INSTALL.md](docs/INSTALL.md) has the hardware table, what each phase does and
what stays on the box; [docs/KEY-MODEL.md](docs/KEY-MODEL.md) has the key move.

## Verify what you downloaded

Release tarballs ship a `SHA256SUMS` next to them, produced by the tagged
release workflow from `git archive` of that exact tag:

```bash
sha256sum -c SHA256SUMS        # must print: OK
tar tzf deeploy-vX.Y.Z.tar.gz | grep -vc '/$'   # how many files, directories aside
tar tzf deeploy-vX.Y.Z.tar.gz                   # then read the list itself
```

That list should hold no submodules, no binaries, no build output, and nothing
whose name you cannot place.

Tarball and manifest travel the same channel, so that pair catches a damaged or
altered download rather than a compromised repository. `get-deeploy.sh` travels
a different one, served from zim.one, and its digest is published in the release
notes. Comparing those two is the check that says something about origin. Save the
script and check it:

```bash
curl -sSfL https://zim.one/deeploy/v0.2.0-rc2 -o get-deeploy.sh
head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v0.2.0-rc2'
tail -n +2 get-deeploy.sh | sha256sum   # must print the digest in the release notes
```

If both match, run the copy you checked:

```bash
sh get-deeploy.sh
```

The endpoint adds the first line to pin the version, and the digest does not cover
it: read it. The one-liner under Install fetches the script again, so the bytes you
checked are the ones in the saved copy. Tags are annotated but not signed, so a
checksum proves integrity, not authorship.

## What it leaves on the box

DeePloy is not a daemon and does not supervise the validator. `solana.service`
runs the node. The rest of what it installs is DeePloy's own and keeps running
without it: `performance-tweaks.service` and `solana-sysctl.service` reapply
host tuning at every boot, and an mlx5 or bnxt_en NIC adds a tuning unit. A FireBAM
box has other units ([docs/INSTALL.md](docs/INSTALL.md)).
Phase 2 also leaves exactly one `GOVERNOR="performance"` line in
`/etc/default/cpufrequtils` and keeps the file's other lines.

Where needrestart is installed, phase 1 writes
`/etc/needrestart/conf.d/90-deeploy-solana.conf`, so that needrestart never
restarts `solana.service` after a library update: on Ubuntu 24.04 the APT hook
runs needrestart in automatic mode, and the validator maps libc. Restart the
validator at a planned time; a staked node goes through its standby first.

One unit runs DeePloy itself. `deeploy-resume.service` carries the install
across its single reboot. A run that stops at the reboot tries to enable it, so that
the boot can finish the install. An install run that ends normally with phase 8
marked done tries to disable it, when its file is there or a reboot is pending: the
automatic resume, or an `install --resume` you run by hand after the reboot. A run
that ends earlier with phase 8 undone leaves it as it was. DeePloy goes on when
either fails: `systemctl enable` may print an error while DeePloy still says the
install will resume by itself, and errors from `systemctl disable` are not shown.
Check with `systemctl is-enabled
deeploy-resume.service` before the reboot and after the install. No run deletes the
unit file. The unit runs `install --resume --post-reboot` without the `--config` of
your run, so it reads `/opt/deeploy/deeploy.conf` if that file is there
([docs/OPERATING.md](docs/OPERATING.md)).

## Documentation

- [docs/INSTALL.md](docs/INSTALL.md) — hardware, the disk trade-off, phases 0-8, MEV, FireBAM
- [docs/OPERATING.md](docs/OPERATING.md) — commands and `deeploy.conf`
- [docs/UPGRADE.md](docs/UPGRADE.md) — upgrades on a staked box
- [docs/KEY-MODEL.md](docs/KEY-MODEL.md) — the staked key in full
- [docs/OVERLAY.md](docs/OVERLAY.md) — private build overlay
- [docs/FAILOVER.md](docs/FAILOVER.md) — the separate failover tool

Running the tests and the gate: [CONTRIBUTING.md](CONTRIBUTING.md).

## Status & known limitations

DeePloy 0.2.0-rc2 is a release candidate. The stable release is 0.1.2; for this one,
use `https://zim.one/deeploy/v0.2.0-rc2`, with the version in the path.
FireBAM has its own section above, with what has run and what has not. The rest of
this one is about jito-solana, or about both clients where it says so.

The jito-solana pin is 4.5.0-jito: SFDP requires Agave 4.5.0 from epoch 1113.
The full cycle of an install with jito-solana, through `catchup 0` to the key
swap, was proven on two production boxes in June 2026.
0.1.0-rc9 ran on one mainnet box on 2026-10-05, from install to `catchup 0`
on the throwaway identity, with `verify` and an `upgrade` that applied a
private overlay; on 2026-10-06 its staked key was swapped in by hand. On that
box the `upgrade` of 0.1.0-rc10 then ran twice, each time while the box was on
its sync identity and the staked key voted on another node: on 2026-10-13 to
4.3.0-jito.1 with a private overlay, and on 2026-10-19 to 4.3.2-jito with none.

Mainnet-beta has run Alpenglow since epoch 1064 (2026-10-21). On 2026-10-23
revision 7b5d812 of this code installed a second mainnet box from scratch:
phases 0 to 8 (0 to 6 one at a time, 7 skipped: DoubleZero was not enabled)
with the reboot between 7 and 8, `catchup 0` on the throwaway identity, and
`verify` with the vote account's BLS key and VAT balance read from the chain.
That box did not vote then. On 2026-10-24 and 2026-10-25 phases 1, 2 and 6 were
run on it again at later revisions, then a reboot and phase 8. Nothing after
those revisions has run with jito-solana on hardware, the revision you are reading
included. The FireBAM tests have run changes that both clients share: chrony
in phase 1, which took the place of systemd-timesyncd and reported the clock
synchronised within 14 seconds, and the Anza CLI release phase 4 installs, 4.4.2;
and four that this version brings or changes: the refusal of a `--config` that
names no file, the resume unit being disabled once phase 8 is done, DeePloy's path
quoted in the `Resume:` line, and the check of the core limit and `coredump_filter`
that `verify` ran for jito-solana and now runs for FireBAM too.
Not executed: the
stored commission as the default of a phase 6 re-run, the DoubleZero multicast flag
as DeePloy renders it (the same form, written by hand, has run on a mainnet node),
`jq` in phase 4, the pin, `verify`'s reading of its BAM log lines, the refusal of
`upgrade --rollback` to a release with no `agave-validator`, the closed socket of
`doublezerod`, the rings of a bnxt_en card as phase 6 sets them now, and a custom
RPC port on jito-solana. Of the changes before
them, the needrestart deferral itself (the file was written on the box, no
package was upgraded there), the preflight's online-CPU count and the warning
for a leftover `POH_CORE` did not run there either. The pinned jito-solana
4.5.0-jito (3b99039a) runs on mainnet nodes, built there by the operator from
the tag; nobody has built it with DeePloy.

- Agave 4.2 inverted the AF_XDP default, so the generated `validator.sh`
  changed on a hardware-proven path. The new form ran on an mlx5 box with
  zero-copy on 2026-10-05. On bnxt_en, which has no zero-copy, it ran from
  2026-10-23 on a box that did not vote then; read on 2026-10-24, the validator
  held two AF_XDP sockets.
- On bnxt_en, a failed AF_XDP check prints "Do not start the validator." and
  the install goes on: phase 8 starts the validator anyway.
- DeePloy sets no PoH core and pins no PoH thread: after the Alpenglow
  migration, jito-solana 4.5.0-jito does not start PohService
  (`poh/src/poh_service.rs` 122-131), so there is nothing to pin. Phase 2
  isolates the XDP cores and their SMT siblings only. Over an older install,
  re-running phase 2 strips the old PoH core from GRUB (it takes effect at the
  next reboot) and re-running phase 6 removes the `solana-poh-pin` units.
- With the data on one RAID volume, `solana.service` does not wait for that
  volume: the unit names its mounts (`RequiresMountsFor`) only for the two-disk
  layout, and data mounts are `nofail`. A boot where the volume does not come
  up still starts `solana.service`.
- The hot swap and the cold bring-up that DeePloy prints follow the jito-solana
  code under Alpenglow and are tested, not executed: no box has run them as
  this version prints them.
- `upgrade` has run on hardware only on a node that was not voting as the
  staked identity (above). On one that is, it asks for a typed `yes` first;
  that path has not run on hardware.
- `dz-connect` hands your keypair path to `doublezero-solana`, which comes from
  an apt repository and is not pinned here.
- The build downloads rustup-init, the anza installer, jito-solana and a clone
  of the XDP helper, and runs all of it as root without checking a checksum or
  a signature. The one exception is the pinned jito-solana tag, which must check
  out the commit DeePloy pinned it to; any other tag is built as it is. For FireBAM
  it is the same: the anza installer is not checked, the pinned tag is held to its
  commit.
- Disk eligibility is checked against the layouts this has run on. Read the
  table it prints before you type `yes`.
- You are responsible for your keys, your stake, and your slots. No warranty.

Vulnerabilities go through the private advisory link in
[SECURITY.md](SECURITY.md), not a public issue.

## License

MIT — see [LICENSE](LICENSE).

---

Created and maintained by [zimone91](https://github.com/zimone91).
