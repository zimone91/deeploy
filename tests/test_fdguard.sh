#!/usr/bin/env bash
# Tests for the start guard of a FireBAM box: share/deeploy-fd-guard.sh, scenario
# by scenario, and lib/fdguard.sh, which installs it. No root, no Firedancer.
#
# The guard is a script of its own, so it runs here as a process of its own, and
# what a scenario mocks is an executable stub on its PATH. It also stops
# processes, and that must never reach one that is not this suite's. So what runs
# is a copy whose /proc is a folder made here: the copy can neither see nor
# signal anything that is not listed there, and what is listed there is a child
# of this suite or a number no process can have. That holds as root or not, on
# Linux and on macOS, with no process namespace. A copy with any other /proc left
# in it is refused before the first scenario. Its waits are shorter; nothing else
# in it differs.
#
# Needs python3, as the guard does. No skip path: without it the suite fails.
#
# The mocks are called indirectly.
# shellcheck disable=SC2329
set -uo pipefail
umask 022
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GUARD="$ROOT/share/deeploy-fd-guard.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
die() { printf '  FAIL %s\n' "$@"; echo "RESULT: 0 passed, 1 failed"; exit 1; }

python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null \
    || die "python3 3.9 or newer is not on PATH, and the guard cannot be tested without it"
[[ -s "$GUARD" ]] || die "$GUARD does not exist"

WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
[[ "$WORK" =~ ^(/[A-Za-z0-9_-][A-Za-z0-9._-]*)+$ ]] || die "the temporary folder $WORK is not of the form the guard takes for a folder: set TMPDIR to another"
NL=$'\n'
UTC=20260102T030405Z                              # what the scenarios' date says

# --- tools that may be missing or other where the suite runs ------------------
REAL_PATH=$PATH
MV=$(command -v mv)
if ! "$MV" --version >/dev/null 2>&1; then         # BSD mv has no -T
    # shellcheck disable=SC2016  # the text of a script
    printf '#!/bin/bash\na=()\nfor x; do [[ "$x" == -T ]] || a+=("$x"); done\nexec %s "${a[@]}"\n' "$MV" >"$WORK/mv"
    chmod 755 "$WORK/mv"; MV="$WORK/mv"
fi
PYTHON=$(command -v python3)
if ! python3 -I -c 'import tomllib' 2>/dev/null; then   # older than 3.11: lend it a reader that knows the configs below and no more
    cat >"$WORK/python3" <<EOF
#!/bin/bash
code=\$3; shift 3
exec "$PYTHON" -I -c "import sys, types
def load(f):
    tables, at = {}, {}
    for line in f.read().decode().splitlines():
        if line.startswith('['):
            at = tables.setdefault(line.strip('[]'), {})
        elif line:
            key, value = line.split(' = ')
            if value[:1] != '\\"':
                raise ValueError(line)
            at[key.strip()] = value.strip('\\"')
    return tables
sys.modules['tomllib'] = types.ModuleType('tomllib')
sys.modules['tomllib'].load = load
\$code" "\$@"
EOF
    chmod 755 "$WORK/python3"; PYTHON="$WORK/python3"
fi

# --- identities: constants everybody knows, nobody's keys ---------------------
K=So11111111111111111111111111111111111111112
OTHER=SysvarC1ock11111111111111111111111111111111
THIRD=SysvarRent111111111111111111111111111111111
ONES=11111111111111111111111111111111             # 32 zero bytes
K_BYTES='\x06\x9b\x88\x57\xfe\xab\x81\x84\xfb\x68\x7f\x63\x46\x18\xc0\x35\xda\xc4\x39\xdc\x1a\xeb\x3b\x55\x98\xa0\xf0\x00\x00\x00\x00\x01'
OTHER_BYTES='\x06\xa7\xd5\x17\x18\xc7\x74\xc9\x28\x56\x63\x98\x69\x1d\x5e\xb6\x8b\x5e\xb8\xa3\x9b\x4b\x6d\x5c\x73\x55\x5b\x21\x00\x00\x00\x00'
THIRD_BYTES='\x06\xa7\xd5\x17\x19\x2c\x5c\x51\x21\x8c\xc9\x4c\x3d\x4a\xf1\x7f\x58\xda\xee\x08\x9b\xa1\xfd\x44\xe3\xdb\xd9\x8a\x00\x00\x00\x00'
ZERO_BYTES='\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00'
kb="vote_history-$K.bin" ob="vote_history-$OTHER.bin" tb="vote_history-$THIRD.bin"
keyfile() {                                       # <its 32 bytes>: a key file, the secret half all zeros
    local rest=$1 s="" i
    for ((i = 0; i < 32; i++)); do s="${s}0,"; done
    while [[ -n "$rest" ]]; do s="$s$((16#${rest:2:2})),"; rest=${rest:4}; done
    printf '[%s]\n' "${s%,}"
}

# --- vote-history records -----------------------------------------------------
u64() { local n=$1 i h; for ((i = 0; i < 8; i++)); do printf -v h '\\x%02x' $((n & 255)); R="$R$h"; n=$((n >> 8)); done; }
# <file> <kind> <length> <identity's bytes> <count> <root> [<slot voted in>]...
rec() {
    local f=$1 kind=$2 len=$3 id=$4 count=$5 root=$6 i; shift 6
    R="\\x0$kind\\x00\\x00\\x00"
    for ((i = 0; i < 64; i++)); do R="$R\\x07"; done
    u64 "$len"; R="$R$id"; u64 "$count"
    for i in "$@"; do u64 "$i"; done
    for ((i = 0; i < 8; i++)); do u64 0; done
    u64 "$root"
    # shellcheck disable=SC2059  # the record is all escapes
    printf "$R" >"$WORK/r/$f"
}
mkdir "$WORK/r"
for x in 900 950 2000;     do rec "K$x" 0 112 "$K_BYTES" 0 $x; done
for x in 0 999 1003 1007;  do rec "O$x" 0 112 "$OTHER_BYTES" 0 $x; done
rec T500  0 112 "$THIRD_BYTES" 0 500
rec Z900  0 112 "$ZERO_BYTES" 0 900
rec Ov    0 136 "$OTHER_BYTES" 3 990 1001 1009 1008   # Agave's form: the slots voted in, above the root
rec kind  1 112 "$K_BYTES" 0 900
rec long  0 113 "$K_BYTES" 0 900                      # one byte more than there is
rec small 0 111 "$K_BYTES" 0 900                      # shorter than any record
rec count 0 112 "$OTHER_BYTES" 1 1007                 # one slot voted in, and no place for it
{ cat "$WORK/r/O1007"; echo "left over from a longer record"; } >"$WORK/r/Otail"
head -c 100 "$WORK/r/K900" >"$WORK/r/torn"
head -c 187 "$WORK/r/K900" >"$WORK/r/short"
: >"$WORK/r/empty"
echo x >"$WORK/r/x"
check "a record is 188 bytes, as Firedancer writes it" "$(wc -c <"$WORK/r/K900" | tr -d ' ')" "188"

# --- a box --------------------------------------------------------------------
# Each group of scenarios has one, and a copy of the guard that knows it. BOX is
# the state Firedancer leaves behind when it dies on the staked identity; every
# scenario begins with a fresh one.
config() {                                        # <identity_key> <base> [<vote_history>]
    printf 'name = "fd1"\nuser = "firedancer"\n[paths]\n    base = "%s"\n    identity_key = "%s"\n' "$2" "$1" >"$CFG"
    if [[ -n "${3:-}" ]]; then printf '    vote_history = "%s"\n' "$3" >>"$CFG"; fi
}
stub() { rm -f "$BOX/bin/$1"; printf '#!/bin/bash\n%s\n' "$2" >"$BOX/bin/$1"; chmod 755 "$BOX/bin/$1"; }   # <name> <its text>
gone() { local f; for f in "$@"; do rm -rf "${D:?}/$f"; done; }                       # files that are not there
put()  { local r=$1 f; shift; for f in "$@"; do gone "$f"; cp "$WORK/r/$r" "$D/$f"; done; }   # <record> <file>...
box() {                                           # <group>
    W="$WORK/$1"; BOX="$W/box"; D="$BOX/mnt/ledger/firedancer"; CFG="$BOX/config.toml"; KEYS="$BOX/keys"; PROCS="$BOX/proc"; A="$D-vh-archive-$UTC"
    SC="" ARGS=() FAKE=90000000 PASS=0 FAIL=0
    mkdir -p "$D" "$KEYS" "$PROCS" "$BOX/bin"
    keyfile "$K_BYTES" >"$KEYS/unstaked-identity.json"
    config "$KEYS/unstaked-identity.json" "$D" "$D"
    put O1003 "$ob"; put O999 "$ob.swp"           # the staked identity's record and the one written before it
    put K900 "$kb.bak"
    put x shreds.db firedancer.log
    stub date "[[ \"\$*\" == '-u +%Y%m%dT%H%M%SZ' ]] && { echo $UTC; exit 0; }; echo \"date \$*\" >&2; exit 1"
    [[ "$MV" != "$WORK"/* ]] || ln -s "$MV" "$BOX/bin/mv"
    [[ "$PYTHON" != "$WORK"/* ]] || ln -s "$PYTHON" "$BOX/bin/python3"
    # shellcheck disable=SC2016  # the text of a script
    command -v timeout >/dev/null 2>&1 || stub timeout 'shift; k=$1 t=$2; shift 2
"$@" & p=$!
{ sleep "$t"; kill $p; sleep "$k"; kill -KILL $p; } >/dev/null 2>&1 & w=$!
wait $p; kill $w 2>/dev/null'
    mv "$BOX" "$W/template"
    # The copy: its /proc, its PATH, shorter waits (1 s for TERM, 0.5 s for KILL, 2.5 s for the step that stops programs).
    sed -e "s|^PROC=/proc\$|PROC=$PROCS|" -e "s|^PATH=/usr/local/sbin:.*|PATH=$BOX/bin:$REAL_PATH|" \
        -e 's/time\.sleep(0\.1)/time.sleep(0.05)/' -e 's/timeout -k 1 5 /timeout -k 0.3 2.5 /' "$GUARD" >"$W/guard.sh"
    if [[ "$(grep -c /proc "$W/guard.sh")|$(grep -cx "PROC=$PROCS" "$W/guard.sh")" != "1|1" ]]; then
        check "the copy of the guard has no /proc but this suite's" "it has" "it has not"
        return 1
    fi
}
sweep() {                                         # the processes of a scenario that are still there
    local e
    for e in "$PROCS"/*; do
        if [[ -e "$e/kid" || "$(readlink "$e/exe" 2>/dev/null)" == "$W"/* ]]; then kill -KILL "${e##*/}" 2>/dev/null; fi
    done
}
sc() {                                            # <name>: a scenario
    sweep
    SC="[$1]"; ARGS=("$K" "$D" "$CFG")
    rm -rf "$BOX"; cp -Rp "$W/template" "$BOX"
}

# --- what is asked of the guard -----------------------------------------------
says() {                                          # <line>...: exit code 0, exactly these lines, no whole key in them
    local want="" l
    for l in "$@"; do want="$want${want:+$NL}deeploy-fd-guard: $l"; done
    OUT=$("$BASH" "$W/guard.sh" ${ARGS[@]+"${ARGS[@]}"} 2>&1)
    check "$SC exit code 0" "$?" "0"
    check "$SC says: $*" "$OUT" "$want"
    case "$OUT" in *"$K"*|*"$OTHER"*|*"$THIRD"*) l=yes ;; *) l=no ;; esac
    check "$SC prints a whole key" "$l" "no"
}
listing() { ( cd "$BOX/mnt" && ls -lniR . && find . -type f -exec cksum {} + ) 2>/dev/null; }
still() {                                         # <line>...: it says so and changes nothing
    local before; before=$(listing)
    says "$@"
    check "$SC changes nothing" "$(listing)" "${before:-nothing could be listed}"
}
names() { ( cd "$1" 2>/dev/null && shopt -s nullglob dotglob && printf '%s ' * ); }   # what a folder holds
holds() { check "$SC the files" "$(names "$D")" "$*"; }
like()  { check "$SC $1 is the record $2" "$(cmp -s "$1" "$WORK/r/$2" && echo yes || echo no)" "yes"; }   # <file> <record>
inode() { local i; read -r i _ <<<"$(ls -di "$1" 2>/dev/null)"; printf '%s' "$i"; }

BAK="vote_history-So11.bin.bak renamed back to vote_history-So11.bin"
SWP="vote_history-So11.bin.swp renamed back to vote_history-So11.bin"
THERE="vote_history-So11.bin is there: nothing to do"
REFUSE="neither vote_history-So11.bin nor its .bin.bak is there, its .bin.swp is not a record of So11: nothing done, Firedancer will refuse to start"
CLEAN="there is no vote_history file: nothing to do"
UNREAD="the config or its identity's key file could not be read: nothing done"
FORM="the identity or the folder it was given is not of its form: nothing done"
NONE="no other is here"
TO1003="the others: up to slot 1003"
newest() { echo "vote_history-$1.bin.swp is the newest record of $2's votes here (up to slot $3; $4)"; }   # <the file's> <whose> <slot> <the others>

# --- the processes ------------------------------------------------------------
FD=/opt/firebam/v26.11.3/bin/firedancer
entry() {                                         # <pid> <program> <cgroup> <a file it has mapped> <argument>...: one of this suite's /proc; - is the usual one
    local e="$PROCS/$1" exe=$2 cg=$3 map=$4; shift 4
    if [[ "$exe" == - ]]; then exe=$FD; fi
    if [[ "$cg" == - ]]; then cg=/user.slice/user-0.slice/session-3.scope; fi
    if [[ "$map" == - ]]; then map=/usr/lib/x86_64-linux-gnu/libc.so.6; fi
    mkdir "$e"; ln -s "$exe" "$e/exe"
    printf '%s\0' "$exe" "$@" >"$e/cmdline"
    printf '0::%s\n' "$cg" >"$e/cgroup"
    printf '7f0000000000-7f0040000000 rw-s 00000000 00:2f 71   %s\n' "$exe" "$map" >"$e/maps"
}
fake() { FAKE=$((FAKE + 1)); PID=$FAKE; entry "$PID" "$@"; }   # no process at all: its number is above any the kernel gives out
kid() {                                           # <how it takes a TERM> <what entry takes after the pid>: a child of this suite, to be stopped
    local how=$1; shift
    rm -f "$W/pid"
    (
        case "$how" in
            dies)    sleep 30 & ;;
            ignores) trap '' TERM; sleep 30 & ;;
            lingers) bash -c 'trap "sleep 0.3; : >\"$0\"; exit" TERM; while :; do sleep 0.05; done' "$W/by-itself" & ;;
            asleep)  sleep 30 & kill -STOP $! ;;
        esac
        echo $! >"$W/pid.new"; mv "$W/pid.new" "$W/pid"
        wait $!
        rm -rf "${PROCS:?}/$!"                    # its line goes when it does
    ) >/dev/null 2>&1 &
    for _ in {1..500}; do [[ -s "$W/pid" ]] && break; sleep 0.01; done
    PID=$(cat "$W/pid")
    entry "$PID" "$@"; : >"$PROCS/$PID/kid"
}
there()   { if [[ -e "$PROCS/$1" ]]; then echo yes; else echo no; fi; }
stopped() { echo "pid $1 (firedancer $2) ${3:-was stopped}: Firedancer cannot start while it holds its shared memory"; }   # <pid> <command> [<how>]
runs()    { echo "Firedancer runs (pid $1): nothing done"; }

# ============================================================================
# K's own file, and what the guard is given
# ============================================================================
group_history() {
    local x i
    sc bak-only
    i=$(inode "$D/$kb.bak")
    says "$BAK"
    holds "firedancer.log shreds.db $kb $ob $ob.swp "
    check "$SC renamed, not copied" "$(inode "$D/$kb")" "$i"
    like "$D/$kb" K900; like "$D/$ob" O1003
    still "$THERE"                                # the next start

    sc bak-empty; put empty "$kb.bak"
    says "$BAK"
    like "$D/$kb" empty

    sc bin; mv "$D/$kb.bak" "$D/$kb";               still "$THERE"
    sc both; put K950 "$kb";                        still "$THERE"
    sc neither; gone "$kb.bak";                     still "$REFUSE"
    sc foreign-only; gone "$kb.bak" "$ob"; put O1003 "$ob.bak"; still "$REFUSE"
    sc empty-folder; rm -rf "$D"; mkdir "$D";       still "$CLEAN"
    sc no-vote-history; gone "$kb.bak" "$ob" "$ob.swp"; put x my-vote_history-notes; still "$CLEAN"
    sc no-folder; rm -rf "$D";                      still "there is no folder $D: nothing done"

    sc appears                                    # the target appears between the look and the rename
    stub mv "echo planted >'$D/$kb'${NL}exec '$MV' \"\$@\""
    says "vote_history-So11.bin.bak was NOT renamed to vote_history-So11.bin"
    check "$SC the planted file is untouched" "$(cat "$D/$kb")" "planted"
    like "$D/$kb.bak" K900
    sc mv-fails; stub mv 'exit 1';                  still "vote_history-So11.bin.bak was NOT renamed to vote_history-So11.bin"
    sc mv-lies;  stub mv 'exit 0';                  still "vote_history-So11.bin.bak was NOT renamed to vote_history-So11.bin"

    sc bak-link;     gone "$kb.bak"; ln -s "$ob" "$D/$kb.bak"; still "$REFUSE"
    sc bak-folder;   gone "$kb.bak"; mkdir "$D/$kb.bak";       still "$REFUSE"
    sc bin-dangling; ln -s /nosuch "$D/$kb";                   still "$THERE"

    # Whose config it is: anything but K's, and nothing at all is done, not even to a leftover program.
    sc other-identity; keyfile "$OTHER_BYTES" >"$KEYS/other.json"; config "$KEYS/other.json" "$D" "$D"; fake - - - watch
    still "the config's identity is Sysv, not So11: nothing done"
    sc other-identity-in-its-file; keyfile "$OTHER_BYTES" >"$KEYS/unstaked-identity.json"
    still "the config's identity is Sysv, not So11: nothing done"
    sc other-k; ARGS[0]=$THIRD
    still "the config's identity is So11, not Sysv: nothing done"
    sc other-identity-same-start; keyfile "$THIRD_BYTES" >"$KEYS/unstaked-identity.json"; ARGS[0]=$OTHER   # the same first 4 characters
    still "the config's identity is Sysv, not Sysv: nothing done"
    sc any-file-name; mv "$KEYS/unstaked-identity.json" "$KEYS/mainnet-validator-keypair.json"; config "$KEYS/mainnet-validator-keypair.json" "$D" "$D"
    says "$BAK"                                   # the key decides, not the name of its file
    sc default-folder; config "$KEYS/unstaked-identity.json" "$D"   # no vote_history in the config: Firedancer uses base
    says "$BAK"
    sc other-folder; mkdir "$BOX/mnt/vh"; mv "$D/$kb.bak" "$BOX/mnt/vh/"; config "$KEYS/unstaked-identity.json" "$D" "$BOX/mnt/vh"; ARGS[1]="$BOX/mnt/vh"
    says "$BAK"
    check "$SC in that folder" "$(names "$BOX/mnt/vh")" "$kb "
    sc folder-elsewhere; mkdir "$BOX/mnt/vh"; config "$KEYS/unstaked-identity.json" "$D" "$BOX/mnt/vh"; fake - - - watch
    still "the config keeps the vote history elsewhere, not in $D: nothing done"
    sc folder-longer; config "$KEYS/unstaked-identity.json" "$D" "$D-2"   # its name only begins like the right one's
    still "the config keeps the vote history elsewhere, not in $D: nothing done"
    sc base-elsewhere; config "$KEYS/unstaked-identity.json" "$BOX/mnt/vh"
    still "the config keeps the vote history elsewhere, not in $D: nothing done"
    sc base-alone-elsewhere; config "$KEYS/unstaked-identity.json" "$BOX/mnt/vh" "$D"
    says "$BAK"

    # What the unit gives it.
    sc no-arguments; ARGS=();                       still "$FORM"
    sc one-argument; ARGS=("$K");                   still "$FORM"
    sc no-config-argument; ARGS=("$K" "$D");        still "$UNREAD"
    for x in "${K}1234567" "${K:0:31}" "${K:0:42}0" "${K:0:42}/" ""; do
        sc "k '$x'"; ARGS[0]=$x;                    still "$FORM"
    done
    for x in mnt/ledger "/mnt/a b" /mnt/ledger/../ledger /mnt/ledger/ /mnt//ledger / "/mnt/\$x" ""; do
        sc "folder '$x'"; ARGS[1]=$x;               still "$FORM"
    done
    sc no-file; ARGS[2]=/nosuch.toml;               still "$UNREAD"
    sc bad-toml; echo 'x = [' >>"$CFG";             still "$UNREAD"
    sc no-paths; printf 'name = "fd1"\n' >"$CFG";   still "$UNREAD"
    sc no-identity; printf '[paths]\nbase = "%s"\n' "$D" >"$CFG"; still "$UNREAD"
    sc no-base; printf '[paths]\nidentity_key = "%s"\n' "$KEYS/unstaked-identity.json" >"$CFG"; still "$UNREAD"
    sc no-key; rm "$KEYS/unstaked-identity.json";   still "$UNREAD"
    sc unreadable-leftover; rm "$KEYS/unstaked-identity.json"; fake - - - watch; still "$UNREAD"
    for x in '[1,2,3]' '"abc"' '{}' "[$(seq -s, 1 63 | sed 's/,$//')]" "[$(seq -s, 1 65 | sed 's/,$//')]" "[$(seq -s, 200 263 | sed 's/,$//')]" ''; do
        sc "bad-key ${x:0:12}"; printf '%s\n' "$x" >"$KEYS/unstaked-identity.json"; still "$UNREAD"
    done
    sc no-python; stub python3 'exit 127';          still "$UNREAD"

    sc zeros; keyfile "$ZERO_BYTES" >"$KEYS/unstaked-identity.json"; ARGS[0]=$ONES   # zero bytes in front are ones in base58
    put x "vote_history-$ONES.bin.bak"
    says "vote_history-1111.bin.bak renamed back to vote_history-1111.bin"
    holds "firedancer.log shreds.db vote_history-$ONES.bin $kb.bak $ob $ob.swp "
}

# ============================================================================
# K's .bin.swp, and another identity's newest record
# ============================================================================
group_records() {
    local x i
    sc swp-back; gone "$kb.bak" "$ob"; put K950 "$kb.swp"; put O1003 "$ob.bak"   # Firedancer died in the set-identity back to K
    i=$(inode "$D/$kb.swp")
    says "$SWP"
    holds "firedancer.log shreds.db $kb $ob.bak $ob.swp "
    check "$SC renamed, not copied" "$(inode "$D/$kb")" "$i"
    like "$D/$kb" K950
    still "$THERE"
    sc swp-back-early; gone "$kb.bak"; put K950 "$kb.swp"   # the same, one rename earlier: the other's .bin is not a .bin.bak yet
    says "$SWP"
    holds "firedancer.log shreds.db $kb $ob $ob.swp "
    sc swp-alone; gone "$kb.bak" "$ob" "$ob.swp"; put K950 "$kb.swp"
    says "$SWP"
    holds "firedancer.log shreds.db $kb "
    sc swp-and-bak; put K950 "$kb.swp"            # the .bin.bak first
    says "$BAK"
    holds "firedancer.log shreds.db $kb $kb.swp $ob $ob.swp "
    sc swp-and-bin; gone "$kb.bak"; put K950 "$kb.swp"; put K900 "$kb"; still "$THERE"
    for x in empty torn short kind long small x; do
        sc "swp-$x"; gone "$kb.bak"; put "$x" "$kb.swp"; still "$REFUSE"
    done
    sc swp-link;       gone "$kb.bak"; ln -s "$WORK/r/K950" "$D/$kb.swp"; still "$REFUSE"
    sc swp-folder;     gone "$kb.bak"; mkdir "$D/$kb.swp"; still "$REFUSE"
    sc swp-bak-link;   gone "$kb.bak"; put K950 "$kb.swp"; ln -s /nosuch "$D/$kb.bak"; still "$REFUSE"
    sc swp-bak-folder; gone "$kb.bak"; put K950 "$kb.swp"; mkdir "$D/$kb.bak"; still "$REFUSE"
    sc swp-elsewhere;  gone "$kb.bak"; put K950 "$ob.swp"; still "$REFUSE"                  # K's record under the other's name
    sc swp-old-other;  gone "$kb.bak" "$ob.swp"; put O999 "$kb.swp"; still "$REFUSE"        # the other's older record under K's name
    sc swp-mv-fails;   gone "$kb.bak"; put K950 "$kb.swp"; stub mv 'exit 1'
    still "vote_history-So11.bin.swp was NOT renamed to vote_history-So11.bin"
    sc swp-zeros; gone "$kb.bak"; keyfile "$ZERO_BYTES" >"$KEYS/unstaked-identity.json"; ARGS[0]=$ONES; put Z900 "vote_history-$ONES.bin.swp"
    says "vote_history-1111.bin.swp renamed back to vote_history-1111.bin"

    sc lone; gone "$ob"; put O1007 "$ob.swp"      # Firedancer died in the set-identity to the staked one
    i=$(inode "$D/$ob.swp")
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$BAK"
    holds "firedancer.log shreds.db $kb "
    check "$SC moved, name kept" "$(names "$A")|$(inode "$A/$ob.swp")" "$ob.swp |$i"
    like "$A/$ob.swp" O1007
    still "$THERE"
    sc lone-bin; mv "$D/$kb.bak" "$D/$kb"; gone "$ob"; put O1007 "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$THERE"
    holds "firedancer.log shreds.db $kb "
    sc lone-nothing-else; gone "$kb.bak" "$ob"; put O1007 "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$CLEAN"
    holds "firedancer.log shreds.db "
    sc newer-than-bin; put O1007 "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$TO1003"): moved to $A" "$BAK"
    holds "firedancer.log shreds.db $kb $ob "
    sc newer-than-bak; gone "$ob"; put O1003 "$ob.bak"; put O1007 "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$TO1003"): moved to $A" "$BAK"
    holds "firedancer.log shreds.db $kb $ob.bak "
    sc newer-than-both; put O999 "$ob.bak"; put O1007 "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$TO1003"): moved to $A" "$BAK"
    sc older-than-one; put O1007 "$ob.bak"; put O1003 "$ob.swp"; put O999 "$ob"
    says "$BAK"
    holds "firedancer.log shreds.db $kb $ob $ob.bak $ob.swp "
    sc equal; put O1003 "$ob.swp"
    says "$BAK"
    holds "firedancer.log shreds.db $kb $ob $ob.swp "
    sc others-unreadable; put torn "$ob"; put O0 "$ob.swp"   # slot 0 is more than nothing
    says "$(newest Sysv Sysv 0 "$NONE"): moved to $A" "$BAK"
    sc others-folder; gone "$ob"; mkdir "$D/$ob.bak"; put O1007 "$ob.swp"   # a folder of that name is no record
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$BAK"
    sc voted-above-root; gone "$ob"; put Ov "$ob.swp"; put O1007 "$ob.bak"   # voted in 1009, root 990
    says "$(newest Sysv Sysv 1009 "the others: up to slot 1007"): moved to $A" "$BAK"
    sc voted-in-bak; gone "$ob"; put Ov "$ob.bak"; put O1007 "$ob.swp"
    says "$BAK"
    sc tail; gone "$ob"; put Otail "$ob.swp"
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$BAK"
    for x in count empty torn x K950; do
        sc "lone-$x"; gone "$ob"; put "$x" "$ob.swp"
        says "$BAK"
        holds "firedancer.log shreds.db $kb $ob.swp "
    done
    sc lone-link; gone "$ob" "$ob.swp"; ln -s "$WORK/r/O1007" "$D/$ob.swp"
    says "$BAK"
    holds "firedancer.log shreds.db $kb $ob.swp "
    sc under-k-name; gone "$ob" "$ob.swp"; put O1007 "$kb.swp"   # the other's newest record under K's name
    says "$(newest So11 Sysv 1007 "$NONE"): moved to $A" "$BAK"
    holds "firedancer.log shreds.db $kb "
    sc k-own-newer; gone "$ob" "$ob.swp"; put K2000 "$kb.swp"   # K's own is never moved
    says "$BAK"
    holds "firedancer.log shreds.db $kb $kb.swp "
    sc two; gone "$ob"; put O1007 "$ob.swp"; put T500 "$tb.swp"
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$(newest Sysv Sysv 500 "$NONE"): moved to $A" "$BAK"
    check "$SC both kept" "$(names "$A")" "$ob.swp $tb.swp "
    sc kept-name-taken; gone "$ob"; put O1007 "$ob.swp"; mkdir "$A"; echo old >"$A/$ob.swp"
    says "$(newest Sysv Sysv 1007 "$NONE"): NOT moved to $A, the next set-identity to it loses it" "$BAK"
    check "$SC the older one is untouched" "$(cat "$A/$ob.swp")" "old"
    holds "firedancer.log shreds.db $kb $ob.swp "
    sc kept-no-folder; gone "$ob"; put O1007 "$ob.swp"; echo file >"$A"
    says "$(newest Sysv Sysv 1007 "$NONE"): NOT moved to $A, the next set-identity to it loses it" "$BAK"
    holds "firedancer.log shreds.db $kb $ob.swp "
    for x in 'exit 0' "exec cp -- \"\${@: -2}\"" "exec rm -- \"\${@: -2:1}\""; do   # an mv that lies, one that copies, one that loses the file
        sc "kept, mv is '$x'"; gone "$ob"; put O1007 "$ob.swp"
        stub mv "case \"\$*\" in *archive*) $x ;; esac${NL}exec '$MV' \"\$@\""
        says "$(newest Sysv Sysv 1007 "$NONE"): NOT moved to $A, the next set-identity to it loses it" "$BAK"
    done
    sc kept-other-folder; mkdir "$BOX/mnt/vh"; mv "$D/$kb.bak" "$BOX/mnt/vh/"; cp "$WORK/r/O1007" "$BOX/mnt/vh/$ob.swp"
    config "$KEYS/unstaked-identity.json" "$D" "$BOX/mnt/vh"; ARGS[1]="$BOX/mnt/vh"
    says "$(newest Sysv Sysv 1007 "$NONE"): moved to $BOX/mnt/vh-vh-archive-$UTC" "$BAK"
    check "$SC beside that folder" "$(names "$BOX/mnt/vh-vh-archive-$UTC")" "$ob.swp "
}

# ============================================================================
# Firedancer runs: nothing
# ============================================================================
group_running() {
    local x p
    for x in run run1 dev dev1; do
        sc "live-$x"; gone "$ob"; put O1007 "$ob.swp"; fake - - - "$x"
        still "$(runs "$PID")"
        rm -rf "${PROCS:?}/$PID"                  # it is gone, and the work is done
        says "$(newest Sysv Sysv 1007 "$NONE"): moved to $A" "$BAK"
    done
    sc live-deleted; fake "$FD (deleted)" - - run;   still "$(runs "$PID")"   # its file is gone: an upgrade over it
    sc live-options-first; fake - - - --config /opt/firebam/v26.11.3/config.toml run; still "$(runs "$PID")"
    for x in firedancer-dev fdctl fddev; do
        sc "live-$x"; fake "/usr/local/bin/$x" - - run; still "$(runs "$PID")"
    done
    sc live-two; entry 90000001 - - - run1; entry 9000002 - - - run; still "$(runs 9000002)"
    # any of its programs in solana.service is Firedancer itself
    sc in-unit;      fake - /system.slice/solana.service - watch;   still "$(runs "$PID")"
    sc under-unit;   fake - /system.slice/solana.service/x - watch; still "$(runs "$PID")"
    sc in-unit-v1;   fake - - - watch; printf '1:name=systemd:/system.slice/solana.service\n0::/x\n' >"$PROCS/$PID/cgroup"; still "$(runs "$PID")"
    sc stray-beside; fake - - - watch; p=$PID; fake - - - run;    still "$(runs "$PID")"
    check "$SC the other is left alone" "$(there "$p")" "yes"
    for x in get-identity running run2; do        # a call of its command line that has none of the memory mapped
        sc "cli-$x"; fake - - - "$x"
        says "$BAK"
    done
    sc other-program; fake /usr/local/bin/notfiredancer - - run watch
    says "$BAK"
    sc look-fails; stub python3 "[[ \"\${!#}\" != look ]] || exit 1${NL}exec '$PYTHON' \"\$@\""
    still "the processes could not be looked at: nothing done"
}

# ============================================================================
# Leftover programs
# ============================================================================
group_leftovers() {
    local x p
    for x in watch monitor; do
        sc "leftover-$x"; kid dies - - - "$x"
        says "$BAK" "$(stopped "$PID" $x)"
        check "$SC it is gone" "$(there "$PID")" "no"
        still "$THERE"
    done
    for x in get-identity set-identity; do
        sc "holds-$x"; kid dies - - /mnt/.fd/.gigantic/fd1_votor.wksp $x
        says "$BAK" "$(stopped "$PID" $x)"
        check "$SC it is gone" "$(there "$PID")" "no"
    done
    sc holds-deleted; kid dies - - "/mnt/.fd/.gigantic/fd1_votor.wksp (deleted)" get-identity
    says "$BAK" "$(stopped "$PID" get-identity)"
    sc holds-elsewhere; fake - - /mnt/.fdx/x get-identity    # not Firedancer's shared memory
    says "$BAK"
    sc holds-other-program; fake /usr/local/bin/tool - /mnt/.fd/.gigantic/x watch
    says "$BAK"
    sc options-first; kid dies - - - --config /opt/firebam/v26.11.3/config.toml watch   # the line names the command, not a path
    says "$BAK" "$(stopped "$PID" watch)"
    sc no-command; kid dies - - /mnt/.fd/.gigantic/x /etc/a.json "$OTHER"   # nothing of its arguments is printed
    says "$BAK" "$(stopped "$PID" "without a command")"
    sc dev; kid dies /usr/local/bin/firedancer-dev - - monitor
    says "$BAK" "$(stopped "$PID" monitor)"
    sc two; kid dies - - - watch; p=$PID; kid dies - - - monitor
    if (( p < PID )); then says "$BAK" "$(stopped "$p" watch)" "$(stopped "$PID" monitor)"
    else says "$BAK" "$(stopped "$PID" monitor)" "$(stopped "$p" watch)"; fi
    check "$SC both are gone" "$(there "$p") $(there "$PID")" "no no"
    for x in /system.slice/xsolana.service /system.slice/solana.service2 /system.slice/solanaXservice; do
        sc "in $x"; kid dies - $x - watch       # another unit
        says "$BAK" "$(stopped "$PID" watch)"
    done
}
group_waits() {
    local t
    sc lingers; kid lingers - - - watch           # it ends by itself, within its time
    says "$BAK" "$(stopped "$PID" watch)"
    check "$SC by its own end: TERM, not KILL" "$([[ -e "$W/by-itself" ]] && echo yes || echo no)" "yes"
    sc ignores; kid ignores - - - watch
    says "$BAK" "$(stopped "$PID" watch "was killed")"
    check "$SC it is gone" "$(there "$PID")" "no"
    sc asleep; kid asleep - - - watch           # Ctrl-Z: TERM waits, KILL does not
    says "$BAK" "$(stopped "$PID" watch "was killed")"
    sc immortal; fake - - - watch               # no signal reaches it: the line says so, and the start goes on
    says "$BAK" "$(stopped "$PID" watch "was NOT stopped")"
    sc hangs; stub python3 "[[ \"\${!#}\" != stop ]] || { trap '' TERM; sleep 8 >/dev/null 2>&1; }${NL}exec '$PYTHON' \"\$@\""
    t=$SECONDS
    says "$BAK"                                   # the step hangs, and is ended
    t=$((SECONDS - t))
    check "$SC ended within its limit" "$((t <= 5))" "1"
}

# ============================================================================
# The same against the kernel's own /proc, of children of this suite (Linux)
# ============================================================================
# real <folder> <argument>...: bash under the name firedancer, which waits without a child of its own; its line is a link to the real one
real() {
    local d=$1; shift
    mkdir -p "$d"; cp "$(command -v bash)" "$d/firedancer"; mkfifo "$W/fifo" 2>/dev/null
    "$d/firedancer" -c "while :; do read -r -t 1 x <>'$W/fifo'; done" "$@" >/dev/null 2>&1 &
    PID=$!; disown "$PID"
    for _ in {1..500}; do [[ "$(readlink "/proc/$PID/exe")" == "$d/firedancer" ]] && break; sleep 0.01; done
    ln -s "/proc/$PID" "$PROCS/$PID"
}
alive() { if readlink "/proc/$1/exe" >/dev/null 2>&1; then echo yes; else echo no; fi; }   # a zombie has no exe
group_kernel() {
    if [[ ! -r /proc/self/maps ]]; then check "no /proc on this system, so these four scenarios do not run: macOS" "$(uname)" "Darwin"; return 0; fi
    sc real-run; real "$BOX/opt" run
    still "$(runs "$PID")"
    check "$SC it is alive" "$(alive "$PID")" "yes"
    sc real-deleted; real "$BOX/opt" run; rm "$BOX/opt/firedancer"
    check "$SC its program is gone" "$(readlink "/proc/$PID/exe")" "$BOX/opt/firedancer (deleted)"
    still "$(runs "$PID")"
    kill -KILL "$PID"
    sc real-watch; real "$BOX/opt" watch
    says "$BAK" "$(stopped "$PID" watch)"
    check "$SC it is gone" "$(alive "$PID")" "no"
    sc real-holds; real "$BOX/mnt/.fd/.gigantic" get-identity   # a file of /mnt/.fd is mapped: its own program
    says "$BAK" "$(stopped "$PID" get-identity)"
    check "$SC it is gone" "$(alive "$PID")" "no"
}

# ============================================================================
# The install: lib/fdguard.sh
# ============================================================================
group_install() {
    local want x
    export DEEPLOY_STATE_DIR="$W/state" DEEPLOY_BACKUP_DIR="$W/backups" DEEPLOY_LOG_DIR="$W/logs" FD_SBIN="$W/sbin" FD_UNIT_DIR="$W/units"
    export NONINTERACTIVE=1 DEEPLOY_COLOR=never
    unset FIREBAM_TAG LEDGER_MOUNT
    # shellcheck source-path=SCRIPTDIR source=../deeploy.sh
    source "$ROOT/deeploy.sh"
    # shellcheck disable=SC2034  # read by common.sh
    DRY_RUN=0; common_init
    CALLS="$W/calls"; : >"$CALLS"
    systemctl() { echo "systemctl $*" >>"$CALLS"; }
    # The whole unit, so that every line of it is a decision. <K> <folder> <config>
    unit() { printf '%s\n' \
        '[Unit]' \
        'Description=DeePloy start guard: what Firedancer needs to start again on the sync identity' \
        'Before=solana.service' "RequiresMountsFor=$2" 'StartLimitIntervalSec=0' \
        '[Service]' 'Type=oneshot' "ExecStart=$W/sbin/deeploy-fd-guard.sh $1 $2 $3" 'TimeoutStartSec=10' 'TimeoutStartFailureMode=kill' \
        '[Install]' 'WantedBy=solana.service'; }
    bare() { grep -vE '^(#|$)'; }                 # without comments and empty lines

    state_set sync_pubkey "$K"
    check "the unit: the sync identity, the data directory and the config, by default" "$(fd_guard_unit_text | bare)" \
        "$(unit "$K" /mnt/ledger/firedancer "/opt/firebam/${DEEPLOY_PIN_FIREBAM_TAG:-?}/config.toml")"
    state_set sync_pubkey "$OTHER"; state_set fd_base /mnt/data/firedancer; state_set firebam_tag v26.12.1
    check "  other values: another identity, the single data volume, another release" "$(fd_guard_unit_text | bare)" \
        "$(unit "$OTHER" /mnt/data/firedancer /opt/firebam/v26.12.1/config.toml)"
    state_set fd_config /etc/firebam/config.toml
    check "  other values: a config of its own place" "$(fd_guard_unit_text | bare)" "$(unit "$OTHER" /mnt/data/firedancer /etc/firebam/config.toml)"
    check "the script's text is the file in share/" "$(fd_guard_text | cksum)" "$(cksum <"$GUARD")"
    check "asking for the text changes nothing" "$(names "$W/sbin")$(names "$W/units")$(cat "$CALLS")" ""

    ( fd_guard_install ) >"$W/out" 2>&1
    check "install: goes on" "$?" "0"
    check "  the script is the one in share/, the one these scenarios ran" "$(cmp -s "$W/sbin/deeploy-fd-guard.sh" "$GUARD" && echo same || echo differs)" "same"
    check "  the modes" "$(deeploy_path_mode "$W/sbin/deeploy-fd-guard.sh") $(deeploy_path_mode "$W/units/deeploy-fd-guard.service")" "755 644"
    check "  the unit" "$(cmp -s <(fd_guard_unit_text) "$W/units/deeploy-fd-guard.service" && echo same || echo differs)" "same"
    check "  systemd: the new unit is read, then enabled; nothing is started" "$(tr '\n' '|' <"$CALLS")" "systemctl daemon-reload|systemctl enable deeploy-fd-guard.service|"
    ( fd_guard_install ) >"$W/out" 2>&1
    check "install again: no file is rewritten" "$?|$(grep -c Updated "$W/out")" "0|0"
    ( python3() { return 1; }; fd_guard_install ) >"$W/out" 2>&1
    check "a python3 without tomllib: it warns, and goes on" "$?|$(grep -c 'the start guard reads' "$W/out")" "0|1"
    ( python3() { return 0; }; fd_guard_install ) >"$W/out" 2>&1
    check "  control: with it, no warning" "$?|$(grep -c 'WARN' "$W/out")" "0|0"

    for x in sync_pubkey fd_base fd_config; do
        rm -rf "$W/sbin" "$W/units"; : >"$CALLS"
        case $x in sync_pubkey) want=$(state_get $x); state_set $x "${want}0" ;; *) want=$(state_get $x); state_set $x "$want; reboot" ;; esac
        ( fd_guard_install ) >"$W/out" 2>&1
        check "a malformed $x: refused, nothing written" "$?|$(grep -c "missing or malformed in the state: $x\$" "$W/out")|$(names "$W/sbin")$(names "$W/units")$(cat "$CALLS")" "1|1|"
        state_set $x "$want"
    done
    state_clear sync_pubkey
    ( fd_guard_install ) >"$W/out" 2>&1
    check "phase 5 recorded no identity: refused, nothing written" "$?|$(names "$W/sbin")$(names "$W/units")$(cat "$CALLS")" "1|"
    state_set sync_pubkey "$K"
    # shellcheck disable=SC2034  # read by lib/fdguard.sh
    ( FD_SHARE="$W/nothing"; fd_guard_install ) >"$W/out" 2>&1
    check "no script in share/: refused, nothing written" "$?|$(grep -c 'not a whole DeePloy checkout' "$W/out")|$(names "$W/sbin")$(names "$W/units")$(cat "$CALLS")" "1|1|"
    # shellcheck disable=SC2034  # read by common.sh
    ( DRY_RUN=1; fd_guard_install ) >"$W/out" 2>&1
    check "dry run: nothing written, nothing run" "$?|$(names "$W/sbin")$(names "$W/units")$(cat "$CALLS")" "0|"
}

# ============================================================================
# The groups run side by side, each with its own box and its own copy.
# ============================================================================
GROUPS_ALL="history records running leftovers waits kernel install"
for g in $GROUPS_ALL; do
    ( if box "$g"; then "group_$g"; sweep; fi; echo "$PASS $FAIL" >"$WORK/$g.tally" ) >"$WORK/$g.out" 2>&1 &
done
wait
for g in $GROUPS_ALL; do
    echo "== $g =="
    cat "$WORK/$g.out"
    if read -r p f <"$WORK/$g.tally" 2>/dev/null && (( p + f > 0 )); then
        PASS=$((PASS + p)); FAIL=$((FAIL + f))
        check "the group $g ran to its end" "yes" "yes"
    else
        check "the group $g ran to its end" "no" "yes"
    fi
done

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
