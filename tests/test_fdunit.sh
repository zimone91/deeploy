#!/usr/bin/env bash
# Self-contained tests for lib/fdunit.sh (CLIENT=firebam: solana.service and the
# log's rotation): no root, no systemd. Commands are recorded, never run.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never
unset CLIENT FIREBAM_TAG FD_ROOT
SOLANA_SERVICE="$WORK/solana.service"; LOGROTATE_FILE="$WORK/logrotate"
HOST_RESOLV_CONF="$WORK/host-resolv.conf"; FD_RESOLV_FILE="$WORK/fd-resolv.conf"   # the host's, and FireBAM's own

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
CMDS="$WORK/cmds"
run() { printf '%s\n' "$*" >>"$CMDS"; }
said() { grep -c -- "$1" "$WORK/out"; }
box() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d" "$SOLANA_SERVICE" "$LOGROTATE_FILE" "$FD_RESOLV_FILE"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; : >"$CMDS"
        printf '%s\n' 'nameserver 203.0.113.53' 'options edns0 trust-ad' >"$HOST_RESOLV_CONF"   # a box without systemd-resolved's stub
        state_set disk_layout two-nvme; state_set fd_base /mnt/ledger/firedancer; LOADED=loaded MOUNTS="/mnt/ledger /mnt/accounts /" ACTIVE=no; }
# The host's /etc/resolv.conf as systemd-resolved writes it on Ubuntu 24.04
stub() { printf '%s\n' '# This is /run/systemd/resolve/stub-resolv.conf managed by man:systemd-resolved(8).' '# Do not edit.' '' 'nameserver 127.0.0.53' 'options edns0 trust-ad' 'search .' >"$HOST_RESOLV_CONF"; }
systemctl() {                                     # what systemd answers; the changes go through run()
    case "$*" in
        "show -p LoadState --value solana.service") echo "$LOADED" ;;
        "show -p RequiresMountsFor --value solana.service") echo "$MOUNTS" ;;
        "is-active --quiet solana.service") [[ "$ACTIVE" == yes ]] ;;
        *) echo "unexpected systemctl $*" >>"$CMDS" ;;
    esac
}
install() { ( fd_unit_install ) >"$WORK/out" 2>&1; }

echo "== the unit =="
box; install; RC=$?
BIN=/opt/firebam/v26.11.4/bin/firedancer CFG=/opt/firebam/v26.11.4/config.toml
check "it is written, 0644, and systemd reloaded; nothing is started or enabled" "$RC|$(deeploy_path_mode "$SOLANA_SERVICE")|$(tr '\n' ';' <"$CMDS")" "0|644|systemctl daemon-reload;"
check "the whole of it" "$(cat "$SOLANA_SERVICE")" "[Unit]
Description=FireBAM v26.11.4, Solana mainnet validator (DeePloy)
Wants=network-online.target
After=network-online.target
RequiresMountsFor=/mnt/ledger /mnt/accounts
StartLimitIntervalSec=3600
StartLimitBurst=3

[Service]
Type=simple
WorkingDirectory=/
ExecStartPre=$BIN configure init hugetlbfs sysctl ethtool-channels ethtool-offloads ethtool-loopback irq-balance irq-affinity kworkers nohz-full rcu-nocbs console snapshots --config $CFG
ExecStart=$BIN run --config $CFG
Restart=on-failure
RestartSec=30
TimeoutStartSec=600
TimeoutStopSec=120
# No core files: the validator's memory holds its identity key. FireBAM's sandbox sets the
# core limit to 0 and clears the dumpable bit by itself; LimitCORE=0 covers what runs before
# that, and configure, which runs outside it. Phase 1 points core_pattern at a file and sets
# fs.suid_dumpable=0 (fd_no_core_dumps). Should a pipe come back there (apport), the kernel
# hands it the core whatever the limit: CoredumpFilter=elf-headers keeps the memory out.
LimitCORE=0
CoredumpFilter=elf-headers

[Install]
WantedBy=multi-user.target"
check "no core: LimitCORE=0, then CoredumpFilter=elf-headers" "$(grep -A1 '^LimitCORE=0$' "$SOLANA_SERVICE" | tr '\n' ' ')" "LimitCORE=0 CoredumpFilter=elf-headers "
check "no User=: Firedancer drops its privileges itself" "$(grep -c '^User=' "$SOLANA_SERVICE")" "0"
box; state_set firebam_tag v26.11.3; state_set disk_layout raid-volume; state_set fd_base /mnt/data/firedancer; MOUNTS="/ /mnt/data"; install
check "another release, one data array -> its binary, config and mount" "$?|$(grep -c 'v26.11.3/bin/firedancer' "$SOLANA_SERVICE")|$(grep -c 'v26.11.4' "$SOLANA_SERVICE")|$(grep '^RequiresMountsFor' "$SOLANA_SERVICE")" "0|2|0|RequiresMountsFor=/mnt/data"
check "needrestart's override names this unit" "$(deeploy_needrestart_override | grep -c 'qr(^solana\\.service\$)')" "1"

echo "== systemd reads it back =="
box; LOADED=error; install;         check "not loaded -> refused"                       "$?|$(said 'did not load')" "1|1"
box; MOUNTS="/mnt/accounts /mnt/ledger"; install; check "the mounts in another order, no / -> the same" "$?" "0"
box; MOUNTS="/mnt/ledger /"; install; check "a mount is missing -> refused"             "$?|$(said 'waits for the mounts / /mnt/ledger , not for / /mnt/accounts /mnt/ledger')" "1|1"
box; MOUNTS="/mnt/ledger /mnt/accounts / /mnt/nfs"; install; check "one more than ours -> refused" "$?" "1"

echo "== the rest =="
box; ACTIVE=yes; install; check "FireBAM runs -> it says when the new unit counts"      "$?|$(said 'from its next start')" "0|1"
box; state_clear disk_layout; install; check "phase 3 has not run -> refused, nothing written" "$?|$(ls "$SOLANA_SERVICE" 2>/dev/null)" "1|"
box; LOADED=error; ( DRY_RUN=1; fd_unit_install ) >"$WORK/out" 2>&1; check "a dry run writes nothing, and reads nothing back" "$?|$(ls "$SOLANA_SERVICE" "$LOGROTATE_FILE" 2>/dev/null)" "0|"
box; stub; ( DRY_RUN=1; fd_unit_install ) >"$WORK/out" 2>&1; check "  nor FireBAM's resolv.conf"        "$?|$(ls "$SOLANA_SERVICE" "$LOGROTATE_FILE" "$FD_RESOLV_FILE" 2>/dev/null)" "0|"
box; install; check "the rotation of the log: the whole of it, 0644" "$(deeploy_path_mode "$LOGROTATE_FILE")|$(cat "$LOGROTATE_FILE")" "644|/mnt/ledger/firedancer/firedancer.log {
    daily
    rotate 7
    copytruncate
    compress
    delaycompress
    missingok
    notifempty
}"

echo "== FireBAM's own resolv.conf =="
# The mount namespace systemd gives each command of the unit for the bind cannot be
# made here: these checks read what is written. Whether configure's mounts reach run
# is seen only by rebooting a real box.
box; stub; install
check "systemd-resolved's stub -> a copy for FireBAM, 0644: the nameserver, the options and FireBAM's" "$?|$(deeploy_path_mode "$FD_RESOLV_FILE")|$(cat "$FD_RESOLV_FILE")" "0|644|# FireBAM's own, written by DeePloy from $HOST_RESOLV_CONF; solana.service says why
nameserver 127.0.0.53
options edns0 trust-ad timeout:15 attempts:3"
check "  the unit binds it, and runs configure in the host's mount namespace: the whole of it but the comments" "$(grep -v '^#' "$SOLANA_SERVICE")" "[Unit]
Description=FireBAM v26.11.4, Solana mainnet validator (DeePloy)
Wants=network-online.target
After=network-online.target
RequiresMountsFor=/mnt/ledger /mnt/accounts
StartLimitIntervalSec=3600
StartLimitBurst=3

[Service]
Type=simple
WorkingDirectory=/
ExecStartPre=+/usr/bin/nsenter --mount=/proc/1/ns/mnt -- $BIN configure init hugetlbfs sysctl ethtool-channels ethtool-offloads ethtool-loopback irq-balance irq-affinity kworkers nohz-full rcu-nocbs console snapshots --config $CFG
ExecStart=$BIN run --config $CFG
Restart=on-failure
RestartSec=30
TimeoutStartSec=600
TimeoutStopSec=120
LimitCORE=0
CoredumpFilter=elf-headers
BindReadOnlyPaths=$FD_RESOLV_FILE:/etc/resolv.conf

[Install]
WantedBy=multi-user.target"
check "  and says why, nsenter too" "$(grep -cxF -e '# Measured 2026-12-20 on an EPYC 9354P with an X710 (i40e), FireBAM v26.11.4, on a' -e '# Measured 2026-12-20 on that box, systemd 255.4, with this bind: a tmpfs that' "$SOLANA_SERVICE")" "2"
check "  what FireBAM reads: the nameservers and options from it alone, and /etc/hosts, which the bind leaves" "$(grep -cxF -e "# FireBAM takes its resolver's nameservers and options from /etc/resolv.conf alone" -e '# /etc/hosts too, for local names (fd_netdb_open_fds.c:24, fd_adns.c:197-205),' -e '# and the bind below leaves that file as it is.' "$SOLANA_SERVICE")|$(grep -c 'no other file' "$SOLANA_SERVICE")" "3|0"
check "  what it reads instead: a file of its own, with the host's nameserver and options lines; no word of a copy" "$(grep -cxF -e '# 5 starts of FireBAM there on 2026-12-19 and -20. Here it reads a file of its own:' -e '# this host'"'"'s nameserver lines, and one options line with its options and' -e '# file. With the + alone on configure, FireBAM did not start after a reboot: run' "$SOLANA_SERVICE")|$(grep -ci 'copy' "$SOLANA_SERVICE")" "3|0"
check "  attempts, not sends; 4 of 292 queries, all four begun in a gap; what can hide a failure until a reboot" "$(grep -cxF -e '# timeout/attempts from there, 5 s over 2 attempts by default' -e '# of 292 queries to systemd-resolved, one every 0.5 s, 4 took 5.08-5.29 s, and all' -e '# four began in a gap. With this host'"'"'s own file, DNS ended the first attempt at 4 of' -e '# timeout:15 attempts:3 (no search line), so a name gets 15 s, 5 s for each of 3' -e '# attempts.' -e '# left by an earlier start can hide this until a reboot.' "$SOLANA_SERVICE")|$(grep -c -E 'sends|begun in such a gap|Only a$' "$SOLANA_SERVICE")" "6|0"
check "  the condition is named: the standalone line nameserver 127.0.0.53; no host that resolves through the stub" "$(grep -cxF -e '# host whose /etc/resolv.conf has the standalone line nameserver 127.0.0.53' -e "# (systemd-resolved's stub), as this one does: pings to the gateway every 0.1 s went" "$SOLANA_SERVICE")|$(grep -c 'resolves through' "$SOLANA_SERVICE")" "2|0"
check "  it is said, and the line named" "$(grep -cF "$HOST_RESOLV_CONF has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub): FireBAM gets $FD_RESOLV_FILE, which waits timeout:15 attempts:3" "$WORK/out")" "1"
check "  and the module's own comments name the line; none says the host resolves through the stub" "$(grep -cxF -e "# Where /etc/resolv.conf has the standalone line \`nameserver 127.0.0.53\`" -e '# Without that line phase 6 writes FireBAM no file of its own, and writes the unit' "$ROOT/lib/fdunit.sh")|$(grep -c -e 'resolves through' -e 'sends it to systemd-resolved' "$ROOT/lib/fdunit.sh")" "2|0"
check "  longer than FireBAM's default, not than the host's; without the line, the unit without the bind and nsenter, an earlier file left" "$(grep -cxF -e "# longer than FireBAM's default of 5 s: the host's nameserver lines, and one options" -e '# without the bind and without nsenter; a file an earlier run wrote stays where it is,' -e '# and the new unit does not bind it. FireBAM then sends to the nameservers itself, and' "$ROOT/lib/fdunit.sh")|$(grep -c -e 'nothing is written, and the unit is as it was' -e 'that waits longer:$' -e 'nothing binds it' -e 'keeps the old bind' "$ROOT/lib/fdunit.sh")" "3|0"
check "  a failed peer lookup can end the tile before its 90 s deadline; not every name that fails" "$(grep -cxF -e '# (src/waltz/resolv/fd_adns.c:112-122), and a failed peer lookup can end the tile' -e '# before its 90 s deadline (src/disco/topo/fd_dns_resolve.c:14,161). It reads' "$SOLANA_SERVICE")|$(grep -c 'one that fails ends the tile' "$SOLANA_SERVICE")" "2|0"
box; printf '%s\n' 'nameserver 127.0.0.53' "  nameserver	192.0.2.53  " 'options timeout:2 attempts:5 rotate edns0' 'options	trust-ad  edns0' 'search example.invalid' >"$HOST_RESOLV_CONF"; install
check "two nameservers, two options lines, a timeout and attempts of the host's -> both, one line, FireBAM's count" "$?|$(sed 1d "$FD_RESOLV_FILE")" "0|nameserver 127.0.0.53
nameserver	192.0.2.53
options rotate edns0 trust-ad timeout:15 attempts:3"
for host in 'nameserver 203.0.113.53' '#nameserver 127.0.0.53' 'nameserver 127.0.0.530' 'nameserver 127.0.0.54' 'no file'; do
    box; if [[ "$host" == 'no file' ]]; then rm -f "$HOST_RESOLV_CONF"; else printf '%s\n' "$host" 'options edns0 trust-ad' >"$HOST_RESOLV_CONF"; fi; install
    check "not the stub ($host) -> no copy, no bind, no nsenter" "$?|$(ls "$FD_RESOLV_FILE" 2>/dev/null)|$(grep -cE '^(BindReadOnlyPaths=|ExecStartPre=\+)|nsenter' "$SOLANA_SERVICE")" "0||0"
done
# The line, then a host without it, one run after the other (the comment above
# FD_RESOLV_OPTIONS says what the second run writes).
box; stub; install; with="$?|$(grep -c '^BindReadOnlyPaths=' "$SOLANA_SERVICE")|$(grep -c '^ExecStartPre=+.*nsenter' "$SOLANA_SERVICE")"
printf '%s\n' 'nameserver 203.0.113.53' 'options edns0 trust-ad' >"$HOST_RESOLV_CONF"; install
check "the line, then not: the unit with the bind and nsenter, then without either; FireBAM's earlier file stays, and the new unit does not bind it" "$with / $?|$(grep -cE '^(BindReadOnlyPaths=|ExecStartPre=\+)|nsenter' "$SOLANA_SERVICE")|$([[ -e "$FD_RESOLV_FILE" ]] && echo stays)|$(grep -cF "$FD_RESOLV_FILE" "$SOLANA_SERVICE")" "0|1|1 / 0|0|stays|0"
check "the copy's place: beside the release's config" "$(unset FD_RESOLV_FILE; fd_resolv_file)|$(unset FD_RESOLV_FILE; state_set firebam_tag v26.11.3; fd_resolv_file)" "/opt/firebam/v26.11.4/resolv.conf|/opt/firebam/v26.11.3/resolv.conf"
: >"$WORK/nsenter-0644"; chmod 644 "$WORK/nsenter-0644"; printf '#!/bin/sh\n' >"$WORK/nsenter-0755"; chmod 755 "$WORK/nsenter-0755"; mkdir -m 755 "$WORK/nsenter-dir"
# Phase 6 asks for nsenter first (tests/test_fdcfg.sh); the unit's install does not ask: render runs it too.
# The way back goes by phase 6's mark: on a first pass the Resume line the exit handler
# prints below; in a re-run, where that line would skip phase 6, --only 6. Either way
# it says to keep --config, with the same path, and --dry-run, and names no other option.
# The whole screen, through the exit handler: tests/test_fdcfg.sh.
back_first="run the Resume line below; keep --config <path> with the same path, and --dry-run, if the run that refused had them."
back_rerun="run phase 6 alone: $DEEPLOY_CMD install --only 6; keep --config <path> with the same path, and --dry-run, if the run that refused had them. The Resume line below would skip phase 6."
gate() { ( FD_NSENTER="$WORK/$1"; fd_nsenter_gate ) >"$WORK/out" 2>&1; printf '%s|%s' "$?" "$(grep -cF "[FAIL] Refusing: $HOST_RESOLV_CONF has the standalone line 'nameserver 127.0.0.53' (systemd-resolved's stub), so FireBAM's unit runs its configure through $WORK/$1, and that is not a file that can be run here (/usr/bin/nsenter comes with util-linux). No file of phase 6 was changed. Once nsenter is there, ${2:-$back_first}" "$WORK/out")"; }
for ns in no-nsenter nsenter-0644 nsenter-dir; do box; stub; check "the stub, and $ns -> nsenter's check refuses; on a first pass it points to the Resume line" "$(gate "$ns")|$(said '--only 6')|$(grep -c "$DEEPLOY_CMD install" "$WORK/out")|$(said 'same options')" "1|1|0|0|0"; done
box; stub; mark_phase_done 6; check "  phase 6 done before, a re-run: it names --only 6, as the Resume line would skip it" "$(gate no-nsenter "$back_rerun")|$(said 'install --resume')|$(said again)|$(said 'same options')" "1|1|0|0|0"
box; stub; check "  an nsenter elsewhere that can be run -> it does not" "$(gate nsenter-0755)" "0|0"
box; check "  not the stub: nsenter is neither needed nor looked for" "$(gate no-nsenter)" "0|0"
box; stub; ( FD_NSENTER="$WORK/nsenter-0755"; fd_unit_install ) >"$WORK/out" 2>&1
check "  and the unit names the one that can be run" "$?|$(grep -c "^ExecStartPre=+$WORK/nsenter-0755 --mount=/proc/1/ns/mnt -- $BIN configure init " "$SOLANA_SERVICE")" "0|1"
box; ( FD_NSENTER="$WORK/no-nsenter"; fd_unit_install ) >"$WORK/out" 2>&1
check "  not the stub: no nsenter in the unit" "$?|$(grep -c nsenter "$SOLANA_SERVICE")" "0|0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
