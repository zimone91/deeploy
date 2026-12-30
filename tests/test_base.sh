#!/usr/bin/env bash
# Self-contained tests for lib/base.sh — no root, no apt, no network.
# apt-get/ufw/systemctl/ss are mocked and record their calls; sshd_config is a
# fixture. Covers the lockout-safety ordering and the SSH verify-or-rollback.
#
# Mocks shadow real commands and are invoked indirectly.
# shellcheck disable=SC2329
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never

# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
source "$ROOT/lib/common.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/base.sh
source "$ROOT/lib/base.sh"

PASS=0; FAIL=0
check()       { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
check_true()  { if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s (expr false: %s)\n' "$1" "$2"; fi; }
check_false() { if eval "$2"; then FAIL=$((FAIL+1)); printf '  FAIL %s (expr true: %s)\n' "$1" "$2"; else PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; fi; }

DRY_RUN=0 common_init

CALLS="$WORK/calls"; : >"$CALLS"
apt-get()   { echo "apt-get $*"   >>"$CALLS"; return 0; }
ufw()       { echo "ufw $*"       >>"$CALLS"; return 0; }
systemctl() { echo "systemctl $*" >>"$CALLS"
    case "$*" in "is-enabled ssh.socket"|"is-active ssh.socket") return "${SOCKET_RC:-1}";;
        "is-enabled ssh.service") return "${SVC_ENABLED_RC:-1}";; "is-active ssh.service") return "${SVC_RC:-0}";;
        "restart ssh") return "${RESTART_RC:-0}";; *) return 0;; esac; }
ss() { [[ -n "${SS_PORT_LISTENING:-}" ]] && printf 'LISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n' "$SS_PORT_LISTENING"; return 0; }
# Hermetic: a real sshd may exist on the test host (macOS/CI); force the N5
# effective-port read onto the deterministic file-parse fallback. The sshd -T
# path is tested explicitly with an emitting mock in the N5 section below.
sshd() { return 1; }
# What a new login on the port is told first; "-" is nothing, as the sshd that systemd has lost says it. The real one is
# asked on real ports in its own section.
eval "real$(declare -f _ssh_greeting)"
_ssh_greeting() { echo "greeting $1 $2" >>"$CALLS"; [[ "${GREET:-SSH-2.0-mock}" == - ]] || printf '%s\n' "${GREET:-SSH-2.0-mock}"; }
export SSH_GREET_TRIES=1

SSHN=0
fresh_sshd()      { SSHN=$((SSHN+1)); printf '%s\n' "$1" >"$WORK/sshd_$SSHN"; printf '%s' "$WORK/sshd_$SSHN"; }
fresh_sshd_full() { SSHN=$((SSHN+1)); local p="$WORK/sshd_$SSHN"
    printf '%s\n' "#Port 22" "#AddressFamily any" "#GatewayPorts no" "PermitRootLogin yes" >"$p"; printf '%s' "$p"; }

echo "== _valid_port =="
check_true  "22 valid"      "_valid_port 22"
check_true  "2222 valid"   "_valid_port 2222"
check_false "70000 invalid" "_valid_port 70000"
check_false "abc invalid"   "_valid_port abc"
check_false "0 invalid"     "_valid_port 0"

echo "== _sshd_configured_port =="
check "commented Port -> empty" "$(_sshd_configured_port "$(fresh_sshd '#Port 22')")" ""
check "active Port -> value"    "$(_sshd_configured_port "$(fresh_sshd 'Port 2222')")" "2222"

echo "== R8: needrestart must never restart the validator =="
# The spec's file, byte for byte (3 comment lines, then the override line).
# shellcheck disable=SC2016  # Perl, not shell: $nrconf stays literal
NR_EXPECT='# Written by DeePloy. needrestart must never restart the validator after a library update: on Ubuntu 24.04 the APT
# hook runs needrestart in automatic mode. Restart solana.service yourself at a planned time; a staked node goes to
# its standby first.
$nrconf{override_rc}{qr(^solana\.service$)} = 0;'
NR="$WORK/etc-needrestart"; NRF="$NR/conf.d/90-deeploy-solana.conf"
# no needrestart (its config dir is absent): one info line, nothing written, no directory made
: >"$CALLS"; NEEDRESTART_DIR="$WORK/no-needrestart" base_needrestart >"$WORK/nr0.out" 2>&1
check "no needrestart: one info line saying so"            "$(grep -c 'needrestart is not installed' "$WORK/nr0.out")" "1"
check "no needrestart: nothing created"                    "$([[ -e "$WORK/no-needrestart" ]] && echo made || echo absent)" "absent"
# installed: the drop-in is written, 0644, with the spec's text; nothing else in the directory changes
mkdir -p "$NR"; printf '# stock\n' >"$NR/needrestart.conf"
: >"$CALLS"; NEEDRESTART_DIR="$NR" base_needrestart >"$WORK/nr1.out" 2>&1
check "installed: the file is written, byte for byte the spec's" "$(cat "$NRF")" "$NR_EXPECT"
# shellcheck disable=SC2012  # ls is fine here; portable perm read for the test
check "installed: mode 0644"                               "$(ls -l "$NRF" | cut -c1-10)" "-rw-r--r--"
check "installed: needrestart.conf itself is not touched"  "$(cat "$NR/needrestart.conf")" "# stock"
check "installed: says it will not restart solana.service" "$(grep -c 'needrestart will not restart solana.service' "$WORK/nr1.out")" "1"
check "installed: restarts, reloads and signals nothing (no systemctl call)" "$(grep -c 'systemctl' "$CALLS")" "0"
nr_backups() { find "$DEEPLOY_BACKUP_DIR" -type f -name '90-deeploy-solana.conf' 2>/dev/null | wc -l | tr -d ' '; }
NEEDRESTART_DIR="$NR" base_needrestart >/dev/null 2>&1
check "re-run: byte-identical, and no backup of an unchanged file" "$(cat "$NRF")|$(nr_backups)" "$NR_EXPECT|0"
printf '# an operator edit\n' >"$NRF"
NEEDRESTART_DIR="$NR" base_needrestart >/dev/null 2>&1
check "re-run over an edited file: the spec's text again, the edit backed up" \
      "$(cat "$NRF")|$(nr_backups)|$(grep -rlF 'an operator edit' "$DEEPLOY_BACKUP_DIR" 2>/dev/null | wc -l | tr -d ' ')" "$NR_EXPECT|1|1"
# dry-run: the plan, no file
NR2="$WORK/etc-needrestart-dry"; mkdir -p "$NR2"
DRY_RUN=1 NEEDRESTART_DIR="$NR2" base_needrestart >"$WORK/nr2.out" 2>&1; DRY_RUN=0
check "dry-run: nothing written (no conf.d, no file)"      "$([[ -e "$NR2/conf.d" ]] && echo made || echo absent)" "absent"
check "dry-run: says it would write the file, 0644"        "$(grep -c "would update $NR2/conf.d/90-deeploy-solana.conf" "$WORK/nr2.out")|$(grep -c "would chmod 0644 $NR2/conf.d/90-deeploy-solana.conf" "$WORK/nr2.out")" "1|1"
# The defaults, which every other test here replaces with NEEDRESTART_DIR: the real needrestart directory.
check "default: the drop-in path is /etc/needrestart/conf.d/90-deeploy-solana.conf" \
      "$( ( unset NEEDRESTART_DIR; deeploy_needrestart_conf ) )" "/etc/needrestart/conf.d/90-deeploy-solana.conf"
# base_needrestart has its own default for the directory it looks for. /etc/needrestart exists on some machines that run this suite and not
# on others, so write_file is a stub (nothing is written either way) and the expectation follows the machine: where the directory exists the
# stub must be asked for the default path and 0644, where it does not the "not installed" line must name the default directory.
rm -f "$WORK/nd.write"
( unset NEEDRESTART_DIR; write_file() { printf '%s %s\n' "$1" "$3" >"$WORK/nd.write"; }; base_needrestart >"$WORK/nd.out" 2>&1 )
if [[ -d /etc/needrestart ]]; then
    check "default dir (/etc/needrestart exists here): write_file is asked for /etc/needrestart/conf.d/..., 0644" \
          "$(cat "$WORK/nd.write" 2>/dev/null)" "/etc/needrestart/conf.d/90-deeploy-solana.conf 0644"
else
    check "default dir (no /etc/needrestart here): the info line names /etc/needrestart" \
          "$(grep -c 'needrestart is not installed (no /etc/needrestart)' "$WORK/nd.out")" "1"
fi
# what the line does, with needrestart's own lookup (the loop of /usr/sbin/needrestart, override_rc): only solana.service is
# deferred; the entries of the stock config are still there after the drop-in is read.
if command -v perl >/dev/null 2>&1; then
    check "perl -c on the file: syntax OK"                 "$(perl -c "$NRF" 2>&1 | grep -c 'syntax OK')" "1"
    NRPERL=$(perl -e '
        our %nrconf; $nrconf{override_rc} = { qr(^dbus) => 0, qr(^openvpn) => 0 };     # as the stock needrestart.conf starts it
        eval do { local(@ARGV, $/) = shift; <> }; die $@ if $@;
        for my $rc (qw(solana.service dbus.service openvpn.service solana-poh-pin.service mysolana.service solana.service.bak solana@1.service)) {
            my $restart = 1;
            foreach my $re (keys %{$nrconf{override_rc}}) { next unless($rc =~ /$re/); $restart = $nrconf{override_rc}->{$re}; last; }
            printf "%s=%s ", $rc, $restart ? "restart" : "deferred";
        }' "$NRF")
    check "needrestart's lookup: solana.service deferred, the stock entries kept, no other name caught" "$NRPERL" \
          "solana.service=deferred dbus.service=deferred openvpn.service=deferred solana-poh-pin.service=restart mysolana.service=restart solana.service.bak=restart solana@1.service=restart "
fi
# phase 1 does it first, before the packages (the first apt run of the phase is covered too)
ORDER=$( ( require_root() { :; }; _base_resolve_config() { echo resolve; }; base_needrestart() { echo needrestart; }
           base_packages() { echo packages; }; base_ssh_port() { echo ssh_port; }; base_firewall() { echo firewall; }
           base_run ) 2>&1 | tr '\n' ' ' )
check "base_run: needrestart after the questions, before the packages" "$ORDER" "resolve needrestart packages ssh_port firewall "

echo "== base_packages =="
: >"$CALLS"; BASE_APT_UPGRADE=true base_packages >/dev/null 2>&1
check "apt update"   "$(grep -c 'apt-get update' "$CALLS")"        "1"
check "apt upgrade"  "$(grep -c 'apt-get upgrade -y' "$CALLS")"    "1"
check "apt install"  "$(grep -c 'apt-get install -y' "$CALLS")"    "1"
check "install lists ufw"      "$(grep -c 'install -y .* ufw ' "$CALLS")"   "1"
check "install lists fail2ban" "$(grep -c 'install -y .*fail2ban' "$CALLS")" "1"
: >"$CALLS"; BASE_APT_UPGRADE=false base_packages >/dev/null 2>&1
check "upgrade skipped when disabled" "$(grep -c 'apt-get upgrade' "$CALLS")" "0"
: >"$CALLS"; DRY_RUN=1 base_packages >/dev/null 2>&1; DRY_RUN=0
check "dry-run issues no apt calls" "$(wc -l <"$CALLS" | tr -d ' ')" "0"

echo "== apt upgrade fires once, never on re-run (live-node safety) =="
state_clear base_apt_upgraded
: >"$CALLS"; BASE_APT_UPGRADE=true base_packages >/dev/null 2>&1
check "first run upgrades"             "$(grep -c 'apt-get upgrade -y' "$CALLS")" "1"
check_true "upgrade marker recorded"   "state_has base_apt_upgraded"
: >"$CALLS"; BASE_APT_UPGRADE=true base_packages >/dev/null 2>&1
check "re-run skips upgrade (marker)"  "$(grep -c 'apt-get upgrade' "$CALLS")"   "0"
check "re-run still installs"          "$(grep -c 'apt-get install -y' "$CALLS")" "1"

echo "== base_firewall (lockout-safety ordering; opens the CONFIGURED ssh port) =="
FW=$(fresh_sshd 'Port 2222'); state_clear ssh_port
: >"$CALLS"; SSHD_CONFIG="$FW" base_firewall >/dev/null 2>&1
LIMLN=$(grep -n 'ufw limit 2222/tcp' "$CALLS" | cut -d: -f1)
ENLN=$(grep -n 'ufw --force enable' "$CALLS" | cut -d: -f1)
check_true "SSH limited BEFORE ufw enable" "[[ ${LIMLN:-0} -lt ${ENLN:-0} ]]"
check "default deny incoming" "$(grep -c 'ufw default deny incoming' "$CALLS")" "1"
check "gossip 8001/tcp"       "$(grep -c 'ufw allow 8001/tcp' "$CALLS")"        "1"
check "gossip 8001/udp"       "$(grep -c 'ufw allow 8001/udp' "$CALLS")"        "1"
check "dynamic 8900:9000/udp" "$(grep -c 'ufw allow 8900:9000/udp' "$CALLS")"   "1"
check "public 8899 NOT opened"   "$(grep -c '8899' "$CALLS")" "0"
check "public 8900/tcp NOT opened" "$(grep -c '8900/tcp' "$CALLS")" "0"
check "realized ssh_port recorded post-success" "$(state_get ssh_port)" "2222"

echo "== P12: firewall honors overridable GOSSIP_PORT / DYNAMIC_PORT_RANGE =="
FP=$(fresh_sshd 'Port 2222'); state_clear ssh_port
: >"$CALLS"; GOSSIP_PORT=8101 DYNAMIC_PORT_RANGE=8910-9010 SSHD_CONFIG="$FP" base_firewall >/dev/null 2>&1
check "gossip override 8101/tcp"      "$(grep -c 'ufw allow 8101/tcp' "$CALLS")" "1"
check "gossip override 8101/udp"      "$(grep -c 'ufw allow 8101/udp' "$CALLS")" "1"
check "dynamic range colon-converted" "$(grep -c 'ufw allow 8910:9010/udp' "$CALLS")" "1"
check "default 8001 NOT used under override" "$(grep -c '8001' "$CALLS")" "0"

echo "== DoubleZero in Phase 1: early prompt + packages/env + firewall (gated on dz_enabled) =="
# Source doublezero.sh so base's declare-F-guarded DZ calls resolve. Mock the DZ
# commands the prepare path shells out to.
# shellcheck source-path=SCRIPTDIR source=../lib/doublezero.sh
source "$ROOT/lib/doublezero.sh"
curl() { local i j o=""; for ((i=1;i<=$#;i++)); do [[ "${!i}" == "-o" ]] && { j=$((i+1)); o="${!j}"; }; done; [[ -n "$o" ]] && : >"$o"; echo "curl $*" >>"$CALLS"; }
bash() { echo "bash $*" >>"$CALLS"; }            # the DZ setup.deb.sh
doublezero() { echo "doublezero $*" >>"$CALLS"; }
find() { command find "$@" 2>/dev/null; }
export DZ_OVERRIDE_CONF="$WORK/dz-override.conf"

# (a) early enable prompt — env preset honored, recorded to state, VISIBLE (not redirected)
state_clear dz_enabled
EOUT=$( DZ_ENABLED=true _base_resolve_config 2>&1 )
check "early prompt: dz_enabled recorded true" "$(state_get dz_enabled)" "true"
check "early prompt: prints the 'have your ID handy' line (visible)" "$(grep -c 'place it in Phase 5' <<<"$EOUT")" "1"
state_clear dz_enabled
( unset DZ_ENABLED; NONINTERACTIVE=1 _base_resolve_config ) >/dev/null 2>&1
check "early prompt: unset+non-interactive -> false" "$(state_get dz_enabled)" "false"
ask() { REPLY=y; }
state_clear dz_enabled
( unset DZ_ENABLED; ASSUME_YES=0 NONINTERACTIVE=0 SSH_PORT=2222 _base_resolve_config ) >/dev/null 2>&1
check "early prompt: interactive 'y' -> true" "$(state_get dz_enabled)" "true"
unset -f ask

# (b) base_packages installs DZ packages + env when dz_enabled
state_set dz_enabled true; : >"$CALLS"; BASE_APT_UPGRADE=false base_packages >/dev/null 2>&1
check "DZ enabled: doublezero pkgs installed" "$(grep -c 'apt-get install -y doublezero doublezero-solana' "$CALLS")" "1"
check "DZ enabled: doublezerod enabled boot"  "$(grep -c 'systemctl enable doublezerod' "$CALLS")" "1"
check "DZ enabled: env mainnet-beta+metrics"  "$(grep -c 'env mainnet-beta -metrics-enable' "$DZ_OVERRIDE_CONF")" "1"
state_set dz_enabled false; : >"$CALLS"; BASE_APT_UPGRADE=false base_packages >/dev/null 2>&1
check "DZ disabled: no doublezero pkg install" "$(grep -c 'doublezero doublezero-solana' "$CALLS")" "0"

# (c) base_firewall adds DZ rules when dz_enabled, none when not
state_set dz_enabled true; FDZ=$(fresh_sshd 'Port 2222'); state_clear ssh_port
: >"$CALLS"; SSHD_CONFIG="$FDZ" base_firewall >/dev/null 2>&1
check "DZ fw: GRE rule"        "$(grep -c 'ufw allow proto gre' "$CALLS")" "1"
check "DZ fw: BGP 179 in+out"  "$(grep -c 'on doublezero0 from 169.254.0.0/16 to 169.254.0.0/16 port 179 proto tcp' "$CALLS")" "2"
check "DZ fw: 44880 udp in+out" "$(grep -c 'on doublezero0 to any port 44880 proto udp' "$CALLS")" "2"
DZ_GRELN=$(grep -n 'ufw allow proto gre' "$CALLS" | cut -d: -f1); DZ_ENLN=$(grep -n 'ufw --force enable' "$CALLS" | cut -d: -f1)
check_true "DZ fw rules BEFORE ufw enable" "[[ ${DZ_GRELN:-0} -lt ${DZ_ENLN:-0} ]]"
state_set dz_enabled false; FDZ2=$(fresh_sshd 'Port 2222'); state_clear ssh_port
: >"$CALLS"; SSHD_CONFIG="$FDZ2" base_firewall >/dev/null 2>&1
check "DZ disabled: no GRE rule" "$(grep -c 'proto gre' "$CALLS")" "0"
check "DZ disabled: no doublezero0 rules" "$(grep -c 'doublezero0' "$CALLS")" "0"
unset -f curl bash doublezero find
state_clear dz_enabled

echo "== base_ssh_port success path =="
F=$(fresh_sshd_full); : >"$CALLS"
SS_PORT_LISTENING=2222 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port >/dev/null 2>&1
check "Port set active"          "$(_sshd_configured_port "$F")"          "2222"
check "exactly one active Port"  "$(grep -cE '^Port ' "$F")"              "1"
check "GatewayPorts untouched"   "$(grep -c '#GatewayPorts no' "$F")"     "1"
check "ssh restarted"            "$(grep -c 'systemctl restart ssh' "$CALLS")" "1"

echo "== socket -> service switch when ssh.socket present =="
F=$(fresh_sshd_full); : >"$CALLS"
SS_PORT_LISTENING=2222 SOCKET_RC=0 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port >/dev/null 2>&1
check "ssh.socket disabled" "$(grep -c 'systemctl disable ssh.socket' "$CALLS")" "1"
# A running sshd is what systemd can lose when enable makes the alias sshd.service: both units are stopped before the links change.
check "both are stopped, then the links change, then ssh starts" "$(grep -oE 'systemctl (stop|disable|enable|restart) .*' "$CALLS" | paste -sd'|' -)" \
    "systemctl stop ssh.socket ssh.service|systemctl disable ssh.socket|systemctl enable ssh|systemctl restart ssh"

echo "== a new login has to be answered, not the port alone to be open =="
F=$(fresh_sshd_full); : >"$CALLS"
( GREET=- SS_PORT_LISTENING=2222 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >"$WORK/mute.out" 2>&1
check "sshd listens and says nothing: rolled back"      "$?" "1"
check "  the config is restored"                        "$(_sshd_configured_port "$F")" ""
check "  and the reason is said"                        "$(grep -c 'sshd listens on 2222 and does not answer a new login' "$WORK/mute.out")" "1"
check "  the last word: nobody gets in, keep the session, a reboot helps" \
    "$(grep -c 'sshd does NOT answer on port 22: a new login does not work. Keep this session open .* a reboot starts sshd afresh' "$WORK/mute.out")" "1"
F=$(fresh_sshd_full); : >"$CALLS"
( RESTART_RC=1 SS_PORT_LISTENING=2222 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >"$WORK/back.out" 2>&1
check "the rollback ends with an answer: it says so"    "$(grep -c 'was rolled back; sshd answers on port 22\.' "$WORK/back.out")" "1"
check "  and does not say that nobody gets in"          "$(grep -c 'does NOT answer' "$WORK/back.out")" "0"
# configured and listening, but mute: that is no "already configured"; the step goes on, and the restart mends it
F=$(fresh_sshd 'Port 2222'); : >"$CALLS"
( _ssh_greeting() { ! grep -q 'systemctl restart ssh' "$CALLS" || echo SSH-2.0-mock; }
  SS_PORT_LISTENING=2222 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >"$WORK/again.out" 2>&1
check "configured, listening, mute: restarted"          "$? $(grep -c 'systemctl restart ssh' "$CALLS") $(grep -c 'already configured' "$WORK/again.out")" "0 1 0"

echo "== the rollback puts back the unit that was there =="
back() { : >"$CALLS"; F=$(fresh_sshd_full)
    ( RESTART_RC=1 SS_PORT_LISTENING=22 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
    grep -oE 'systemctl (stop|disable|enable|restart) .*' "$CALLS" | awk 'after { sub(/^systemctl /, ""); print } /restart ssh$/ { after = 1 }' | paste -sd'|' -; }
check "it was the socket"                     "$(SOCKET_RC=0 back)" "stop ssh.socket ssh.service|disable ssh|enable --now ssh.socket"
check "it was the socket, ssh enabled too"    "$(SOCKET_RC=0 SVC_ENABLED_RC=0 back)" "stop ssh.socket ssh.service|enable --now ssh.socket"
check "it was the service"                    "$(SOCKET_RC=1 back)" "restart ssh"

echo "== an sshd that systemd has lost is ended before ssh starts; no other program is =="
kill() { echo "kill $*" >>"$CALLS"; [[ "$1" != -0 ]]; }
export PROC_ROOT="$WORK/proc"
at() { mkdir -p "$PROC_ROOT/$1"; printf '0::%s\n' "$2" >"$PROC_ROOT/$1/cgroup"; printf '%s\0' "$3" >"$PROC_ROOT/$1/cmdline"; }
at 9004 /system.slice/ssh.service 'sshd: /usr/sbin/sshd -D [listener] 0 of 10-100 startups'
at 77 /system.slice/nginx.service 'nginx: master process'
at 78 /user.slice/user-0.slice/session-3.scope 'sshd: /usr/sbin/sshd -p 22 [listener] 0 of 10-100 startups'
at 79 /system.slice/ssh.service 'sshd: root@pts/0'
at 80 /system.slice/ssh.service 'helper [listener]'
listen() { printf 'LISTEN 0 128 0.0.0.0:%s 0.0.0.0:* users:((%s))\n' "$1" "$2"; }
lost() { : >"$CALLS"; ( SVC_RC=${2:-3}; _ssh_end_lost "$1" ) >"$WORK/lost.out" 2>&1; printf '%s|%s' "$?" "$(grep -E '^kill [0-9]' "$CALLS" | paste -sd' ' -)"; }
real_ss=$(declare -f ss)
ss() { listen 22 '"sshd",pid=9004,fd=3),("systemd",pid=1,fd=99'; }
check "both names of one socket are read"                       "$(_ssh_listeners | paste -sd'|' -)" "sshd 9004 22|systemd 1 22"
ss() { listen 22 '"sshd",pid=9004,fd=3'; }
check "lost, on the port that is wanted: ended"                 "$(lost 22)" "0|kill 9004"
check "  and it is said"                                        "$(grep -c 'systemd has lost the sshd that listens on port 22 (pid 9004)' "$WORK/lost.out")" "1"
check "lost, on the old port while another one is wanted: ended" "$(lost 2222)" "0|kill 9004"
check "not lost, the unit is active: left alone"                "$(lost 22 0)" "0|"
ss() { listen 22 '"nginx",pid=77,fd=6'; }
check "another program on the port: left alone, not free"       "$(lost 22)" "1|"
check "  and it is named"                                       "$(grep -c 'port 22 is taken by nginx (pid 77)' "$WORK/lost.out")" "1"
check "another program on another port: nothing to say"         "$(lost 2222)$(cat "$WORK/lost.out")" "0|"
ss() { listen 22 '"sshd",pid=78,fd=3'; }
check "an sshd that is not of ssh.service: left alone, not free" "$(lost 22)" "1|"
ss() { listen 22 '"helper",pid=80,fd=3'; }
check "a program of ssh.service that is no sshd: left alone, not free" "$(lost 22)" "1|"
ss() { listen 6010 '"sshd",pid=79,fd=9'; }
check "a session that forwards a port is no listener of ssh"    "$(lost 22)$(cat "$WORK/lost.out")" "0|"
ss() { :; }
check "nobody listens: free"                                    "$(lost 22)" "0|"
# the whole step, on the box of 2026-12-30: ssh.service is "inactive", its sshd holds 22
ss() { listen 22 '"sshd",pid=9004,fd=3'; }
F=$(fresh_sshd_full); : >"$CALLS"
( SVC_RC=3 SOCKET_RC=0 ASSUME_YES=1 SSH_PORT=22 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
check "the step: ended first, then started"                     "$? $(grep -oE '^kill [0-9]+|systemctl restart ssh' "$CALLS" | paste -sd'|' -)" "0 kill 9004|systemctl restart ssh"
F=$(fresh_sshd_full); : >"$CALLS"
( SVC_RC=3 RESTART_RC=1 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=22 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
check "the rollback too: ended first, then started"             "$? $(grep -oE '^kill [0-9]+|systemctl restart ssh' "$CALLS" | paste -sd'|' -)" "1 kill 9004|systemctl restart ssh|kill 9004|systemctl restart ssh"
ss() { listen 2222 '"nginx",pid=77,fd=6'; }
F=$(fresh_sshd_full); : >"$CALLS"
( SVC_RC=3 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >"$WORK/taken.out" 2>&1
check "the step: a port that is taken is refused before a start" "$? $(grep -c 'port 2222 is not free' "$WORK/taken.out") $(sed '/greeting/q' "$CALLS" | grep -c 'restart ssh')" "1 1 1"
unset -f kill; eval "$real_ss"; unset PROC_ROOT

echo "== where a new login is asked for, and what counts as an answer =="
ask_at() { ( ss() { local a; for a in $ADDRS; do printf 'LISTEN 0 128 %s x:*\n' "$a"; done; }; : >"$CALLS"; _ssh_greets 2222; echo "$? $(sed -n 's/^greeting //p' "$CALLS")" ); }
check "all addresses: 127.0.0.1"              "$(ADDRS='0.0.0.0:2222 [::]:2222' ask_at)"       "0 127.0.0.1 2222"
check "IPv6 only: ::1"                        "$(ADDRS='[::]:2222' ask_at)"                    "0 ::1 2222"
check "one address of its own: that one"      "$(ADDRS='192.0.2.5:2222 0.0.0.0:22' ask_at)"    "0 192.0.2.5 2222"
check "a line of something else: no answer"   "$(GREET='220 smtp' ADDRS='0.0.0.0:2222' ask_at)" "1 127.0.0.1 2222"
if command -v timeout >/dev/null && command -v python3 >/dev/null; then
    port_of() { # <what it says>: a listener that says it to every new connection and closes, or with "-" says nothing and keeps it; prints its port
        python3 -c 'import socket,sys,os
s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(8); print(s.getsockname()[1], flush=True)
if os.fork(): os._exit(0)
os.close(1); s.settimeout(20); kept=[]
try:
    while True:
        c,_=s.accept()
        if sys.argv[1]=="-": kept.append(c)
        else: c.sendall(sys.argv[1].encode()); c.close()
except OSError: pass' "$1" 2>/dev/null; }
    P1=$(port_of $'SSH-2.0-test\r\n') P2=$(port_of '') P3=$(port_of -)
    check "a real port that greets"            "$(real_ssh_greeting 127.0.0.1 "$P1" | tr -d '\r')" "SSH-2.0-test"
    check "a real port that closes at once"    "$(real_ssh_greeting 127.0.0.1 "$P2")" ""
    check "a real port with nobody on it"      "$(real_ssh_greeting 127.0.0.1 1)" ""
    T0=$SECONDS
    check "a real port that never speaks"      "$(trap '' TERM; SSH_GREET_WAIT=1 real_ssh_greeting 127.0.0.1 "$P3")" ""
    check "  and it is given up in time, TERM ignored or not" "$(( SECONDS - T0 <= 4 ))" "1"
    P4=$(python3 -c 'import os,socket,time
s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(0); kept=[]
for _ in range(4):   # the queue is full then, and the next connection gets no answer at all
    c=socket.socket(); c.setblocking(False); c.connect_ex(s.getsockname()); kept.append(c)
print(s.getsockname()[1], flush=True)
if os.fork(): os._exit(0)
os.close(1); time.sleep(20)' 2>/dev/null)
    T0=$SECONDS
    check "a real port that takes no connection" "$(trap '' TERM; SSH_GREET_WAIT=1 real_ssh_greeting 127.0.0.1 "$P4")" ""
    check "  and that is given up in time too" "$(( SECONDS - T0 <= 5 ))" "1"
fi

echo "== between the stop and the start =="
eval "mock_$(declare -f systemctl)"
F=$(fresh_sshd_full); : >"$CALLS"
( systemctl() { [[ "$*" != "disable ssh.socket" ]] || builtin kill -TERM "$BASHPID"; mock_systemctl "$@"; }
  SS_PORT_LISTENING=2222 SOCKET_RC=0 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
check "a signal: the step goes on, else nobody would listen" "$? $(grep -c 'systemctl restart ssh' "$CALLS")" "0 1"
F=$(fresh_sshd_full); : >"$CALLS"
( systemctl() { mock_systemctl "$@" && [[ "$*" != "enable ssh" ]]; }
  SS_PORT_LISTENING=2222 SOCKET_RC=0 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >"$WORK/enable.out" 2>&1
check "enable is refused: rolled back, ssh is not started" "$? $(grep -c 'the switch from ssh.socket to ssh.service failed' "$WORK/enable.out") $(grep -c 'restart ssh' "$CALLS") $(grep -c 'enable --now ssh.socket' "$CALLS")" "1 1 0 1"

echo "== the signals are the caller's again after the step =="
# TERM carries the caller's trap here: a suite that runs in the background has INT ignored from its start, and bash lets nobody change that.
F=$(fresh_sshd_full)
SIGS=$( trap 'echo mine' TERM; trap -p HUP INT TERM; echo after
    SS_PORT_LISTENING=2222 SOCKET_RC=0 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port >/dev/null 2>&1; trap -p HUP INT TERM )
check "HUP, INT and TERM as they were" "${SIGS#*after$'\n'}" "${SIGS%%$'\n'after*}"
check "  a trap of the caller among them" "$(grep -c "echo mine' SIGTERM" <<<"${SIGS#*after$'\n'}")" "1"

echo "== already configured -> no restart =="
F=$(fresh_sshd 'Port 2222'); : >"$CALLS"
SS_PORT_LISTENING=2222 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port >/dev/null 2>&1
check "no restart when already set+listening" "$(grep -c restart "$CALLS")" "0"

echo "== dry-run: no sshd edit, no calls =="
F=$(fresh_sshd_full); : >"$CALLS"
DRY_RUN=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port >/dev/null 2>&1; DRY_RUN=0
check "dry-run leaves config unmodified" "$(_sshd_configured_port "$F")" ""
check "dry-run issues no calls"          "$(wc -l <"$CALLS" | tr -d ' ')" "0"

echo "== verify failure -> rollback + non-zero exit =="
F=$(fresh_sshd_full); : >"$CALLS"
( SS_PORT_LISTENING=22 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
RC=$?
check "rollback exits non-zero"               "$RC" "1"
check "config restored (no active Port 2222)" "$(_sshd_configured_port "$F")" ""
check "original #Port 22 restored"            "$(grep -c '#Port 22' "$F")" "1"

echo "== X5: ss unavailable -> fail-closed (no false 'listening', rollback) =="
# Simulate ss absent by overriding `have` for ss only (real for everything else).
( have() { [[ "$1" == ss ]] && return 1; command -v "$1" >/dev/null 2>&1; }
  _ssh_listening_on 2222 ) >/dev/null 2>&1
check "ss absent -> _ssh_listening_on returns 1 (fail-closed)" "$?" "1"
# The base_ssh_port verify path must then ROLL BACK — even though SS_PORT_LISTENING
# says 2222 is up, an unverifiable check must not report success.
F=$(fresh_sshd_full); : >"$CALLS"
( have() { [[ "$1" == ss ]] && return 1; command -v "$1" >/dev/null 2>&1; }
  SS_PORT_LISTENING=2222 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$F" base_ssh_port ) >/dev/null 2>&1
RC=$?
check "ss absent -> base_ssh_port rolls back (non-zero)"    "$RC" "1"
check "ss absent -> config restored (no active Port 2222)"  "$(_sshd_configured_port "$F")" ""
# ss PRESENT + listening -> proven S1 path unchanged: returns 0.
SS_PORT_LISTENING=2222
( _ssh_listening_on 2222 ) >/dev/null 2>&1
check "ss present + listening -> rc 0 (proven path unchanged)" "$?" "0"

echo "== N5: _sshd_effective_ports — sshd -T preferred, active-line file fallback =="
sshd() { case "${1:-}" in -T) printf 'port 2222\n';; *) return 1;; esac; }
check "sshd -T single port"        "$(_sshd_effective_ports /nonexistent | tr '\n' ' ')" "2222 "
sshd() { case "${1:-}" in -T) printf 'port 22\nport 2222\n';; *) return 1;; esac; }
check "sshd -T multiple ports"     "$(_sshd_effective_ports /nonexistent | tr '\n' ' ')" "22 2222 "
sshd() { return 1; }               # back to the hermetic fallback
FEP=$(fresh_sshd $'Port 2222\nPort 2244')
check "fallback: ALL active Port lines" "$(_sshd_effective_ports "$FEP" | tr '\n' ' ')" "2222 2244 "
FEP2=$(fresh_sshd '#Port 22')
check "fallback: commented-only -> empty" "$(_sshd_effective_ports "$FEP2")" ""

echo "== N5 write side: exactly ONE Port directive; canonical files byte-identical =="
# canonical stock image (#Port 22 + friends): the new all-lines edit must yield
# the SAME BYTES the old first-match ensure_line edit produced (proven path).
FBI=$(fresh_sshd_full)
printf '%s\n' "Port 2222" "#AddressFamily any" "#GatewayPorts no" "PermitRootLogin yes" >"$WORK/expected_canon"
_sshd_write_port "$FBI" 2222 >/dev/null 2>&1
check_true "canonical #Port-22 image -> byte-identical to the old edit" "cmp -s \"$FBI\" \"$WORK/expected_canon\""
# canonical single ACTIVE Port image: in-place value swap, byte-identical.
FB2=$(fresh_sshd 'Port 2222')
printf 'Port 2244\n' >"$WORK/expected_single"
_sshd_write_port "$FB2" 2244 >/dev/null 2>&1
check_true "canonical single-Port image -> byte-identical in-place swap" "cmp -s \"$FB2\" \"$WORK/expected_single\""
# THE N5 image (#Port 22 + provider-appended Port 2222): the old edit rewrote
# the comment and left TWO active directives; now it collapses to exactly one.
FB3=$(fresh_sshd $'#Port 22\nPort 2222')
_sshd_write_port "$FB3" 2244 >/dev/null 2>&1
check "N5 image: exactly ONE active Port after edit" "$(grep -cE '^Port ' "$FB3")" "1"
check "N5 image: no commented Port remains"          "$(grep -c '#Port' "$FB3")" "0"
check "N5 image: it is the new port"                 "$(grep -c '^Port 2244$' "$FB3")" "1"
# no Port line at all -> single directive appended
FB4=$(fresh_sshd 'PermitRootLogin yes')
_sshd_write_port "$FB4" 2222 >/dev/null 2>&1
check "no-Port file: single directive appended"      "$(grep -cE '^Port ' "$FB4")" "1"

echo "== N5 gate: multiple effective ports -> typed-yes gate; single port -> no gate =="
# Controllable require_yes mock: records the gate firing; GATE_RC = the answer.
require_yes() { echo "GATE:$1" >>"$CALLS"; return "${GATE_RC:-0}"; }
GATE_RC=0
# rc1-damaged image: TWO active ports. Refuse -> abort, file untouched.
FDMG=$(fresh_sshd $'Port 2222\nPort 2244')
GATE_RC=1
( SS_PORT_LISTENING=2255 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2255 SSHD_CONFIG="$FDMG" base_ssh_port ) >/dev/null 2>&1
check "gate refused -> base_ssh_port aborts"      "$?" "1"
check "gate refused -> file untouched (2 ports)"  "$(grep -cE '^Port ' "$FDMG")" "2"
# Confirm -> edit collapses to ONE directive; firewall then opens that one.
GATE_RC=0; : >"$CALLS"
SS_PORT_LISTENING=2255 SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2255 SSHD_CONFIG="$FDMG" base_ssh_port >/dev/null 2>&1
check "gate fired once (require_yes consulted)"   "$(grep -c '^GATE:' "$CALLS")" "1"
check "confirmed: exactly one active Port"        "$(grep -cE '^Port ' "$FDMG")" "1"
check "confirmed: it is the new port 2255"        "$(grep -c '^Port 2255$' "$FDMG")" "1"
state_clear ssh_port; state_clear dz_enabled; : >"$CALLS"
SSHD_CONFIG="$FDMG" base_firewall >/dev/null 2>&1
check "firewall: limits the single sshd port"     "$(grep -c 'ufw limit 2255/tcp' "$CALLS")" "1"
check "firewall: no gate on a single port"        "$(grep -c '^GATE:' "$CALLS")" "0"
# ufw limit refuses an address with 6 or more new connections in 30 s, which an
# ssh chain such as a swap can reach; the docs say so, and how to run one over a
# single connection.
check "docs: INSTALL names the SSH rate limit"    "$(grep -c 'SSH is rate-limited (.ufw limit.: an address with 6 or more new connections in 30 s is refused)' "$ROOT/docs/INSTALL.md")" "1"
check "docs: KEY-MODEL runs a swap over one multiplexed connection" \
      "$(grep -c 'ControlMaster=auto' "$ROOT/docs/KEY-MODEL.md")|$(grep -c -- '-O check' "$ROOT/docs/KEY-MODEL.md")" "1|1"
check "docs: FAILOVER points there"               "$(grep -c 'rate-limits SSH' "$ROOT/docs/FAILOVER.md")" "1"
# Edit skipped/declined on a multi-port image -> base_firewall's OWN gate.
FDM2=$(fresh_sshd $'Port 2222\nPort 2244'); state_clear ssh_port
GATE_RC=1; : >"$CALLS"
( SSHD_CONFIG="$FDM2" base_firewall ) >/dev/null 2>&1
check "firewall multi-port + refuse -> abort"     "$?" "1"
check "firewall multi-port + refuse: NOT enabled" "$(grep -c 'force enable' "$CALLS")" "0"
GATE_RC=0; : >"$CALLS"
SSHD_CONFIG="$FDM2" base_firewall >/dev/null 2>&1
check "firewall multi-port + confirm: BOTH ports limited" "$(grep -cE 'ufw limit 22(22|44)/tcp' "$CALLS")" "2"
check "firewall multi-port: first recorded to state"      "$(state_get ssh_port)" "2222"
GATE_RC=0

echo "== N14: the listener check requires sshd when the process column is visible =="
ss() { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("nginx",pid=7,fd=3))\n'; }
( _ssh_listening_on 2222 ) >/dev/null 2>&1
check "foreign daemon on the port -> NOT listening (rc1)" "$?" "1"
ss() { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=7,fd=3))\n'; }
( _ssh_listening_on 2222 ) >/dev/null 2>&1
check "sshd on the port -> rc0"                           "$?" "0"
ss() { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:*\n'; }
( _ssh_listening_on 2222 ) >/dev/null 2>&1
check "no process info -> port-only pass (today's behavior)" "$?" "0"
( _ssh_listening_on 9999 ) >/dev/null 2>&1
check "port not present -> rc1"                           "$?" "1"
# and the verify-or-rollback gate actually ROLLS BACK on a foreign daemon
ss() { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("nginx",pid=7,fd=3))\n'; }
FN14=$(fresh_sshd_full); : >"$CALLS"
( SOCKET_RC=1 ASSUME_YES=1 SSH_PORT=2222 SSHD_CONFIG="$FN14" base_ssh_port ) >/dev/null 2>&1
check "foreign daemon -> base_ssh_port rolls back (rc1)"  "$?" "1"
check "foreign daemon -> config restored (no active Port)" "$(_sshd_configured_port "$FN14")" ""
# restore the suite's standard ss mock for the sections below
ss() { [[ -n "${SS_PORT_LISTENING:-}" ]] && printf 'LISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n' "$SS_PORT_LISTENING"; return 0; }

echo "== S1: declined port change must NOT lock out (firewall opens the LIVE port) =="
# Operator is prompted to move 22->9999 but declines: sshd stays on 22, so the
# firewall must open 22 (the live port), never the unapplied 9999, and state must
# not record 9999. This is the interactive-"n" path the ASSUME_YES suite missed.
FD=$(fresh_sshd '#Port 22'); state_clear ssh_port; state_clear dz_enabled
confirm() { return 1; }                      # operator answers "n"
( SS_PORT_LISTENING="" SSH_PORT=9999 SSHD_CONFIG="$FD" base_ssh_port ) >/dev/null 2>&1
check "decline: sshd_config Port unchanged"        "$(_sshd_configured_port "$FD")" ""
check "decline: ssh_port NOT recorded as 9999"     "$(state_get ssh_port '<unset>')" "<unset>"
: >"$CALLS"; SSHD_CONFIG="$FD" base_firewall >/dev/null 2>&1
check "decline: firewall limits 22 (live), not 9999" "$(grep -c 'ufw limit 22/tcp' "$CALLS")" "1"
check "decline: firewall never references 9999"      "$(grep -c '9999' "$CALLS")" "0"
unset -f confirm

echo "== I7: re-run with a changed port deletes the stale old SSH rule =="
FI=$(fresh_sshd 'Port 2244'); state_set ssh_port 2222; state_clear dz_enabled   # prior realized port 2222
: >"$CALLS"; SSHD_CONFIG="$FI" base_firewall >/dev/null 2>&1
check "stale old-port rule deleted" "$(grep -c 'ufw delete limit 2222/tcp' "$CALLS")" "1"
check "new port limited"            "$(grep -c 'ufw limit 2244/tcp' "$CALLS")" "1"
check "realized ssh_port updated"   "$(state_get ssh_port)" "2244"
FI2=$(fresh_sshd 'Port 2244'); state_set ssh_port 2244
: >"$CALLS"; SSHD_CONFIG="$FI2" base_firewall >/dev/null 2>&1
check "no delete when port unchanged" "$(grep -c 'ufw delete' "$CALLS")" "0"

echo "== N15: fail2ban sshd jail follows the realized SSH port (jail.d drop-in) =="
# A jail.d/*.local DROP-IN, never jail.local itself — an operator-owned
# jail.local (ignoreip, custom jails) must not be clobbered (review fix).
export FAIL2BAN_JAIL_DROPIN="$WORK/jail.d-deeploy-sshd.local"
FJ=$(fresh_sshd 'Port 2222'); state_clear ssh_port; state_clear dz_enabled
: >"$CALLS"; SSHD_CONFIG="$FJ" base_firewall >/dev/null 2>&1
check "drop-in rendered with the realized port"    "$(grep -c '^port = 2222$' "$FAIL2BAN_JAIL_DROPIN")" "1"
check "drop-in targets [sshd]"                     "$(grep -c '^\[sshd\]$' "$FAIL2BAN_JAIL_DROPIN")" "1"
check "fail2ban reloaded to pick the jail up"      "$(grep -c 'systemctl reload-or-restart fail2ban' "$CALLS")" "1"
check "default path is a jail.d drop-in (not jail.local)" "$(grep -c 'jail.d/deeploy-sshd.local' "$ROOT/lib/base.sh")" "1"
FJ2=$(fresh_sshd '#Port 22'); state_clear ssh_port
SSHD_CONFIG="$FJ2" base_firewall >/dev/null 2>&1
check "default port -> still explicit 'port = 22'" "$(grep -c '^port = 22$' "$FAIL2BAN_JAIL_DROPIN")" "1"

echo "== R10-7e: dry-run asks the port question and plans ufw + the jail for the answer =="
# sshd is live on 22 and the operator is asked to move it to 2222. A dry-run
# writes no jail, so write_file is replaced to keep the content it was given.
FY=$(fresh_sshd '#Port 22'); state_clear ssh_port; state_clear dz_enabled
rm -f "$WORK/jail-plan"; : >"$CALLS"
YOUT=$( ( TMPDIR="$WORK"; DRY_RUN=1; common_init
          write_file() { printf '%s' "$2" >"$WORK/jail-plan"; }
          confirm() { return 0; }            # the operator answers "y"
          SSH_PORT=2222; SSHD_CONFIG="$FY"; base_ssh_port; base_firewall
          printf 'ssh_port=%s\n' "$(state_get ssh_port '<unset>')" ) 2>&1 )
check "yes: ufw limits the confirmed port"         "$(grep -c '\[dry-run\] ufw limit 2222/tcp' <<<"$YOUT")" "1"
check "yes: not the live 22"                       "$(grep -c 'ufw limit 22/tcp' <<<"$YOUT")" "0"
check "yes: the jail is planned on the same port"  "$(grep -c '^port = 2222$' "$WORK/jail-plan" 2>/dev/null)" "1"
check "yes: ssh_port planned (shadow) = 2222"      "$(grep -c '^ssh_port=2222$' <<<"$YOUT")" "1"
check "yes: real state not written"                "$(state_get ssh_port '<unset>')" "<unset>"
check "yes: sshd_config untouched"                 "$(_sshd_configured_port "$FY")" ""
check "yes: no command ran"                        "$(wc -l <"$CALLS" | tr -d ' ')" "0"
FN=$(fresh_sshd '#Port 22'); rm -f "$WORK/jail-plan"; : >"$CALLS"
NOUT=$( ( TMPDIR="$WORK"; DRY_RUN=1; common_init
          write_file() { printf '%s' "$2" >"$WORK/jail-plan"; }
          confirm() { return 1; }            # the operator answers "n"
          SSH_PORT=2222; SSHD_CONFIG="$FN"; base_ssh_port; base_firewall
          printf 'ssh_port=%s\n' "$(state_get ssh_port '<unset>')" ) 2>&1 )
check "no: no sshd change planned"                 "$(grep -c 'would set sshd Port' <<<"$NOUT")" "0"
check "no: ufw limits the live 22"                 "$(grep -c '\[dry-run\] ufw limit 22/tcp' <<<"$NOUT")" "1"
check "no: never the declined port"                "$(grep -c 'ufw limit 2222' <<<"$NOUT")" "0"
check "no: the jail stays on 22"                   "$(grep -c '^port = 22$' "$WORK/jail-plan" 2>/dev/null)" "1"
check "no: ssh_port planned (shadow) = 22"         "$(grep -c '^ssh_port=22$' <<<"$NOUT")" "1"
# sshd already on the port: nothing to plan, and a stale planned port (left in
# the shell, or inherited from the environment) must not steer the firewall.
FS=$(fresh_sshd 'Port 2222')
SOUT=$( ( TMPDIR="$WORK"; DRY_RUN=1; common_init; _BASE_PLANNED_PORT=7777
          SS_PORT_LISTENING=2222; SSH_PORT=2222; SSHD_CONFIG="$FS"; base_ssh_port; base_firewall ) 2>&1 )
check "already on the port: ufw limits it, no stale plan" "$(grep -c '\[dry-run\] ufw limit 2222/tcp' <<<"$SOUT")|$(grep -c '7777' <<<"$SOUT")" "1|0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
