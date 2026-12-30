<h1 align="center">DeePloy</h1>

<p align="center">
  <em>Bare Ubuntu box → synced Solana mainnet-beta validator, in one interactive run.</em>
</p>

<p align="center">
  <a href="https://github.com/zimone91/deeploy/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/zimone91/deeploy/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="tests" src="https://img.shields.io/badge/tests-26%20suites-brightgreen">
  <img alt="shellcheck" src="https://img.shields.io/badge/shellcheck%200.11.0-clean-brightgreen">
  <img alt="status" src="https://img.shields.io/badge/status-pre--1.0-orange">
  <a href="https://github.com/zimone91/deeploy/releases"><img alt="release" src="https://img.shields.io/github/v/release/zimone91/deeploy?include_prereleases&sort=semver"></a>
  <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

DeePloy takes a fresh Ubuntu 24.04 server to a synced Agave + Jito-BAM
mainnet-beta validator at `catchup 0`. It builds the client from source, tunes
the box for it, and leaves the staked-key swap to you.

### What you need

```
Ubuntu 24.04 x86-64 · root · two data NVMe + a system disk
one reboot · a disk wipe you confirm by typing yes · ~11-12 min build
every run so far: 48 threads, 377 GiB RAM, 2× 1.92 TB data NVMe — the build time too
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

    sh -c "$(curl -sSfL https://zim.one/deeploy/v0.1.3)"

That downloads the pinned release and its `SHA256SUMS`, checks the tarball
against the manifest, and unpacks it into `./deeploy-v0.1.3`. It refuses to
start if that directory already exists. With `sudo` available it hands the
checkout to root; without it, it prints the two commands for you to run.

Run it in a directory that only you can write to, such as your home directory.
Do not use `/tmp`: Ubuntu empties it at boot, and the install continues from this
checkout after its reboot.

Then it stops. DeePloy wipes disks, rewrites GRUB and reboots the box, so you
read the checkout and start the install yourself:

```bash
cd deeploy-v0.1.3
sudo ./deeploy.sh install --dry-run   # the plan, up to the reboot
sudo ./deeploy.sh install
```

The dry-run asks the questions the install asks, the typed `yes` before a
disk is erased among them, so it needs a terminal, as the install does. It
ends where the install reboots to apply the CPU isolation, and it changes
nothing outside a temp dir that it removes on exit.

The paranoid path, which is the one to take for a tool that runs as root:

    curl -fsSLO https://raw.githubusercontent.com/zimone91/deeploy/v0.1.3/get-deeploy.sh

Read it, then run `sh get-deeploy.sh`. Or from source:

    git clone --branch v0.1.3 https://github.com/zimone91/deeploy
    cd deeploy
    sudo chown -R root:root . && sudo chmod -R go-w .
    sudo ./deeploy.sh install --dry-run

The `chown` there is not tidiness. The post-reboot resume service runs this
checkout as root at boot, so phase 0 refuses to install it out of a directory
another local user could write to.

The `chmod` is not tidiness either. Under some umasks — `002` is the common one
— a fresh clone or an unpacked tarball comes out group-writable, and the same
two commands above remove it.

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
curl -sSfL https://zim.one/deeploy/v0.1.3 -o get-deeploy.sh
head -n 1 get-deeploy.sh                # must print: DEEPLOY_INSTALL_TAG='v0.1.3'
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
host tuning at every boot, and an mlx5 or bnxt_en NIC adds a tuning unit.
Phase 2 also leaves exactly one `GOVERNOR="performance"` line in
`/etc/default/cpufrequtils` and keeps the file's other lines.

Where needrestart is installed, phase 1 writes
`/etc/needrestart/conf.d/90-deeploy-solana.conf`, so that needrestart never
restarts `solana.service` after a library update: on Ubuntu 24.04 the APT hook
runs needrestart in automatic mode, and the validator maps libc. Restart the
validator at a planned time; a staked node goes through its standby first.

One unit runs DeePloy itself. `deeploy-resume.service` carries the install
across its single reboot. The automatic resume disables it; a manual
`install --resume` does not, so after one of those run
`systemctl disable deeploy-resume.service`. Neither path deletes the unit file.

## Documentation

- [docs/INSTALL.md](docs/INSTALL.md) — hardware, the disk trade-off, phases 0-8, MEV
- [docs/OPERATING.md](docs/OPERATING.md) — commands and `deeploy.conf`
- [docs/UPGRADE.md](docs/UPGRADE.md) — upgrades on a staked box
- [docs/KEY-MODEL.md](docs/KEY-MODEL.md) — the staked key in full
- [docs/OVERLAY.md](docs/OVERLAY.md) — private build overlay
- [docs/FAILOVER.md](docs/FAILOVER.md) — the separate failover tool

Running the tests and the gate: [CONTRIBUTING.md](CONTRIBUTING.md).

## Status & known limitations

DeePloy 0.1.3 moves the jito-solana pin to 4.5.2-jito, because SFDP requires
Agave 4.5.1 from epoch 1124 and 4.5.2 from epoch 1129. It also writes Jito's
node registry as the BAM address, because Jito retires its regional BAM names. A
box installed with 0.1.2 has its own steps in [docs/UPGRADE.md](docs/UPGRADE.md).

The full cycle, from install through `catchup 0` to the key swap, was proven on
two production boxes in June 2026.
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
run on it again at later revisions, then a reboot and phase 8.

On 2026-12-29 the code of this release (revision fe84eaa) set up a clean Ubuntu
24.04 server: an AMD EPYC 9275F with 24 cores, 755 GiB of RAM, two empty 1.92 TB
NVMe for data, and two 10G ports of an Intel E810 in an LACP bond. Two files of
the server's image in `/etc/default/grub.d` replaced the kernel command line.
Phase 2 stops on that, so the line was commented out in both before the install,
by hand. Phases 0 to 6 took 11 minutes, the build of jito-solana 4.5.2-jito
(e3e2d5da) included. Phase 7 was skipped, because DoubleZero was not enabled.
After the reboot phase 8 ran by itself and reached `catchup 0` on the throwaway
identity 15 minutes after the client's start, with a snapshot download. `verify`
ended with no failure and one warning: the node does not vote as staked.

On that server a second `install` ran no phase, and phase 6 run again asked
nothing and left `validator.sh` as it was. Phase 6 refused a `deeploy.conf` that
named 4.5.0-jito, and `upgrade --rollback` refused to go back to the Anza CLI
release. With a regional BAM name in `validator.sh`, as 0.1.2 writes it, the
client took the registry by itself and `verify` warned. Phase 6 then wrote the
registry, and after a restart the warning was gone.

On 2026-12-30 the same revision was put on that server again, from a clean
image, and stopped in phase 1: systemd lost the running sshd, and no new login
was answered until the server was rebooted. `install --resume` then went through
to `catchup 0`. That node voted with a staked identity for 84 minutes on
jito-solana 4.5.2-jito, as DeePloy had built and configured it. The key was
moved there and back by hand, not with the commands that phase 5 prints, and
none of its leader slots fell in that time.

Later that day this release (revision aeef5a8, with the ssh step mended) set up
the same server from a clean image. Before the install the ssh step ran on that
image: the old one 40 times, and in 18 of them no new login was answered; the
new one 80 times, 40 of them on what the old one had left, and a new login was
answered each time. The two lines in `/etc/default/grub.d` were commented out by
hand, as before. Phases 0 to 6 took 11 minutes, and the node reached `catchup 0`
22 minutes after the client's start. `verify` ended with no failure and one
warning: the node does not vote as staked.

Not run on hardware at this revision: producing a block with a staked identity;
XDP, which DeePloy leaves off on a bond; the DoubleZero multicast flag as
DeePloy renders it (the same form, written by hand, has run on a mainnet node);
`upgrade` to another tag; `export`, `import` and `dz-connect`; the key swap as
phase 5 prints it; the stored commission as the default of a phase 6 re-run; the
warning for a leftover `POH_CORE`; needrestart's deferral while a package is
upgraded.

- Agave 4.2 inverted the AF_XDP default, so the generated `validator.sh`
  changed on a hardware-proven path. The new form ran on an mlx5 box with
  zero-copy on 2026-10-05. On bnxt_en, which has no zero-copy, it ran from
  2026-10-23 on a box that did not vote then; read on 2026-10-24, the validator
  held two AF_XDP sockets.
- On bnxt_en, a failed AF_XDP check prints "Do not start the validator." and
  the install goes on: phase 8 starts the validator anyway.
- When phase 1 runs again, it offers 22 as the SSH port, whatever port sshd is
  on, and an unattended run without `SSH_PORT` moves sshd back to 22 without
  asking. Set `SSH_PORT` in `deeploy.conf`, or type your port.
- When phase 2 runs again, it offers 2 XDP cores, whatever number is recorded on
  the box. Set `XDP_CORES_COUNT` in `deeploy.conf`, or type your number.
- DeePloy gives jito-solana XDP on mlx5_core and bnxt_en only, but phase 2
  isolates the cores that `XDP_CORES_COUNT` asks for on any card, 2 in
  `deeploy.conf.example`. On another card set it to 0, or these cores stay
  unused.
- Phase 0 always warns "A previous run stopped mid-phase (0:Preflight)", on a
  clean server too. It reads the mark it has just written; nothing is wrong.
- DeePloy sets no PoH core and pins no PoH thread: after the Alpenglow
  migration, jito-solana 4.5.2-jito does not start PohService
  (`poh/src/poh_service.rs` 122-131), so there is nothing to pin. Phase 2
  isolates the XDP cores and their SMT siblings only. Over an older install,
  re-running phase 2 strips the old PoH core from GRUB (it takes effect at the
  next reboot) and re-running phase 6 removes the `solana-poh-pin` units.
- With the data on one RAID volume, `solana.service` does not wait for that
  volume: the unit names its mounts (`RequiresMountsFor`) only for the two-disk
  layout, and data mounts are `nofail`. A boot where the volume does not come
  up still starts `solana.service`.
- With a data RAID volume, a `SOLANA_HOME` in `deeploy.conf` is
  used as it is. The `/root/solana` of the example file puts the ledger, the
  accounts and the snapshots on the system disk, and nothing asks about it. Set
  it to `/mnt/data/solana` on such a box, or leave it out.
- After a dry run that stops, the `Resume:` line has neither `--dry-run` nor your
  `--config`. Run as printed, it starts the real install. Add both yourself.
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
  out the commit DeePloy pinned it to; any other tag is built as it is.
- Disk eligibility is checked against the layouts this has run on. Read the
  table it prints before you type `yes`.
- You are responsible for your keys, your stake, and your slots. No warranty.

Vulnerabilities go through the private advisory link in
[SECURITY.md](SECURITY.md), not a public issue.

## License

MIT — see [LICENSE](LICENSE).

---

Created and maintained by [zimone91](https://github.com/zimone91).
