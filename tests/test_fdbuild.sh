#!/usr/bin/env bash
# Self-contained tests for lib/fdbuild.sh (CLIENT=firebam, phase 4): no network, no
# root, no compiler. git is the real one, against repositories made here; apt-get,
# curl, gcc, ldd and the build itself are mocks.
#
# The mocks shadow real commands and are called indirectly.
# shellcheck disable=SC2329,SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
export DEEPLOY_STATE_DIR="$WORK/state" DEEPLOY_BACKUP_DIR="$WORK/backups" DEEPLOY_LOG_DIR="$WORK/logs"
export NONINTERACTIVE=1 DEEPLOY_COLOR=never FD_ROOT="$WORK/opt" SOLANA_INSTALL_DIR="$WORK/anza"
# The submodule comes over file://, and nobody's git configuration is read.
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset CLIENT FIREBAM_TAG FORCE
umask 022

# shellcheck source-path=SCRIPTDIR source=../deeploy.sh
source "$ROOT/deeploy.sh"

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }
DRY_RUN=0 common_init
command -v sha256sum >/dev/null 2>&1 || sha256sum() { shasum -a 256 "$@"; }
fresh() { rm -rf "${DEEPLOY_STATE_DIR:?}/state.d"; mkdir -p "$DEEPLOY_STATE_DIR/state.d"; }
# strict <code> — runs it as deeploy.sh runs a phase; what it said is in $WORK/out. Prints rc, and TRAP if the ERR trap
# spoke as well: a refusal comes out alone.
strict() {
    local rc
    ( set -Eeuo pipefail; deeploy_init_traps; trap - EXIT; eval "$1" ) >"$WORK/out" 2>&1; rc=$?
    grep -qE '^  \[FAIL\] line [0-9]+:' "$WORK/out" && rc="$rc TRAP"
    printf '%s' "$rc"
}
said() { grep -cF -- "$1" "$WORK/out"; }

echo "== which release =="
# -> rc | the tag | warnings
resolve() { strict "unset FIREBAM_TAG; [[ -z '$1' ]] || FIREBAM_TAG='$1'; _fd_tag_resolve; echo \"TAG=\$FIREBAM_TAG\""; printf '|%s|%s' "$(sed -n 's/^TAG=//p' "$WORK/out")" "$(grep -c WARN "$WORK/out")"; }
fresh
check "no FIREBAM_TAG -> the pin"                         "$(resolve '')" "0|v26.11.4|0"
check "the pin by name -> the same"                       "$(resolve v26.11.4)" "0|v26.11.4|0"
check "a newer one -> built, with one warning"            "$(resolve v26.12.0)" "0|v26.12.0|1"
check "  which says that its commit is not checked"       "$(said 'v26.12.0: not the tested pin (v26.11.4); the commit is not checked')" "1"
check "v26.11.1 -> built, with SFDP's note too"           "$(resolve v26.11.1)|$(said 'v26.11.1 is below the recommended v26.11.2: SFDP requires')" "0|v26.11.1|2|1"
check "v26.11.0 -> refused, below the floor"              "$(resolve v26.11.0)|$(said 'refusing to build FireBAM: v26.11.0 is older than the minimum supported v26.11.1')" "1||0|1"
check "no release tag -> refused"                         "$(resolve latest)|$(said "'latest' is not a FireBAM release tag")" "1||0|1"
check "nothing is recorded"                               "$(state_get firebam_tag '<none>')" "<none>"
check "at a terminal nothing is asked either"             "$( ( NONINTERACTIVE=0; ask() { echo ASKED; }; _fd_tag_resolve ) 2>&1 </dev/null)" ""

echo "== before phase 3 erases anything: the tag and the Anza release exist =="
PINC=$DEEPLOY_PIN_FIREBAM_COMMIT
OTHER=0123456789abcdef0123456789abcdef01234567
TAB=$'\t'
LSR_RC=0 LSR="$PINC${TAB}refs/tags/v26.11.4" CODE=200
tag_check() {                                     # [<tag>] -> rc; what went out to the network in $WORK/net
    : >"$WORK/net"
    strict "$(declare -p LSR_RC LSR CODE); CLIENT=firebam; unset FIREBAM_TAG; [[ -z '${1:-}' ]] || FIREBAM_TAG='${1:-}'
        git()  { echo \"git \$* [prompt=\${GIT_TERMINAL_PROMPT:-unset}]\" >>'$WORK/net'; [[ -z \"\$LSR\" ]] || printf '%s\n' \"\$LSR\"; return \"\$LSR_RC\"; }
        curl() { echo \"curl \${!#}\" >>'$WORK/net'; printf '%s' \"\$CODE\"; [[ \"\$CODE\" != 000 ]]; }
        toolchain_check_tag"
}
fresh
check "the pin at its commit, both there -> goes on"      "$(tag_check)|$(said 'v26.11.4 exists in https://github.com/jito-labs/firebam.git at the pinned commit, and so does the Anza CLI release v4.4.2')" "0|1"
check "  git asks for that tag alone, with no prompt"     "$(grep '^git' "$WORK/net")" "git ls-remote --exit-code --tags https://github.com/jito-labs/firebam.git refs/tags/v26.11.4 refs/tags/v26.11.4^{} [prompt=0]"
check "  curl asks for the Anza installer"                "$(grep '^curl' "$WORK/net")" "curl https://release.anza.xyz/v4.4.2/install"
check "  and nothing is recorded"                         "$(find "$DEEPLOY_STATE_DIR/state.d" -type f | wc -l | tr -d ' ')" "0"
LSR="$OTHER${TAB}refs/tags/v26.11.4"
check "the pin at another commit -> refused as moved"     "$(tag_check)|$(said "v26.11.4 has moved. It is at $OTHER in https://github.com/jito-labs/firebam.git, and DeePloy pinned it at $PINC")|$(grep -c '^curl' "$WORK/net")" "1|1|0"
LSR="$OTHER${TAB}refs/tags/v26.11.4
$PINC${TAB}refs/tags/v26.11.4^{}"
check "the pin as an annotated tag of its commit -> goes on" "$(tag_check)" "0"
LSR="$PINC${TAB}refs/tags/v26.11.4
$OTHER${TAB}refs/tags/v26.11.4^{}"
check "an annotated tag of another commit -> refused as moved" "$(tag_check)|$(said "v26.11.4 has moved. It is at $OTHER")" "1|1"
LSR="garbage"
check "an answer that names no commit -> refused as unchecked" "$(tag_check)|$(said 'could not check which commit v26.11.4 is at')|$(said 'has moved')" "1|1|0"
LSR="" LSR_RC=2
check "no such tag -> refused as not existing"            "$(tag_check)|$(said 'Refusing: v26.11.4 does not exist in https://github.com/jito-labs/firebam.git (no refs/tags/v26.11.4)')" "1|1"
LSR_RC=128
check "no answer -> refused as unchecked"                 "$(tag_check)|$(said 'could not check that v26.11.4 exists in https://github.com/jito-labs/firebam.git (git ls-remote exited 128)')|$(said 'does not exist')" "1|1|0"
check "no answer about another release -> refused as unchecked" "$(tag_check v26.12.0)|$(said 'could not check that v26.12.0 exists')|$(grep -c '^curl' "$WORK/net")" "1|1|0"
LSR="$OTHER${TAB}refs/tags/v26.12.0" LSR_RC=0
check "another release -> goes on at whatever commit"     "$(tag_check v26.12.0)|$(said 'v26.12.0 exists in https://github.com/jito-labs/firebam.git, and so does')" "0|1"
LSR="$PINC${TAB}refs/tags/v26.11.4"
for c in 404:1:0 000:0:1 503:0:1; do
    CODE=${c%%:*}; c=${c#*:}
    check "the Anza release answers $CODE -> refused"     "$(tag_check)|$(said 'the Anza CLI release v4.4.2, which phase 4 installs, does not exist')|$(said 'could not check the Anza CLI release v4.4.2')" "1|${c%:*}|${c#*:}"
done
CODE=200
check "below the floor -> refused, and no one is asked"   "$(tag_check v26.11.0)|$(wc -l <"$WORK/net" | tr -d ' ')" "1|0"

echo "== the build target =="
cpu() { printf 'processor\t: 0\nvendor_id\t: %s\ncpu family\t: %s\nmodel\t\t: %s\nflags\t\t: %s\n' "$@" >"$WORK/cpuinfo"; PROC_CPUINFO="$WORK/cpuinfo"; }
target() { strict "_fd_build_target; echo \"TARGET=\$_FD_BUILD_TARGET\""; printf '|%s' "$(sed -n 's/^TARGET=//p' "$WORK/out")"; }
cpu AuthenticAMD 25 17 "fpu $FD_ISA_ZEN4"
fresh; state_set fd_target linux_gcc_zen3
check "phase 0's choice"                                  "$(target)" "0|linux_gcc_zen3"
fresh
check "no record of it -> the CPU is asked"               "$(target)" "0|linux_gcc_zen4"
state_set fd_target "../../x"
check "a record that is no target -> refused"             "$(target)|$(said "'../../x' is not a build target")" "1||1"
fresh; cpu Other 1 1 "fpu"
check "a CPU with no target -> refused"                   "$(target)|$(said 'refusing to build FireBAM: no FireBAM build target for this CPU')" "1||1"
cpu AuthenticAMD 25 17 "fpu $FD_ISA_ZEN4"

# ---------------------------------------------------------------------------
# Two repositories: FireBAM's, with one submodule, and the submodule's. v26.11.4 is the pin, a lightweight tag; v26.12.0 an
# annotated one whose tree records another commit of the submodule; v26.13.0 has no submodule.
# ---------------------------------------------------------------------------
R="$WORK/r"; SUBM=$FIREBAM_SUBMODULE
mkdir -p "$R"
(
    set -e
    git init -q "$R/protos"; cd "$R/protos"
    echo one >a.proto; git add a.proto; git commit -qm one; echo two >a.proto; git commit -qam two
    git init -q "$R/firebam"; cd "$R/firebam"
    mkdir -p config/machine
    # shellcheck disable=SC2016
    printf 'ifeq ($(GCC),8)\nCPPFLAGS+=-march=znver1 -mtune=znver1\nelse\nCPPFLAGS+=-march=znver4 -mtune=znver4\nendif\n' >config/machine/linux_gcc_zen4.mk
    # shellcheck disable=SC2016
    printf 'CPPFLAGS+=-march=icelake-server -mtune=icelake-server\nV:=$(shell $(CC) -march=native -E -dM -)\n' >config/machine/linux_gcc_icelake.mk
    printf 'CPPFLAGS+=-march=haswell -mtune=skylake\n' >config/machine/linux_gcc_x86_64.mk
    printf 'BUILDDIR?=linux/gcc/zen2\n' >config/machine/linux_gcc_zen2.mk
    git add .; git commit -qm root
    git submodule --quiet add "file://$R/protos" "$SUBM" 2>/dev/null
    git -C "$SUBM" checkout -q HEAD~1; git add .; git commit -qm pin; git tag v26.11.4; git branch pinned
    git -C "$SUBM" checkout -q -; git add .; git commit -qm next; git tag -a -m next v26.12.0
    git rm -qf "$SUBM"; git commit -qm bare; git tag v26.13.0
) >"$WORK/fixture" 2>&1 || cat "$WORK/fixture"
FIREBAM_REPO="file://$R/firebam"
commit_of() { git -C "$R/firebam" rev-parse "$1^{commit}"; }
C1=$(commit_of v26.11.4) C2=$(commit_of v26.12.0) C3=$(commit_of v26.13.0)
SUB1=$(git -C "$R/protos" rev-parse HEAD~1) SUB2=$(git -C "$R/protos" rev-parse HEAD)
DEEPLOY_PIN_FIREBAM_COMMIT=$C1 DEEPLOY_PIN_FIREBAM_SUBMODULE_COMMIT=$SUB1
check "the fixture: three releases, two submodule commits, the last release without it" \
    "$(printf '%s\n' "$C1" "$C2" "$C3" "$SUB1" "$SUB2" | grep -cE '^[0-9a-f]{40}$')|$(printf '%s\n' "$C1" "$C2" "$C3" "$SUB1" "$SUB2" | sort -u | wc -l | tr -d ' ')|$(git -C "$R/firebam" ls-tree v26.11.4 "$SUBM" | awk '{print $3}')|$(git -C "$R/firebam" ls-tree v26.12.0 "$SUBM" | awk '{print $3}')|$(git -C "$R/firebam" ls-tree v26.13.0 "$SUBM")|$(git -C "$R/firebam" cat-file -t v26.12.0)" \
    "5|5|$SUB1|$SUB2||tag"

echo "== the source =="
# fetch <tag> [<code run first, such as a wrapper round git>] -> rc
fetch() { rm -rf "$FD_ROOT"; mkdir -p "$FIREBAM_SRC"; echo stale >"$FIREBAM_SRC/stale"; strict "FIREBAM_TAG='$1'; ${2:-}
fd_fetch_source"; }
at() { printf '%s|%s' "$(git -C "$FIREBAM_SRC" rev-parse HEAD 2>/dev/null)" "$(git -C "$FIREBAM_SRC/$SUBM" rev-parse HEAD 2>/dev/null)"; }
check "the pin -> its commit, and the submodule's"        "$(fetch v26.11.4)|$(at)|$(said "FireBAM v26.11.4 is commit $C1")" "0|$C1|$SUB1|1"
check "  shallow, and nothing of an older checkout"       "$(git -C "$FIREBAM_SRC" rev-list --count HEAD)|$(ls "$FIREBAM_SRC")" "1|config
src"
git -C "$R/firebam" tag -f v26.11.4 "$C2" >/dev/null 2>&1
check "the tag moved, the pinned commit is still there -> that commit is what is built" "$(fetch v26.11.4)|$(at)" "0|$C1|$SUB1"
git -C "$R/firebam" tag -f v26.11.4 "$C1" >/dev/null 2>&1
check "the pinned commit is not there -> could not fetch" "$(fetch v26.11.4 "DEEPLOY_PIN_FIREBAM_COMMIT=$OTHER")|$(said "could not fetch $OTHER from file://$R/firebam")" "1|1"
check "no such repository -> could not fetch"             "$(fetch v26.11.4 "FIREBAM_REPO=file://$R/nowhere")|$(said 'could not fetch')" "1|1"
check "HEAD is another commit -> refused"                 "$(fetch v26.11.4 "git() { case \"\$*\" in \"-C $FIREBAM_SRC rev-parse HEAD\") echo $OTHER ;; *) command git \"\$@\" ;; esac; }")|$(said "refusing to build v26.11.4: the source is at $OTHER, not at the pinned $C1")" "1|1"
check "HEAD cannot be read -> could not read"             "$(fetch v26.11.4 "git() { case \"\$*\" in \"-C $FIREBAM_SRC rev-parse HEAD\") return 128 ;; *) command git \"\$@\" ;; esac; }")|$(said 'could not read which commit was fetched')|$(said 'refusing')" "1|1|0"
check "the tree records another submodule commit -> refused" "$(fetch v26.11.4 "DEEPLOY_PIN_FIREBAM_SUBMODULE_COMMIT=$SUB2")|$(said "its tree names '$SUB1' for $SUBM, not the pinned $SUB2")" "1|1"
mv "$R/protos" "$R/protos.away"
check "the submodule cannot be fetched -> could not fetch" "$(fetch v26.11.4)|$(said "could not fetch the submodule $SUBM")" "1|1"
mv "$R/protos.away" "$R/protos"
after() { printf 'git() { command git "$@" || return $?; case "$*" in *" submodule "*) %s ;; esac; }' "$1"; }   # what happens after the submodule came
check "the submodule ends at another commit -> refused"   "$(fetch v26.11.4 "$(after "command git -C $FIREBAM_SRC/$SUBM checkout -q $SUB2")")|$(said "its submodule $SUBM is at '$SUB2', not at $SUB1")" "1|1"
check "the submodule is not there -> refused"             "$(fetch v26.11.4 "git() { case \"\$*\" in *' submodule '*) return 0 ;; *) command git \"\$@\" ;; esac; }")|$(said "its submodule $SUBM is at '$C1', not at $SUB1")" "1|1"
check "a file that was not fetched -> refused"            "$(fetch v26.11.4 "$(after "echo x >$FIREBAM_SRC/extra")")|$(said 'is not as it was fetched: ?? extra')" "1|1"
check "a file that was changed -> refused"                "$(fetch v26.11.4 "$(after "echo x >>$FIREBAM_SRC/config/machine/linux_gcc_zen4.mk")")|$(said 'is not as it was fetched:  M config/machine/linux_gcc_zen4.mk')" "1|1"
check "git status fails -> could not check"               "$(fetch v26.11.4 "git() { case \"\$*\" in *' status '*) return 128 ;; *) command git \"\$@\" ;; esac; }")|$(said 'could not check that the source')|$(said 'refusing')" "1|1|0"
check "another release, an annotated tag -> its commit, and the submodule its tree records" "$(fetch v26.12.0)|$(at)" "0|$C2|$SUB2"
check "a release without the submodule -> goes on without" "$(fetch v26.13.0)|$(at)|$(said "FireBAM v26.13.0 is commit $C3")" "0|$C3||1"
check "a release that is not there -> could not fetch"    "$(fetch v26.14.0)|$(said "could not fetch refs/tags/v26.14.0 from file://$R/firebam")" "1|1"

echo "== the instruction sets =="
# What gcc would print for a list of flags, from the module's own table.
macros() { local f pair; echo "#define __x86_64__ 1"; for f in $1; do for pair in "${FD_GCC_ISA[@]}"; do [[ "${pair#* }" == "$f" ]] && echo "#define ${pair% *} 1"; done; done; return 0; }
isa() {                                           # <target> <the flags gcc's -march stands for> <the CPU's flags> -> rc|gcc's arguments
    cpu AuthenticAMD 25 17 "$3"; macros "$2" >"$WORK/macros"; : >"$WORK/gcc"
    strict "FIREBAM_TAG=v26.11.4; _FD_BUILD_TARGET=$1; gcc() { [[ \"\$PATH\" == \"\$FD_BUILD_PATH\" ]] || echo 'another PATH' >>'$WORK/gcc'; echo \"\$*\" >>'$WORK/gcc'; cat '$WORK/macros'; }; _fd_check_isa"; printf '|%s' "$(cat "$WORK/gcc")"
}
without() { local f kept=""; for f in $2; do [[ "$f" == "$1" ]] || kept="$kept $f"; done; printf '%s' "$kept"; }
fetch v26.11.4 >/dev/null
check "the CPU has them all -> goes on; the last -march is the one" "$(isa linux_gcc_zen4 "$FD_ISA_ZEN4" "fpu $FD_ISA_ZEN4")|$(said 'this CPU has every instruction set gcc -march=znver4 uses')" "0|-march=znver4 -dM -E -|1"
check "the CPU lacks one -> refused, and it is named"     "$(isa linux_gcc_zen4 "$FD_ISA_ZEN4" "fpu $(without gfni "$FD_ISA_ZEN4")")|$(said 'uses instructions this CPU does not have: gfni')" "1|-march=znver4 -dM -E -|1"
check "the CPU lacks what the target does not use -> goes on" "$(isa linux_gcc_x86_64 "$FD_ISA_X86_64" "fpu $FD_ISA_X86_64")" "0|-march=haswell -dM -E -"
check "a -march=native in the file is not the target's"   "$(isa linux_gcc_icelake "$FD_ISA_ICELAKE" "fpu $FD_ISA_ICELAKE")" "0|-march=icelake-server -dM -E -"
check "AVX512_VBMI2 is not taken for AVX512_VBMI"         "$(isa linux_gcc_zen4 "avx avx512_vbmi2" "fpu avx avx512_vbmi2")" "0|-march=znver4 -dM -E -"
check "no such target in the source -> refused"           "$(isa linux_gcc_zen5 "$FD_ISA_ZEN4" "fpu $FD_ISA_ZEN4")|$(said 'it has no build target linux_gcc_zen5')" "1||1"
check "a target without -march -> could not check"        "$(isa linux_gcc_zen2 "$FD_ISA_ZEN2" "fpu $FD_ISA_ZEN2")|$(said 'could not check the instruction sets of linux_gcc_zen2:')|$(said 'refusing')" "1||1|0"
check "gcc says nothing -> could not check"               "$(isa linux_gcc_zen4 "" "fpu $FD_ISA_ZEN4")|$(said 'gcc -march=znver4 names none')|$(said 'refusing')" "1|-march=znver4 -dM -E -|1|0"
check "the CPU's flags cannot be read -> could not check" "$(isa linux_gcc_zen4 "$FD_ISA_ZEN4" "")|$(said 'the flags of this CPU could not be read')|$(said 'refusing')" "1|-march=znver4 -dM -E -|1|0"
unknown=""; for f in $FD_ISA_ICELAKE $FD_ISA_ZEN4 $FD_ISA_X86_64; do (( $(macros "$f" | wc -l) == 2 )) || unknown="$unknown $f"; done
check "every name of phase 0's lists is in the compiler's table" "$unknown" ""
check "the table: 35 names, none twice, on either side"   "${#FD_GCC_ISA[@]}|$(printf '%s\n' "${FD_GCC_ISA[@]}" | awk '{print $1}' | sort -u | wc -l | tr -d ' ')|$(printf '%s\n' "${FD_GCC_ISA[@]}" | awk '{print $2}' | sort -u | wc -l | tr -d ' ')" "35|35|35"

echo "== the build =="
BIN=build/linux/gcc/zen4/13.3.0/bin/firedancer
MAKE_RC=0 BINS=$BIN SAYS="26.11.4 ($C1)"
LDD="	linux-vdso.so.1 (0x00007fff0af9f000)
	libm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x0000715ef0556000)
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0000715ef0362000)
	/lib64/ld-linux-x86-64.so.2 (0x0000715efb1be000)"
nproc() { echo "nproc $*" >>"$WORK/calls"; echo 48; }
ldd() { [[ -z "$LDD" ]] || printf '%s\n' "$LDD"; [[ -n "$LDD" ]]; }
# 'env -i … make …': what it was given is recorded, and it leaves what make would
env() {
    local b
    printf 'make in %s: env %s\n' "$(pwd -P)" "$*" >>"$WORK/calls"
    [[ "$MAKE_RC" == 0 ]] || return "$MAKE_RC"
    mkdir -p build; echo copy >build/firedancer
    # shellcheck disable=SC2016  # $1 is the script's
    for b in $BINS; do mkdir -p "${b%/*}"; printf '#!/bin/sh\n[ "$1" = version ] || exit 9\nprintf "%%s\\n" "%s" "a second line"\n' "$SAYS" >"$b"; chmod 755 "$b"; done
}
compile() { : >"$WORK/calls"; rm -rf "$FIREBAM_SRC/build"; strict "FIREBAM_TAG='${1:-v26.11.4}'; _FD_HEAD='${2:-$C1}'; _FD_BUILD_TARGET=linux_gcc_zen4; fd_compile; echo \"BUILT=\$_FD_BUILT \$_FD_BUILT_SHA\""; }
check "make leaves one binary -> goes on"                 "$(compile)|$(said "firedancer 26.11.4 ($C1)")" "0|1"
check "  make's environment and arguments are fixed"      "$(cat "$WORK/calls")" "nproc --all
make in $FIREBAM_SRC: env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C make -j48 firedancer MACHINE=linux_gcc_zen4"
check "  the binary and its sha256"                       "$(sed -n 's/^BUILT=//p' "$WORK/out")" "$FIREBAM_SRC/$BIN $(sha256sum "$FIREBAM_SRC/$BIN" | awk '{print $1}')"
MAKE_RC=2;                check "make fails -> so says the run"          "$(compile)|$(said 'the build of FireBAM v26.11.4 failed')" "1|1"; MAKE_RC=0
BINS="";                  check "no binary -> refused"                   "$(compile)|$(said 'left 0 binaries under')" "1|1"
BINS="$BIN build/linux/gcc/zen4/14.2.0/bin/firedancer"; check "two binaries -> refused" "$(compile)|$(said 'left 2 binaries under')" "1|1"; BINS=$BIN
keep=$LDD
LDD="$keep
	libstdc++.so.6 => /lib/x86_64-linux-gnu/libstdc++.so.6 (0x0000715ef0556000)"
check "it needs another library -> refused, and it is named" "$(compile)|$(said 'the binary needs more than libc and libm: libstdc++.so.6')" "1|1"
LDD="";                   check "ldd fails -> could not read"            "$(compile)|$(said 'could not read which libraries')|$(said 'refusing')" "1|1|0"
LDD="	statically linked"; check "ldd names no libc -> could not read"  "$(compile)|$(said 'could not read which libraries')|$(said 'refusing')" "1|1|0"; LDD=$keep
SAYS="26.11.2 ($C1)";     check "another version -> refused"             "$(compile)|$(said "the binary says '26.11.2 ($C1)', and the source is v26.11.4 at $C1")" "1|1"
SAYS="26.11.4 ($C2)";     check "another commit -> refused"              "$(compile)|$(said "the binary says '26.11.4 ($C2)', and the source is v26.11.4 at $C1")" "1|1"
SAYS="26.11.4 (0000000000000000000000000000000000000000)"; check "no commit in it -> refused" "$(compile)|$(said 'refusing to install FireBAM')" "1|1"
SAYS="Illegal instruction"; check "no version -> could not read"         "$(compile)|$(said "could not read the version of the binary that was built ('firedancer version' said 'Illegal instruction')")|$(said 'refusing')" "1|1|0"
SAYS="27.01.0 ($C2)";     check "v27.1.0 and 27.01.0 are one version"    "$(compile v27.1.0 "$C2")" "0"
SAYS="26.11.4 ($C1)"

echo "== the Anza CLI =="
BINDIR="$SOLANA_INSTALL_DIR/active_release/bin"
anza_there() { rm -rf "$SOLANA_INSTALL_DIR"; mkdir -p "$BINDIR"; printf '#!/bin/sh\necho "solana-cli %s (src:0; feat:0, client:Agave)"\n' "$1" >"$BINDIR/solana"; chmod 755 "$BINDIR/solana"; [[ "${2:-}" == nokeygen ]] || { printf '#!/bin/sh\n' >"$BINDIR/solana-keygen"; chmod 755 "$BINDIR/solana-keygen"; }; }
LEAVES=all LEAVES_V=4.4.2
toolchain_anza_cli() { echo "anza" >>"$WORK/calls"; [[ "$LEAVES" == none ]] || anza_there "$LEAVES_V" "$LEAVES"; }
cli() { : >"$WORK/calls"; strict "fd_anza_cli"; printf '|%s|%s' "$(grep -c anza "$WORK/calls")" "$(state_get solana_bin '<none>')"; }
fresh; rm -rf "$SOLANA_INSTALL_DIR"
check "not there -> installed, and recorded"              "$(cli)" "0|1|$BINDIR"
fresh
check "there already -> not fetched again, recorded"      "$(cli)" "0|0|$BINDIR"
anza_there 4.4.1;  check "another release -> installed"   "$(cli)" "0|1|$BINDIR"
anza_there 4.4.20; check "4.4.20 is not 4.4.2"            "$(cli)" "0|1|$BINDIR"
anza_there 4.4.2 nokeygen; check "no solana-keygen -> installed" "$(cli)" "0|1|$BINDIR"
fresh; rm -rf "$SOLANA_INSTALL_DIR"; LEAVES=none
check "the installer leaves nothing -> refused, not recorded" "$(cli)|$(said 'the installer of the Anza CLI v4.4.2 ended, but')" "1|1|<none>|1"
LEAVES=nokeygen
check "the installer leaves no solana-keygen -> refused"  "$(cli)" "1|1|<none>"
LEAVES=all LEAVES_V=4.4.1
check "the installer leaves another release -> refused"   "$(cli)" "1|1|<none>"
LEAVES=all LEAVES_V=4.4.2

echo "== phase 4 as a whole =="
require_root() { :; }
PROC_ROOT="$WORK/proc"; mkdir -p "$PROC_ROOT"         # no Firedancer runs here
SOLANA_SERVICE="$WORK/solana.service"
apt-get() { echo "apt-get $*" >>"$WORK/calls"; }
macros "$FD_ISA_ZEN4" >"$WORK/macros"; gcc() { echo "gcc" >>"$WORK/calls"; cat "$WORK/macros"; }
git() { case "$*" in *" fetch "*) echo "git fetch ${*: -1} (prompt=${GIT_TERMINAL_PROMPT:-unset})" >>"$WORK/calls" ;; esac; command git "$@"; }
cpu AuthenticAMD 25 17 "fpu $FD_ISA_ZEN4"
phase4() { : >"$WORK/calls"; strict "${1:-}
CLIENT=firebam; toolchain_build"; }
steps() { sed -e 's/ in .*//' "$WORK/calls" | tr '\n' ';'; }
recorded() { printf '%s|%s|%s|%s' "$(state_get firebam_tag -)" "$(state_get firebam_commit -)" "$(state_get fd_bin -)" "$(state_get fd_bin_sha256 -)"; }
sha_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
fresh; rm -rf "$FD_ROOT" "$SOLANA_INSTALL_DIR"
check "a fresh box -> built"                              "$(phase4)" "0"
check "  the packages, the CLI, the source, the CPU, make" "$(steps)" "apt-get update;apt-get install -y --no-install-recommends build-essential git ca-certificates python3 curl;anza;git fetch $C1 (prompt=0);gcc;nproc --all;make;"
I3="$FD_ROOT/v26.11.4/bin/firedancer"; S3=$(sha_of "$I3")
check "  it is installed, for everyone to run"            "$(deeploy_path_mode "$I3") $(deeploy_path_mode "$FD_ROOT") $(deeploy_path_mode "$FD_ROOT/v26.11.4") $(deeploy_path_mode "$FD_ROOT/v26.11.4/bin")|$(ls -A "$FD_ROOT/v26.11.4/bin")" "755 755 755 755|firedancer"
check "  and recorded"                                    "$(recorded)" "v26.11.4|$C1|$I3|$S3"
check "  it is the binary make left"                      "$S3" "$(sha_of "$FIREBAM_SRC/$BIN")"
check "  fd_tag and fd_bin know it"                       "$(fd_tag)|$(fd_bin)" "v26.11.4|$I3"
check "again -> nothing is fetched or built"              "$(phase4)|$(steps)|$(said 'is built and installed already')" "0||1"
check "again with --force -> built"                       "$(phase4 'FORCE=1')|$(grep -c '^make' "$WORK/calls")" "0|1"
echo changed >>"$I3"
check "the installed file is not the recorded one -> built" "$(phase4)|$(grep -c '^make' "$WORK/calls")|$(sha_of "$I3")" "0|1|$S3"
rm -f "$I3"
check "the installed file is gone -> built"               "$(phase4)|$(grep -c '^make' "$WORK/calls")|$(sha_of "$I3")" "0|1|$S3"
state_set firebam_commit "$C2"
check "what is installed was built from another commit -> built" "$(phase4)|$(grep -c '^make' "$WORK/calls")|$(state_get firebam_commit)" "0|1|$C1"
state_clear fd_bin_sha256
check "no record of its sha256 -> built"                  "$(phase4)|$(grep -c '^make' "$WORK/calls")" "0|1"
check "  with no way to take one -> could not read, and not 'already'" "$(state_clear fd_bin_sha256; phase4 'sha256sum() { return 1; }')|$(said 'could not read the sha256 of')|$(said 'is built and installed already')" "1|1|0"
phase4 >/dev/null; chmod 644 "$I3"
check "the installed file cannot be run -> built"         "$(phase4)|$(grep -c '^make' "$WORK/calls")|$(deeploy_path_mode "$I3")" "0|1|755"
rm -rf "$SOLANA_INSTALL_DIR"
check "only the Anza CLI is gone -> only that is installed" "$(phase4)|$(steps)" "0|anza;"
check "not root -> refused"                               "$(phase4 'require_root() { fail "Must run as root"; }')|$(steps)" "1|"
MAKE_RC=2; before=$(recorded)
check "a build that fails leaves what is installed, and its record" "$(phase4 'FORCE=1')|$(sha_of "$I3")|$([[ "$(recorded)" == "$before" ]] && echo same)" "1|$S3|same"
MAKE_RC=0; SAYS="26.11.4 ($C2)"
check "a binary that is refused leaves it too"            "$(phase4 'FORCE=1')|$(sha_of "$I3")|$([[ "$(recorded)" == "$before" ]] && echo same)" "1|$S3|same"
SAYS="26.11.4 ($C1)"
check "the copy is not what was built -> refused, not recorded" "$(fresh; phase4 "mv() { echo other >\"\${!#}\"; }")|$(said 'is not the binary that was built')|$(recorded)" "1|1|-|-|-|-"
rm -rf "$FD_ROOT/v26.11.4"; fresh; phase4 >/dev/null
SAYS="26.12.0 ($C2)"
check "another release -> built beside it, and recorded"  "$(phase4 'FIREBAM_TAG=v26.12.0')|$(recorded | cut -d'|' -f1-3)|$(sha_of "$I3")" "0|v26.12.0|$C2|$FD_ROOT/v26.12.0/bin/firedancer|$S3"
check "  that one again -> not built, whatever its commit" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(steps)" "0|"
SAYS="26.11.4 ($C1)"
check "a CPU that lacks an instruction set -> stops before make" "$(cpu AuthenticAMD 25 17 "fpu $(without avx512_bf16 "$FD_ISA_ZEN4")"; fresh; phase4)|$(grep -c '^make' "$WORK/calls")" "1|0"
cpu AuthenticAMD 25 17 "fpu $FD_ISA_ZEN4"

echo "== another release, when one is there =="
# there <phases done>...: v26.11.4 has been built and recorded, and these phases are done as well
there() { fresh; rm -rf "$FD_ROOT" "${PROC_ROOT:?}"/* "$SOLANA_SERVICE"; SAYS="26.11.4 ($C1)"; phase4 >/dev/null; local p; for p in "$@"; do mark_phase_done "$p"; if [[ "$p" == 6 ]]; then unit v26.11.4; fi; done; SAYS="26.12.0 ($C2)"; before=$(recorded); }
unit() { printf '[Service]\nExecStartPre=%s/%s/bin/firedancer configure init x\nExecStart=%s/%s/bin/firedancer run --config x\n' "$FD_ROOT" "$1" "$FD_ROOT" "$1" >"$SOLANA_SERVICE"; }  # what phase 6 writes
kept() { printf '%s|%s|%s' "$(steps)" "$([[ "$(recorded)" == "$before" ]] && echo same)" "$(cd "$FD_ROOT" && echo v*)"; }       # what was done | the record | the releases that are there
six() { printf '%s %s' "$(if is_phase_done 6; then echo yes; else echo no; fi)" "$(grep -c 'runs phase 6 again' "$WORK/out")"; }  # is phase 6 done | is it said that it runs again
KEEPS='Refusing: FireBAM v26.11.4 is installed on this box, and this run would build v26.12.0. That is an upgrade, and FireBAM upgrades are not in this version of DeePloy. Nothing was changed. To build the installed one again, set FIREBAM_TAG="v26.11.4".'
there 0 1 2 3 4 5 6 7 8; state_set fd_first_start ok
check "it has been started: another FIREBAM_TAG -> refused"   "$(phase4 'FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
check "  and not a word about building it"                    "$(said 'not the tested pin')|$(said 'Building it anyway')" "0|0"
check "  with --force as well"                                "$(phase4 'FORCE=1 FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
check "  and then before phase 3, with nothing asked of the network" "$(LSR="$C2${TAB}refs/tags/v26.12.0" tag_check v26.12.0)|$(said "$KEEPS")|$(grep -c . "$WORK/net")" "1|1|0"
check "  no FIREBAM_TAG, and a DeePloy with a newer pin"      "$(phase4 'DEEPLOY_PIN_FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
check "  a dry run says so too"                               "$(phase4 'DRY_RUN=1; _state_shadow_init; FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
check "  the same tag -> it is there already"                 "$(phase4 'FIREBAM_TAG=v26.11.4')|$(said 'is built and installed already')|$(kept)" "0|1||same|v26.11.4"
check "  the same tag with --force -> built again, phase 6 stays done" "$(SAYS="26.11.4 ($C1)"; phase4 'FORCE=1')|$(grep -c '^make' "$WORK/calls")|$(recorded)|$(six)" "0|1|$before|yes 0"
rm "$SOLANA_SERVICE"; check "  its unit is gone: the record tells which it is -> refused" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
check "    and the same tag with --force -> phase 6 writes one again" "$(SAYS="26.11.4 ($C1)"; phase4 'FORCE=1')|$(six)|$(said "solana.service starts nothing: the next 'install' runs phase 6 again, for v26.11.4")" "0|no 1|1"
there 0 1 2 3 4 5 6; mkdir -p "$PROC_ROOT/77"; ln -s "$I3" "$PROC_ROOT/77/exe"
check "it runs, and nobody has looked how it started -> refused" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$(kept)" "1|1||same|v26.11.4"
NEW="v26.12.0|$C2|$FD_ROOT/v26.12.0/bin/firedancer"
there 0 1 2 3 4
check "cut off before phase 6: another one -> built, recorded" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(recorded | cut -d'|' -f1-3)|$(six)" "0|$NEW|no 0"
there 0 1 2 3 4 5 6 7; state_set fd_first_start armed
check "the first start did not go well: another one -> built, recorded" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(recorded | cut -d'|' -f1-3)" "0|$NEW"
check "  and phase 6 is to run again, it alone"               "$(for p in 0 1 2 3 4 5 6 7; do is_phase_done "$p" && printf '%s ' "$p"; done)|$(said "solana.service starts FireBAM v26.11.4: the next 'install' runs phase 6 again, for v26.12.0")" "0 1 2 3 4 5 7 |1"
check "  that one again -> phase 6, done meanwhile, stays done" "$(mark_phase_done 6; unit v26.12.0; phase4 'FIREBAM_TAG=v26.12.0')|$(said 'is built and installed already')|$(six)" "0|1|yes 0"
check "  with --force as well"                                "$(phase4 'FORCE=1 FIREBAM_TAG=v26.12.0')|$(grep -c '^make' "$WORK/calls")|$(six)" "0|1|yes 0"
there 0 1 2 3 4 5 6; check "set up and not started: another one -> built, recorded" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(recorded | cut -d'|' -f1-3)|$(six)" "0|$NEW|no 1"
# What 0.2.0-rc1 could leave: v26.11.4 has been started and the unit starts it, and v26.12.0 is what is recorded.
rc1() { there 0 1 2 3 4 5 6 7 8; phase4 'FIREBAM_TAG=v26.12.0' >/dev/null; mark_phase_done 6; state_set fd_first_start ok; before=$(recorded); }
rc1; check "another one is recorded than the unit starts: that other one -> refused" "$(phase4 'FORCE=1 FIREBAM_TAG=v26.12.0')|$(said "$KEEPS")|$([[ "$(recorded)" == "$before" ]] && echo same)" "1|1|same"
check "  the one that runs -> built and recorded again, phase 6 stays done" "$(SAYS="26.11.4 ($C1)"; phase4 'FIREBAM_TAG=v26.11.4')|$(recorded | cut -d'|' -f1-3)|$(six)" "0|v26.11.4|$C1|$I3|yes 0"
# The unit phase 6 writes on a host with systemd-resolved's stub runs configure through nsenter (fd_unit_text):
# its ExecStartPre= starts with +/usr/bin/nsenter. The release is ExecStart='s all the same.
stubunit() { printf 'nameserver 127.0.0.53\n' >"$WORK/stub-resolv.conf"; ( HOST_RESOLV_CONF="$WORK/stub-resolv.conf"; fd_unit_text ) >"$SOLANA_SERVICE"; }
there 0 1 2 3 4 5 6; stubunit
check "a unit that runs configure through nsenter (the form under test) -> its release" "$(grep -c '^ExecStartPre=+/usr/bin/nsenter ' "$SOLANA_SERVICE")|$(_fd_unit_tag)" "1|v26.11.4"
check "  the same tag with --force -> built again, phase 6 stays done" "$(SAYS="26.11.4 ($C1)"; phase4 'FORCE=1')|$(six)" "0|yes 0"
there 0 1 2 3 4 5 6; stubunit
check "  set up and not started: another one -> phase 6 runs again, and says what the unit starts" "$(phase4 'FIREBAM_TAG=v26.12.0')|$(six)|$(said "solana.service starts FireBAM v26.11.4: the next 'install' runs phase 6 again, for v26.12.0")" "0|no 1|1"

echo "== another FIREBAM_TAG, and 'install' leaves phase 4 out =="
# skipped <what comes before it>: a plain 'install' with phases 0-7 done, up to the reboot
skipped() { strict "${1:-}
CLIENT=firebam; run_phase() { echo \"RAN \$1\"; }; _install_reboot_boundary() { return 1; }; install_run"; printf '|%s|%s' "$(grep -c 'FIREBAM_TAG is' "$WORK/out")" "$(grep -c '^RAN' "$WORK/out")"; }
idle_tag() { printf '[WARN] FIREBAM_TAG is %s, and that does nothing: phase 4 has built FireBAM %s and does not run twice. ' "$1" "$2"; }
there 0 1 2 3 4 5 6 7
check "not started yet -> a warning, and how to build it"     "$(skipped 'FIREBAM_TAG=v26.12.0')|$(said "$(idle_tag v26.12.0 v26.11.4)To build v26.12.0: $DEEPLOY_CMD install --only 4")" "0|1|0|1"
state_set fd_first_start ok
check "started -> a warning, and that it would be an upgrade" "$(skipped 'FIREBAM_TAG=v26.12.0')|$(said "$(idle_tag v26.12.0 v26.11.4)v26.12.0 would be an upgrade, which is not in this version of DeePloy.")" "0|1|0|1"
check "the one that is there, or none named -> not a word"    "$(skipped 'FIREBAM_TAG=v26.11.4') $(skipped 'unset FIREBAM_TAG')" "0|0|0 0|0|0"
rc1; check "another one is recorded than the unit starts: the one that runs -> how to build it again" "$(skipped 'FIREBAM_TAG=v26.11.4')|$(said "$(idle_tag v26.11.4 v26.12.0)To build v26.11.4: $DEEPLOY_CMD install --only 4")" "0|1|0|1"
there 0 1 2 3 4 5 6 7
clear_phase 4
check "phase 4 is still to run -> not a word: it looks at the tag itself" "$(skipped 'FIREBAM_TAG=v26.12.0')" "0|0|1"
mark_phase_done 4; state_set client jito
check "an Agave box -> not a word"                            "$(skipped 'unset CLIENT; FIREBAM_TAG=v26.12.0; client_is_fd() { return 1; }')" "0|0|0"
SAYS="26.11.4 ($C1)"; rm -rf "${PROC_ROOT:?}"/* "$SOLANA_SERVICE"

echo "== a dry run changes nothing =="
fresh; rm -rf "$FD_ROOT" "$SOLANA_INSTALL_DIR"
DRYOUT=$( ( DRY_RUN=1; set -Eeuo pipefail; CLIENT=firebam; _state_shadow_init; toolchain_build; echo "PLAN=$(fd_bin)"; rm -rf "$_STATE_SHADOW" ) 2>&1 ); DRC=$?
check "it goes through the whole phase"                   "$DRC|$(grep -c 'would run: make -j48 firedancer MACHINE=linux_gcc_zen4' <<<"$DRYOUT")|$(sed -n 's/^PLAN=//p' <<<"$DRYOUT")" "0|1|$I3"
check "nothing is there afterwards"                       "$([[ -e "$FD_ROOT" ]] && echo made)|$(find "$DEEPLOY_STATE_DIR/state.d" -type f | wc -l | tr -d ' ')" "|0"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
