#!/usr/bin/env bash
# Self-contained tests for lib/timesync.sh: no root, no network, no chrony. apt,
# systemd, dpkg and chronyc are one small emulator: what apt installs is what runs
# afterwards, and chronyc answers only while chrony runs.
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
export CHRONY_CONF="$WORK/chrony.conf" CHRONY_SOURCES="$WORK/sources.d/deeploy.sources"
unset BAM_URL

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init

# --- the emulator --------------------------------------------------------------
RUN="$WORK/run"; CALLS="$WORK/calls"; OUT="$WORK/out"
KERNEL=yes                  # timedatectl's NTPSynchronized before the run
VALIDATOR=0                 # 1: solana.service runs
CHRONY=sync                 # what chronyd does with the clock: sync | never | mute | nosource | a number: yes from that reading on
REFUSED=""                  # packages apt refuses to install, and changes nothing
BROKEN=""                   # packages whose install takes the old daemon out and then fails
SILENT=""                   # packages that install, but do not run
STARTS=""                   # daemons that run once systemctl is told to start them
RELOAD=0                    # the exit status of chronyc reload sources
CONF=ubuntu                 # none: there is no chrony.conf
in_list() { [[ " $2 " == *" $1 "* ]]; }
runs() { cat "$RUN"; }
systemctl() {
    echo "systemctl $*" >>"$CALLS"
    case "$*" in
        "is-active --quiet solana") [[ "$VALIDATOR" == 1 ]] ;;
        "is-active --quiet "*)      [[ "$(runs)" == "$3" ]] ;;
        "enable --now "*)           if in_list "$3" "$STARTS"; then printf '%s' "$3" >"$RUN"; fi; [[ "$(runs)" == "$3" ]] ;;
        *) echo "unexpected: systemctl $*"; return 1 ;;
    esac
}
apt-get() {
    echo "apt-get $* [${DEBIAN_FRONTEND:-}/${NEEDRESTART_MODE:-}]" >>"$CALLS"
    local pkg=${!#}; pkg=${pkg%%=*}
    if in_list "$pkg" "$REFUSED"; then echo "E: refused" >&2; return 100; fi
    if in_list "$pkg" "$BROKEN"; then : >"$RUN"; echo "E: broken" >&2; return 100; fi
    if in_list "$pkg" "$SILENT"; then : >"$RUN"; return 0; fi
    printf '%s' "$pkg" >"$RUN"
}
dpkg-query()  { printf '255.4-1ubuntu8.19'; }
timedatectl() { [[ "$*" == "show -p NTPSynchronized --value" ]] && printf '%s\n' "$KERNEL"; }
TRACK='C0000201,192.0.2.1,3,1765432100.123456789,-0.000012345,0.000001234,0.000023456,-12.345,0.001,0.123,0.001234567,0.000345678,64.5'
SOURCE=',192.0.2.1,2,6,17,23,-0.000012345,-0.000014567,0.000987654'
chronyc() {
    echo "chronyc $*" >>"$CALLS"
    if [[ "$(runs)" != chrony || "$CHRONY" == mute ]]; then echo "506 Cannot talk to daemon"; return 1; fi
    local n; n=$(grep -c '^chronyc -c -n tracking' "$CALLS")
    case "$*:$CHRONY" in
        "-c -n tracking:never")                     echo "00000000,,0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,1.0,1.0,0.0,Not synchronised" ;;
        "-c -n tracking:sync"|"-c -n tracking:nosource") echo "$TRACK,Normal" ;;
        "-c -n tracking:"*)                         if (( n >= CHRONY )); then echo "$TRACK,Normal"; else echo "$TRACK,Not synchronised"; fi ;;
        "-c -n sources:never"|"-c -n sources:nosource") echo "^,?$SOURCE"; echo "^,-$SOURCE" ;;
        "-c -n sources:"*)                          echo "^,+$SOURCE"; echo "^,*$SOURCE"; echo "^,-$SOURCE" ;;
        "reload sources:"*)                         echo "200 OK"; return "$RELOAD" ;;
        *) echo "unexpected: chronyc $*"; return 1 ;;
    esac
}
sleep() { echo "sleep $*" >>"$CALLS"; }

# scene <the daemon that runs>: base_time under main()'s flags and traps, in a shell of its own. What it came to:
#   its status | what runs now | the packages it asked apt for | is the sources file there
scene() {
    local rc
    printf '%s' "$1" >"$RUN"; : >"$CALLS"; rm -rf "$WORK/sources.d"
    rm -f "$CHRONY_CONF"; [[ "$CONF" == none ]] || printf 'pool ntp.ubuntu.com iburst maxsources 4\nsourcedir /etc/chrony/sources.d\n' >"$CHRONY_CONF"
    ( set -Eeuo pipefail; deeploy_init_traps; trap - EXIT; base_time ) >"$OUT" 2>&1; rc=$?
    grep -q '\[FAIL\] line\|unexpected:' "$OUT" "$CALLS" && rc="$rc, and a command failed unseen"
    printf '%s|%s|%s|%s' "$rc" "$(runs)" "$(sed -n 's/^apt-get install -y -o Dpkg::Options::=--force-confold \(.*\) \[.*/\1/p' "$CALLS" | tr '\n' ' ' | sed 's/ $//')" "$([[ -f "$CHRONY_SOURCES" ]] && echo yes || echo no)"
}
said()   { grep -cF -- "$1" "$OUT"; }
called() { grep -cF -- "$1" "$CALLS"; }

echo "== which daemon runs =="
for d in chrony ntpsec ntp systemd-timesyncd openntpd; do printf '%s' "$d" >"$RUN"; check "$d" "$(_time_daemon)" "$d"; done
: >"$RUN";              check "none"                      "$(_time_daemon; echo "/$?")" "/0"
printf 'sshd' >"$RUN";  check "another service is not one" "$(_time_daemon)" ""

echo "== is the clock synchronised, by the kernel's account =="
for k in yes no; do KERNEL=$k; check "timedatectl says $k" "$(_time_synced)" "$k"; done
KERNEL="";                          check "timedatectl says nothing"     "$(_time_synced)" "unknown"
KERNEL="n/a";                       check "timedatectl says another word" "$(_time_synced)" "unknown"
check "no timedatectl" "$( timedatectl() { return 127; }; _time_synced )" "unknown"; KERNEL=yes

echo "== and by chronyd's: 0 yes, 1 no, 2 could not be asked =="
printf 'chrony' >"$RUN"; : >"$CALLS"
by_chrony() { local rc=0; ( set -Eeuo pipefail; _time_chrony_synced ) || rc=$?; echo "$rc"; }
CHRONY=sync;     check "a source selected, leap status Normal"      "$(by_chrony)" "0"
CHRONY=never;    check "leap status Not synchronised"               "$(by_chrony)" "1"
CHRONY=nosource; check "leap status Normal, no source selected"     "$(by_chrony)" "1"
CHRONY=mute;     check "chronyc cannot reach chronyd"               "$(by_chrony)" "2"
CHRONY=sync
for l in "Insert second" "Delete second"; do check "leap status $l" "$( chronyc() { case "$*" in *tracking) echo "$TRACK,$l" ;; *) echo "^,*$SOURCE" ;; esac; }; by_chrony )" "0"; done
check "leap status of another word"  "$( chronyc() { case "$*" in *tracking) echo "$TRACK,Fine" ;; *) echo "^,*$SOURCE" ;; esac; }; by_chrony )" "2"
check "a line of 13 fields"          "$( chronyc() { case "$*" in *tracking) echo "${TRACK#*,},Normal" ;; *) echo "^,*$SOURCE" ;; esac; }; by_chrony )" "2"
check "no chronyc at all"            "$( chronyc() { return 127; }; by_chrony )" "2"
check "chronyc stops answering"      "$( chronyc() { case "$*" in *tracking) echo "$TRACK,Normal" ;; *) return 1 ;; esac; }; by_chrony )" "2"
check "a selected source among many, and chronyc still writing when it is found" \
    "$( chronyc() { case "$*" in *tracking) echo "$TRACK,Normal" ;; *) echo "^,*$SOURCE"; local i; for ((i = 0; i < 3000; i++)); do echo "^,-$SOURCE"; done ;; esac; }; by_chrony )" "0"

echo "== the pool near the box =="
for r in "${REGION_BAM_HOSTS[@]}"; do
    read -r name host <<<"$r"; state_set suggested_bam_url "http://$host"
    check "the region $name has a pool of its own" "$(_time_pool | grep -cE '^(europe|north-america|asia)\.pool\.ntp\.org$')" "1"
done
for w in frankfurt:europe siauliai:europe ny:north-america slc:north-america tokyo:asia singapore:asia; do
    state_set suggested_bam_url "http://${w%%:*}.mainnet.bam.jito.wtf"; check "${w%%:*} -> ${w#*:}" "$(_time_pool)" "${w#*:}.pool.ntp.org"
done
state_set suggested_bam_url "http://nowhere.mainnet.bam.jito.wtf"; check "a region not known -> the whole pool" "$(_time_pool)" "pool.ntp.org"
state_clear suggested_bam_url;                                     check "no region -> the whole pool"          "$(_time_pool)" "pool.ntp.org"
check "BAM_URL stands in for a region that was not measured" "$(BAM_URL=http://dallas.mainnet.bam.jito.wtf _time_pool)" "north-america.pool.ntp.org"
state_set suggested_bam_url "http://tokyo.mainnet.bam.jito.wtf"
check "and gives way to one that was"                        "$(BAM_URL=http://dallas.mainnet.bam.jito.wtf _time_pool)" "asia.pool.ntp.org"

echo "== a fresh box =="
check "systemd-timesyncd -> chrony" "$(scene systemd-timesyncd)" "0|chrony|chrony|yes"
check "  it says so"                "$(said 'chrony takes the place of systemd-timesyncd')|$(said '[OK] chrony keeps the clock, and it is synchronised')" "1|1"
check "  one apt run, unattended, that restarts no service" "$(grep -c '^apt-get' "$CALLS")|$(called '[noninteractive/l]')" "1|1"
check "  ...and only that run: nothing is left in the environment" "$( unset NEEDRESTART_MODE DEBIAN_FRONTEND; _time_apt chrony >/dev/null 2>&1; printf '%s/%s' "${DEBIAN_FRONTEND:-none}" "${NEEDRESTART_MODE:-none}" )" "none/none"
check "  the sources file, byte for byte" "$(cat "$CHRONY_SOURCES")" "# Written by DeePloy. These come on top of the sources in chrony.conf.
server time.cloudflare.com iburst
pool asia.pool.ntp.org iburst maxsources 3"
check "  ...its mode"                                "$(deeploy_path_mode "$CHRONY_SOURCES")" "644"
check "  chronyd is told, once chrony is installed"  "$(awk '/^apt-get/ {a = NR} /^chronyc reload sources/ {print (a && a < NR) ? "yes" : "no"}' "$CALLS")" "yes"
for d in ntpsec ntp openntpd; do check "$d -> chrony" "$(scene "$d")" "0|chrony|chrony|yes"; done
check "no daemon -> chrony"         "$(scene "")|$(said 'No time daemon runs: installing chrony')" "0|chrony|chrony|yes|1"
KERNEL=no; check "the clock is not synchronised yet -> chrony all the same" "$(scene systemd-timesyncd)" "0|chrony|chrony|yes"; KERNEL=yes
SILENT=chrony STARTS=chrony
check "installed but not started -> it is started"  "$(scene systemd-timesyncd)|$(called 'systemctl enable --now chrony')" "0|chrony|chrony|yes|1"
SILENT="" STARTS=""

echo "== chrony is there already =="
check "no apt run"                  "$(scene chrony)|$(grep -c '^apt-get' "$CALLS")" "0|chrony||yes|0"
check "  its sources and its word"  "$(called 'chronyc reload sources')|$(said 'chrony keeps the clock, and it is synchronised')" "1|1"
SIG=$(cksum <"$CHRONY_SOURCES"); : >"$CALLS"; base_time >"$OUT" 2>&1
check "a second run writes nothing" "$(cksum <"$CHRONY_SOURCES" | grep -cF "$SIG")|$(said Updated)" "1|0"
CHRONY=never
check "not synchronised -> a warning, chrony stays" "$(scene chrony)|$(said 'chronyd did not synchronise the clock in 180 s. It stays')" "0|chrony||yes|1"
CHRONY=sync

echo "== a validator runs =="
VALIDATOR=1
check "the clock is synchronised -> chrony"          "$(scene ntpsec)" "0|chrony|chrony|yes"
for k in no ""; do KERNEL=$k
    check "timedatectl says '$k' -> nothing changes"  "$(scene ntpsec)" "0|ntpsec||no"
    check "  it says why, and how to go on"           "$(said "(timedatectl: ${k:-unknown})")|$(said 'nothing was changed: ntpsec stays')|$(said 'install --only 1')" "1|1|1"
    check "  no daemon runs at all: the same"         "$(scene "")|$(said 'no time daemon stays')" "0|||no|1"
    check "  chrony is there already: nothing to decide" "$(scene chrony)" "0|chrony||yes"
done
VALIDATOR=0 KERNEL=yes

echo "== apt does not bring it =="
REFUSED=chrony
check "apt refuses, the old one runs on"             "$(scene systemd-timesyncd)|$(said 'could not be installed (apt-get above): systemd-timesyncd goes on keeping the clock')" "0|systemd-timesyncd|chrony|no|1"
check "apt refuses, and nothing ran before"          "$(scene "")|$(said 'the clock is on its own')" "0||chrony|no|1"
REFUSED="" BROKEN=chrony
check "it took the old one out: that one comes back" "$(scene systemd-timesyncd)" "0|systemd-timesyncd|chrony systemd-timesyncd=255.4-1ubuntu8.19|no"
check "  it says so"                                 "$(said 'neither does systemd-timesyncd any more: putting it back')|$(said '[OK] systemd-timesyncd keeps the clock again')" "1|1"
check "  the same for ntpsec, in any version"        "$(scene ntpsec)" "0|ntpsec|chrony ntpsec|no"
BROKEN="" SILENT=chrony
check "it is installed and does not start -> the old one comes back" "$(scene ntpsec)" "0|ntpsec|chrony ntpsec|no"
SILENT="chrony ntpsec" STARTS=ntpsec
check "  ...and is started"                          "$(scene ntpsec)|$(called 'systemctl enable --now ntpsec')" "0|ntpsec|chrony ntpsec|no|1"
SILENT="" STARTS="" BROKEN="chrony ntpsec"
check "neither comes back: said in capitals"         "$(scene ntpsec)|$(said 'NO TIME DAEMON RUNS')" "0||chrony ntpsec|no|1"
STARTS=chrony BROKEN=chrony REFUSED=ntpsec
check "the old one is refused, chrony starts after all" "$(scene ntpsec)|$(said 'ntpsec could not be put back (apt-get above): chrony stays')" "0|chrony|chrony ntpsec|no|1"
STARTS="" BROKEN="" REFUSED=""

echo "== chronyd does not get the clock synchronised =="
CHRONY=3; check "at the third reading it is"         "$(scene systemd-timesyncd)|$(called 'sleep 5')" "0|chrony|chrony|yes|2"
CHRONY=never
check "never, and the old one had it -> back"        "$(scene systemd-timesyncd)" "0|systemd-timesyncd|chrony systemd-timesyncd=255.4-1ubuntu8.19|yes"
check "  it says so"                                 "$(said 'chronyd did not synchronise the clock in 180 s, and systemd-timesyncd had it synchronised: going back')|$(said '[OK] systemd-timesyncd keeps the clock again')" "1|1"
check "  after 180 s of asking"                      "$(called 'sleep 5')|$(called 'chronyc -c -n tracking')" "36|37"
check "  another limit"                              "$(TIME_SYNC_TIMEOUT=20 scene ntpsec)|$(called 'sleep 5')|$(said 'in 20 s')" "0|ntpsec|chrony ntpsec|yes|4|1"
CHRONY=mute
check "it cannot be asked -> back, in other words"   "$(scene ntpsec)|$(said 'could not be asked whether the clock is synchronised')|$(said 'did not synchronise')" "0|ntpsec|chrony ntpsec|yes|1|0"
CHRONY=nosource
check "no source is selected -> back"                "$(scene ntpsec)" "0|ntpsec|chrony ntpsec|yes"
CHRONY=never KERNEL=no
check "the old one had not either -> chrony stays"   "$(scene systemd-timesyncd)|$(said 'It stays: no other daemon had it synchronised')" "0|chrony|chrony|yes|1"
KERNEL=yes
check "there was no old one -> chrony stays"         "$(scene "")|$(said 'It stays')" "0|chrony|chrony|yes|1"
REFUSED=systemd-timesyncd
check "apt no longer has the old one -> chrony stays" "$(scene systemd-timesyncd)|$(said 'could not be put back (apt-get above): chrony stays')" "0|chrony|chrony systemd-timesyncd=255.4-1ubuntu8.19|yes|1"
CHRONY=sync REFUSED=""

echo "== its sources =="
check "chrony.conf that does not read sources.d: said, and nothing written" \
    "$( : >"$CALLS"; printf 'chrony' >"$RUN"; rm -rf "$WORK/sources.d"; printf '#sourcedir /etc/chrony/sources.d\npool x iburst\n' >"$CHRONY_CONF"; base_time >"$OUT" 2>&1; printf '%s|%s|%s' "$?" "$([[ -e "$CHRONY_SOURCES" ]] && echo yes || echo no)" "$(said 'does not read /etc/chrony/sources.d')" )" "0|no|1"
RELOAD=1
check "chronyd does not reload them: said, and the rest goes on" "$(scene chrony)|$(said 'it reads')|$(said 'it is synchronised')" "0|chrony||yes|1|1"
RELOAD=0
CONF=none
check "no chrony.conf at all: the same as one that does not read sources.d" "$(scene chrony)|$(said 'does not read /etc/chrony/sources.d')" "0|chrony||no|1"
CONF=ubuntu

echo "== a dry run =="
DRY_RUN=1
check "it changes nothing"          "$(scene systemd-timesyncd)|$(grep -cvE '^systemctl is-active' "$CALLS")" "0|systemd-timesyncd||no|0"
check "  and says what it would do" "$(said '[dry-run] apt-get install -y -o Dpkg::Options::=--force-confold chrony')|$(said "would update $CHRONY_SOURCES")|$(said '[dry-run] chronyc reload sources')|$(said 'would wait up to 180 s')" "1|1|1|1"
CONF=none
check "  where chrony is not there yet, the same" "$(scene systemd-timesyncd)|$(said 'does not read')|$(said '[dry-run] chronyc reload sources')" "0|systemd-timesyncd||no|0|1"
CONF=ubuntu
DRY_RUN=0

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
