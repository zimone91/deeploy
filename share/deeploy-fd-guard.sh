#!/bin/bash
# ============================================================================
# DeePloy — deeploy-fd-guard.sh   (CLIENT=firebam: the start guard)
# deeploy-fd-guard.service runs this before every start of solana.service, the
# automatic restarts too, so that Firedancer comes back by itself after it died
# on the staked identity or in the middle of a set-identity.
#
#   deeploy-fd-guard.sh <K> <folder> <config>
#     <K>       the pubkey Firedancer boots with: the sync identity, which
#               never votes
#     <folder>  where Firedancer keeps its vote history
#     <config>  Firedancer's config. It has to name K's key file and <folder>;
#               if it names others, nothing at all is done.
#
# What it does, and only while no Firedancer runs (line numbers: Firedancer's
# src/discof/votor/fd_votor_tile.c at 6805ad35):
#
# 1. K's vote-history file. Without vote_history-K.bin, beside any other
#    vote_history-* file, Firedancer does not start as K (2907-2916), and after
#    three attempts solana.service stays failed. A set-identity away from K
#    renames that file (2176); the one back to K brings it back only at its end
#    (1279).
#      vote_history-K.bin is there              nothing
#      it is missing, its .bin.bak is there     .bin.bak -> .bin
#          Firedancer died on the staked identity; its own guide says to do this
#          (book/guide/failover.md, "Restarts")
#      both are missing, its .bin.swp is a      .bin.swp -> .bin
#      record of K's
#          Firedancer died in the set-identity back to K; this is the step it
#          did not get to (1279)
#      anything else                            nothing; the line says whether
#                                               Firedancer will refuse to start
# 2. Another identity's .bin.swp, when it is the newest record here of that
#    identity's votes: Firedancer died in a set-identity to it, and the next one
#    would replace the file without a word (2174). It is moved, under its own
#    name, to a new folder <folder>-vh-archive-<UTC>. An older one, an empty one
#    and K's own stay.
# 3. A leftover Firedancer program. Firedancer does not start while one holds
#    its shared memory (/mnt/.fd), and a forgotten `firedancer watch` does:
#    watch, monitor and every other of its programs with that memory mapped get
#    TERM, and KILL after 2 s.
#
# No other vote-history file is touched and nothing is deleted. Every action is
# one line in the journal, with the first 4 characters of a key. The exit code
# is always 0: this never holds a start back.
# ============================================================================
set -u
export LC_ALL=C
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
PROC=/proc

# <config> -> "<the pubkey of its identity_key> <the folder of its vote history>".
# Of the 64 numbers in the key file only the last 32 are used, the pubkey's, and
# none of the 64 leaves this program.
IFS= read -r -d '' IDENTITY << 'EOF'
import json, sys, tomllib
with open(sys.argv[1], 'rb') as f:
    paths = tomllib.load(f)['paths']
with open(paths['identity_key']) as f:
    k = json.load(f)
if not (isinstance(k, list) and len(k) == 64 and all(isinstance(x, int) and 0 <= x <= 255 for x in k)):
    sys.exit(1)
b = bytes(k[32:])
n, s = int.from_bytes(b, 'big'), ''
while n:
    n, r = divmod(n, 58)
    s = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz'[r] + s
print('1' * (len(b) - len(b.lstrip(b'\0'))) + s, paths.get('vote_history') or paths['base'])
EOF

# <folder> <K> -> one line for each of:
#   own     K's .bin.swp is a record of K's
#   keep <file> <4 characters of X> <slot> <other>
#           <file> is a .bin.swp and a record of another identity X, up to <slot>:
#           more than any .bin or .bin.bak of X's here covers (<other>: the
#           highest slot they do, -1 when there is none)
# A record (src/choreo/votor/ag_vote_history_serde.h): u32 kind 0, 64 bytes of
# signature, at 68 the u64 length of the rest, at 76 the identity, at 108 the
# count and at 116 the slots voted in, and as its last 8 bytes the root. What
# follows in the file is ignored. Firedancer writes a root alone: "no vote at or
# below it".
IFS= read -r -d '' RECORDS << 'EOF'
import os, re, sys
d, own = sys.argv[1], sys.argv[2]
def num(b, at, n):
    return int.from_bytes(b[at:at + n], 'little')
def b58(b):
    n, s = int.from_bytes(b, 'big'), ''
    while n:
        n, r = divmod(n, 58)
        s = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz'[r] + s
    return '1' * (len(b) - len(b.lstrip(b'\0'))) + s
def record(p):
    if os.path.islink(p) or not os.path.isfile(p):
        return None
    with open(p, 'rb') as f:
        b = f.read(1 << 22)
    end, n = 76 + num(b, 68, 8), num(b, 108, 8)
    if num(b, 0, 4) or end > len(b) or n > (end - 188) // 8: # a file shorter than 188 bytes too: n is 0 at least
        return None
    return b58(b[76:108]), max([num(b, end - 8, 8)] + [num(b, 116 + 8 * i, 8) for i in range(n)])
names = [x for x in sorted(os.listdir(d)) if re.fullmatch(r'vote_history-[1-9A-HJ-NP-Za-km-z]{32,44}\.bin(\.bak|\.swp)?', x)]
recs = {x: record(os.path.join(d, x)) for x in names}
for x in names:
    if x.endswith('.swp') and recs[x]:
        who, slot = recs[x]
        other = max([recs[y][1] for y in names if not y.endswith('.swp') and recs[y] and recs[y][0] == who], default=-1)
        if who == own and x == 'vote_history-%s.bin.swp' % own:
            print('own')
        elif who != own and slot > other:
            print('keep', x, who[:4], slot, other)
EOF

# <proc> look -> the pid of Firedancer itself, nothing when there is none: run, its
#                tiles run1, and any of its programs in solana.service
# <proc> stop -> when there is none, stops the leftover programs: one line for each
IFS= read -r -d '' PROCESSES << 'EOF'
import os, re, signal, sys, time
root = sys.argv[1]
def look(p): # (is it Firedancer itself, its command, does it hold up a start); None: not one of its programs, or gone
    d = '%s/%s/' % (root, p)
    try:
        if os.readlink(d + 'exe').removesuffix(' (deleted)').rsplit('/', 1)[-1] not in ('firedancer', 'firedancer-dev', 'fdctl', 'fddev'):
            return None
        with open(d + 'cmdline', 'rb') as f:
            args = f.read().decode('latin-1').split('\0')[1:]
        with open(d + 'cgroup') as f:
            fd = re.search(r'/solana\.service(/|$)', f.read(), re.M) or {'run', 'run1', 'dev', 'dev1'} & set(args)
        with open(d + 'maps', errors='replace') as f:
            maps = '/mnt/.fd/' in f.read()
    except OSError:
        return None
    cmd = next((a for a in args if re.fullmatch('[a-z][a-z0-9-]{0,30}', a)), 'without a command')
    return bool(fd), cmd, maps or 'watch' in args or 'monitor' in args
ps = {p: r for p in sorted(filter(str.isdigit, os.listdir(root)), key=int) for r in [look(p)] if r}
fd = [p for p in ps if ps[p][0]]
if sys.argv[2] == 'look':
    print(*fd[:1])
elif not fd:
    todo = [p for p in ps if ps[p][2]]
    def left():
        return [p for p in todo if look(p)]
    def send(sig, tries):
        for p in left():
            try:
                os.kill(int(p), sig)
            except OSError:
                pass
        while left() and tries:
            time.sleep(0.1)
            tries -= 1
        return left()
    hard = send(signal.SIGTERM, 20)
    stuck = send(signal.SIGKILL, 10)
    for p in todo:
        how = 'was NOT stopped' if p in stuck else 'was killed' if p in hard else 'was stopped'
        print('deeploy-fd-guard: pid %s (firedancer %s) %s: Firedancer cannot start while it holds its shared memory' % (p, ps[p][1], how), flush=True)
EOF

note() { echo "deeploy-fd-guard: $*"; }
say() { # the last line: it ends the script, and in the subshell below that part of it
    note "$*"
    exit 0
}

vote_history() ( # 1 and 2
    [ -d "$DIR" ] || say "there is no folder $DIR: nothing done"
    x=$(python3 -I -c "$PROCESSES" "$PROC" look 2> /dev/null) || say "the processes could not be looked at: nothing done"
    [ -z "$x" ] || say "Firedancer runs (pid $x): nothing done"
    # 2
    own='' a=$DIR-vh-archive-$(date -u +%Y%m%dT%H%M%SZ)
    while read -r what f who slot other; do
        [ "$what" != own ] || own=1
        [ "$what" = keep ] || continue
        if [ "$other" = -1 ]; then x='no other is here'; else x="the others: up to slot $other"; fi
        x="vote_history-${f:13:4}.bin.swp is the newest record of $who's votes here (up to slot $slot; $x)"
        if [ -d "$a" ] || mkdir -- "$a" 2> /dev/null; then mv -n -T -- "$DIR/$f" "$a/$f" 2> /dev/null; fi
        if [ -f "$a/$f" ] && [ ! -e "$DIR/$f" ]; then note "$x: moved to $a"; else note "$x: NOT moved to $a, the next set-identity to it loses it"; fi
    done <<< "$(python3 -I -c "$RECORDS" "$DIR" "$K" 2> /dev/null)"
    # 1
    bin=$DIR/vote_history-$K.bin name=vote_history-${K:0:4}.bin from=''
    if [ -e "$bin" ] || [ -L "$bin" ]; then say "$name is there: nothing to do"; fi
    if [ -f "$bin.bak" ] && [ ! -L "$bin.bak" ]; then
        from=bak
    elif [ -n "$own" ] && [ ! -e "$bin.bak" ] && [ ! -L "$bin.bak" ]; then
        from=swp
    elif compgen -G "$DIR/vote_history-*" > /dev/null; then
        say "neither $name nor its .bin.bak is there, its .bin.swp is not a record of ${K:0:4}: nothing done, Firedancer will refuse to start"
    else
        say "there is no vote_history file: nothing to do"
    fi
    mv -n -T -- "$bin.$from" "$bin" 2> /dev/null
    if [ -f "$bin" ] && [ ! -e "$bin.$from" ]; then say "$name.$from renamed back to $name"; fi
    say "$name.$from was NOT renamed to $name"
)

K=${1:-} DIR=${2:-} CONFIG=${3:-}
re='^[1-9A-HJ-NP-Za-km-z]{32,44} (/[A-Za-z0-9_-][A-Za-z0-9._-]*)+$'
[[ "$K $DIR" =~ $re ]] || say "the identity or the folder it was given is not of its form: nothing done"
x=$(python3 -I -c "$IDENTITY" "$CONFIG" 2> /dev/null) || say "the config or its identity's key file could not be read: nothing done"
[ "${x%% *}" = "$K" ] || say "the config's identity is ${x:0:4}, not ${K:0:4}: nothing done"
[ "${x#* }" = "$DIR" ] || say "the config keeps the vote history elsewhere, not in $DIR: nothing done"
vote_history
{ timeout -k 1 5 python3 -I -c "$PROCESSES" "$PROC" stop; } 2> /dev/null # 3
exit 0
