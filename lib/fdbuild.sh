#!/usr/bin/env bash
# ============================================================================
# DeePloy — lib/fdbuild.sh   (CLIENT=firebam, phase 4: FireBAM from source)
# FireBAM is built on the box it will run on: the release FIREBAM_TAG names (the
# pin, unless deeploy.conf says otherwise) is fetched, the instruction sets its
# build turns on are checked against this CPU, and the binary is checked, logged by
# its sha256 and installed as /opt/firebam/<tag>/bin/firedancer. Earlier releases
# stay beside it. solana and solana-keygen come from an Anza CLI release of their
# own, the one a jito-solana box installs too (DEEPLOY_ANZA_CLI_TAG).
#
# Requires: common.sh, constants.sh, toolchain.sh (the Anza CLI), fd.sh (the paths)
# and fdpreflight.sh (the CPU) sourced.
# ============================================================================

[[ -n "${_DEEPLOY_FDBUILD_SOURCED:-}" ]] && return 0
_DEEPLOY_FDBUILD_SOURCED=1

FIREBAM_SRC="${FIREBAM_SRC:-$FD_ROOT/src}"

# All the build needs: Firedancer's deps.sh is not run. curl is for the installer of
# the Anza CLI.
FD_BUILD_DEPS=(build-essential git ca-certificates python3 curl)
FD_BUILD_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# gcc's name for an instruction set, and /proc/cpuinfo's, which the FD_ISA lists of
# fdpreflight.sh use.
FD_GCC_ISA=(
    "__SSE4_2__ sse4_2"  "__AVX__ avx"  "__AVX2__ avx2"  "__FMA__ fma"  "__F16C__ f16c"
    "__BMI__ bmi1"  "__BMI2__ bmi2"  "__LZCNT__ abm"  "__POPCNT__ popcnt"  "__MOVBE__ movbe"
    "__PCLMUL__ pclmulqdq"  "__RDRND__ rdrand"  "__ADX__ adx"  "__AES__ aes"  "__SHA__ sha_ni"
    "__RDSEED__ rdseed"  "__CLFLUSHOPT__ clflushopt"  "__CLWB__ clwb"  "__XSAVEC__ xsavec"
    "__VAES__ vaes"  "__VPCLMULQDQ__ vpclmulqdq"  "__GFNI__ gfni"
    "__AVX512F__ avx512f"  "__AVX512CD__ avx512cd"  "__AVX512BW__ avx512bw"
    "__AVX512DQ__ avx512dq"  "__AVX512VL__ avx512vl"  "__AVX512VNNI__ avx512_vnni"
    "__AVX512VBMI__ avx512vbmi"  "__AVX512VBMI2__ avx512_vbmi2"  "__AVX512BITALG__ avx512_bitalg"
    "__AVX512VPOPCNTDQ__ avx512_vpopcntdq"  "__AVX512IFMA__ avx512ifma"
    "__AVX512BF16__ avx512_bf16"  "__AVX512FP16__ avx512_fp16"
)

_FD_BUILD_TARGET=""               # linux_gcc_<x>: config/machine/<target>.mk of the source
_FD_HEAD=""                       # the commit the source is at
_FD_SUBMODULE_AT=""               # the commit its tree records for the submodule; empty when it has none
_FD_BUILT=""                      # the binary make left
_FD_BUILT_SHA=""

# --- which release -----------------------------------------------------------
# FIREBAM_TAG, or the pin; nothing is asked. Phase 4 records it (firebam_tag); phase
# 3 resolves it too, before it erases anything, and records nothing.
_fd_tag_resolve() {
    local why note
    FIREBAM_TAG="${FIREBAM_TAG:-$DEEPLOY_PIN_FIREBAM_TAG}"
    why="$(deeploy_fd_tag_problem "$FIREBAM_TAG")" \
        || fail "refusing to build FireBAM: ${why}. Set FIREBAM_TAG to ${DEEPLOY_MIN_FIREBAM_TAG} or newer, or leave it out for ${DEEPLOY_PIN_FIREBAM_TAG}."
    _fd_tag_keep
    note="$(deeploy_fd_tag_note "$FIREBAM_TAG")"
    [[ -z "$note" ]] || warn "${note}. Building it anyway."
    _fd_is_pin || warn "${FIREBAM_TAG}: not the tested pin (${DEEPLOY_PIN_FIREBAM_TAG}); the commit is not checked"
}
_fd_is_pin() { [[ "$FIREBAM_TAG" == "$DEEPLOY_PIN_FIREBAM_TAG" ]]; }

# The release installed here (_FD_INSTALLED) is the one the unit starts and, before there is
# a unit, the one phase 4 recorded. Once a start has gone well (fd_first_start), or while a
# Firedancer runs, another one is an upgrade. Until then it can be chosen: a release that
# does not start on this box has to give way to one that does.
_fd_tag_upgrades() {                              # <release>
    _FD_INSTALLED=$(_fd_unit_tag); _FD_INSTALLED=${_FD_INSTALLED:-$(state_get firebam_tag "")}
    [[ -n "$_FD_INSTALLED" && "$_FD_INSTALLED" != "$1" ]] || return 1
    [[ "$(state_get fd_first_start "")" == ok ]] || fd_runs
}
# Phase 4 would build and record the other one, and the unit would go on starting this one.
_fd_tag_keep() {
    _fd_tag_upgrades "$FIREBAM_TAG" || return 0
    fail "Refusing: FireBAM ${_FD_INSTALLED} is installed on this box, and this run would build ${FIREBAM_TAG}. That is an upgrade, and FireBAM upgrades are not in this version of DeePloy. Nothing was changed. To build the installed one again, set FIREBAM_TAG=\"${_FD_INSTALLED}\"."
}

# 'install' leaves out a phase that is done, so a FIREBAM_TAG changed since phase 4 does
# nothing: it says so (install_run in deeploy.sh).
fd_tag_skipped() {
    local have how; how="To build ${FIREBAM_TAG:-}: $(deeploy_cmd) install --only 4"; have=$(state_get firebam_tag "")
    [[ -n "${FIREBAM_TAG:-}" && -n "$have" && "$FIREBAM_TAG" != "$have" ]] || return 0
    if _fd_tag_upgrades "$FIREBAM_TAG"; then how="${FIREBAM_TAG} would be an upgrade, which is not in this version of DeePloy."; fi
    warn "FIREBAM_TAG is ${FIREBAM_TAG}, and that does nothing: phase 4 has built FireBAM ${have} and does not run twice. ${how}"
}

# Phase 3, while the build is still ahead (toolchain_check_tag hands a FireBAM box
# over): what phase 4 fetches has to be there before a disk is erased. git ls-remote
# --exit-code answers 0 (found), 2 (no such ref) or anything else (no answer). The
# pin must be at its commit as well: a lightweight tag, as FireBAM's are, names the
# commit itself; an annotated one is an object of its own, and its ^{} line names it.
# "Does not exist", "has moved" and "could not check" are told apart, and all refuse.
fd_check_tag() {
    local refs rc=0 at="" where=""
    _fd_tag_resolve
    refs=$(GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --tags "$FIREBAM_REPO" \
        "refs/tags/${FIREBAM_TAG}" "refs/tags/${FIREBAM_TAG}^{}" 2>/dev/null) || rc=$?
    case "$rc" in
        0) ;;
        2) fail "Refusing: ${FIREBAM_TAG} does not exist in ${FIREBAM_REPO} (no refs/tags/${FIREBAM_TAG}), so phase 4 could not build it. Nothing was changed." ;;
        *) fail "Refusing: could not check that ${FIREBAM_TAG} exists in ${FIREBAM_REPO} (git ls-remote exited ${rc}). This phase erases disks before phase 4 builds that tag; it will not guess. Nothing was changed. Check the network, then run again." ;;
    esac
    if _fd_is_pin; then
        at=$(awk -v ref="refs/tags/${FIREBAM_TAG}" '$2 == ref {t = $1} $2 == ref "^{}" {c = $1} END {print (c != "" ? c : t)}' <<<"$refs")
        [[ "$at" =~ ^[0-9a-f]{40}$ ]] \
            || fail "Refusing: could not check which commit ${FIREBAM_TAG} is at in ${FIREBAM_REPO} (git ls-remote said '${refs}'). This phase erases disks before phase 4 builds that tag; it will not guess. Nothing was changed."
        [[ "$at" == "$DEEPLOY_PIN_FIREBAM_COMMIT" ]] \
            || fail "Refusing: ${FIREBAM_TAG} has moved. It is at ${at} in ${FIREBAM_REPO}, and DeePloy pinned it at ${DEEPLOY_PIN_FIREBAM_COMMIT}. Nothing was changed."
        where=" at the pinned commit"
    fi
    _toolchain_check_anza_release
    ok "${FIREBAM_TAG} exists in ${FIREBAM_REPO}${where}, and so does the Anza CLI release ${DEEPLOY_ANZA_CLI_TAG}"
}

# The build target phase 0 chose; asked of the CPU again when there is no record of it.
_fd_build_target() {
    _FD_BUILD_TARGET=$(state_get fd_target "")
    if [[ -z "$_FD_BUILD_TARGET" ]]; then
        _fd_cpu_target
        [[ -n "$_FD_TARGET" ]] || fail "refusing to build FireBAM: ${_FD_TARGET_WHY}"
        _FD_BUILD_TARGET=$_FD_TARGET
    fi
    [[ "$_FD_BUILD_TARGET" =~ ^linux_gcc_[a-z0-9_]+$ ]] \
        || fail "refusing to build FireBAM: '${_FD_BUILD_TARGET}' is not a build target"
}

# --- packages, the Anza CLI --------------------------------------------------
fd_build_deps() {
    step "Build dependencies"
    export DEBIAN_FRONTEND=noninteractive
    run apt-get update
    run apt-get install -y --no-install-recommends "${FD_BUILD_DEPS[@]}"
}

# The solana and solana-keygen of a FireBAM box. A box that has this release already
# is not asked to fetch it again.
_fd_anza_cli_there() {
    local bin="$ACTIVE_RELEASE/bin"
    [[ -x "$bin/solana-keygen" && "$("$bin/solana" --version 2>/dev/null || true)" == "solana-cli ${DEEPLOY_ANZA_CLI_TAG#v} "* ]]
}
fd_anza_cli() {
    if _fd_anza_cli_there; then
        ok "the Anza CLI ${DEEPLOY_ANZA_CLI_TAG} is installed already"
    else
        toolchain_anza_cli
        is_dry_run || _fd_anza_cli_there \
            || fail "the installer of the Anza CLI ${DEEPLOY_ANZA_CLI_TAG} ended, but ${ACTIVE_RELEASE}/bin does not hold that solana and a solana-keygen"
    fi
    state_set solana_bin "$ACTIVE_RELEASE/bin"    # deeploy_solana_bin reads it: later phases run without $HOME
}

# --- the source --------------------------------------------------------------
# A fresh shallow checkout every time. The pin is fetched by its commit, so a tag
# that moved changes nothing; any other release by its tag. Of the submodules the
# build uses one.
fd_fetch_source() {
    local ref="refs/tags/${FIREBAM_TAG}"
    if _fd_is_pin; then ref=$DEEPLOY_PIN_FIREBAM_COMMIT; fi
    step "Fetching FireBAM ${FIREBAM_TAG}"
    export GIT_TERMINAL_PROMPT=0
    if [[ -e "$FIREBAM_SRC" ]]; then run rm -rf "$FIREBAM_SRC"; fi
    run git init -q "$FIREBAM_SRC"
    run git -C "$FIREBAM_SRC" fetch -q --depth 1 "$FIREBAM_REPO" "$ref" \
        || fail "could not fetch ${ref} from ${FIREBAM_REPO}. Check the network, then run again."
    run git -C "$FIREBAM_SRC" checkout -q --detach FETCH_HEAD
    is_dry_run || _fd_check_commit
    if is_dry_run || [[ -n "$_FD_SUBMODULE_AT" ]]; then
        run git -C "$FIREBAM_SRC" submodule -q update --init "$FIREBAM_SUBMODULE" \
            || fail "could not fetch the submodule ${FIREBAM_SUBMODULE} of FireBAM ${FIREBAM_TAG}. Check the network, then run again."
    fi
    is_dry_run || _fd_check_source
}

_fd_check_commit() {
    _FD_HEAD=$(git -C "$FIREBAM_SRC" rev-parse HEAD 2>/dev/null || true)
    [[ "$_FD_HEAD" =~ ^[0-9a-f]{40}$ ]] \
        || fail "could not read which commit was fetched into ${FIREBAM_SRC} (git rev-parse HEAD gave '${_FD_HEAD}')"
    _FD_SUBMODULE_AT=$(git -C "$FIREBAM_SRC" ls-tree HEAD -- "$FIREBAM_SUBMODULE" 2>/dev/null | awk '$2 == "commit" {print $3}' || true)
    _fd_is_pin || return 0
    [[ "$_FD_HEAD" == "$DEEPLOY_PIN_FIREBAM_COMMIT" ]] \
        || fail "refusing to build ${FIREBAM_TAG}: the source is at ${_FD_HEAD}, not at the pinned ${DEEPLOY_PIN_FIREBAM_COMMIT}"
    [[ "$_FD_SUBMODULE_AT" == "$DEEPLOY_PIN_FIREBAM_SUBMODULE_COMMIT" ]] \
        || fail "refusing to build ${FIREBAM_TAG}: its tree names '${_FD_SUBMODULE_AT}' for ${FIREBAM_SUBMODULE}, not the pinned ${DEEPLOY_PIN_FIREBAM_SUBMODULE_COMMIT}"
}

# What is about to be built is what was fetched. git status sees a changed or an
# added file and a submodule at another commit, but not one that is not there at all.
_fd_check_source() {
    local at st
    if [[ -n "$_FD_SUBMODULE_AT" ]]; then
        at=$(git -C "$FIREBAM_SRC/$FIREBAM_SUBMODULE" rev-parse HEAD 2>/dev/null || true)
        [[ "$at" == "$_FD_SUBMODULE_AT" ]] \
            || fail "refusing to build ${FIREBAM_TAG}: its submodule ${FIREBAM_SUBMODULE} is at '${at}', not at ${_FD_SUBMODULE_AT}"
    fi
    st=$(git -C "$FIREBAM_SRC" status --porcelain --untracked-files=all 2>/dev/null) \
        || fail "could not check that the source in ${FIREBAM_SRC} is as it was fetched (git status failed)"
    [[ -z "$st" ]] \
        || fail "refusing to build ${FIREBAM_TAG}: the source in ${FIREBAM_SRC} is not as it was fetched: ${st%%$'\n'*}"
    ok "FireBAM ${FIREBAM_TAG} is commit ${_FD_HEAD}"
}

# --- the instruction sets ----------------------------------------------------
# Phase 0 asked the same of its own list for the target (_fd_pf_cpu). This asks the
# compiler that is about to build it, with the -march that target's .mk gives it: a
# set the binary uses and the CPU lacks is an illegal instruction, not an error.
_fd_check_isa() {
    local mk="$FIREBAM_SRC/config/machine/${_FD_BUILD_TARGET}.mk" march macros pair need="" missing
    if is_dry_run; then info "${C_DIM}[dry-run]${C_NC} would check the instruction sets of ${_FD_BUILD_TARGET} against this CPU"; return 0; fi
    [[ -f "$mk" ]] || fail "refusing to build ${FIREBAM_TAG}: it has no build target ${_FD_BUILD_TARGET} (${mk} is not there)"
    # A target may name a -march for an old gcc first; the last one is the one gcc 9 and newer get.
    march=$(grep -oE -- '-march=[A-Za-z0-9-]+' "$mk" | grep -v -- '=native$' | tail -n 1 | cut -d= -f2 || true)
    [[ -n "$march" ]] || fail "could not check the instruction sets of ${_FD_BUILD_TARGET}: ${mk} names no -march"
    macros=$(PATH="$FD_BUILD_PATH" gcc "-march=${march}" -dM -E - </dev/null 2>/dev/null || true)
    for pair in "${FD_GCC_ISA[@]}"; do
        if [[ "$macros" == *"#define ${pair% *} "* ]]; then need="${need:+$need }${pair#* }"; fi
    done
    [[ -n "$need" ]] || fail "could not check the instruction sets of ${_FD_BUILD_TARGET}: gcc -march=${march} names none"
    [[ -n "$(_fd_cpuinfo flags)" ]] || fail "could not check the instruction sets of ${_FD_BUILD_TARGET}: the flags of this CPU could not be read"
    missing=$(_fd_isa_missing "$need")
    [[ -z "$missing" ]] \
        || fail "refusing to build ${FIREBAM_TAG} for ${_FD_BUILD_TARGET}: gcc -march=${march} uses instructions this CPU does not have: ${missing}"
    ok "${_FD_BUILD_TARGET}: this CPU has every instruction set gcc -march=${march} uses"
}

# --- make --------------------------------------------------------------------
# env -i: nothing of this shell's environment (CC, CFLAGS, EXTRAS, BUILDDIR) gets
# into the build. nproc --all: plain nproc leaves out the isolated CPUs.
fd_compile() {
    local jobs b; local -a bins=()
    jobs=$(nproc --all)
    step "Building FireBAM ${FIREBAM_TAG} for ${_FD_BUILD_TARGET}"
    if is_dry_run; then
        info "${C_DIM}[dry-run]${C_NC} would run: make -j${jobs} firedancer MACHINE=${_FD_BUILD_TARGET}"
        _FD_BUILT="$FIREBAM_SRC/build/firedancer"
        return 0
    fi
    ( cd "$FIREBAM_SRC" && env -i HOME=/root PATH="$FD_BUILD_PATH" LC_ALL=C \
        make -j"$jobs" firedancer MACHINE="$_FD_BUILD_TARGET" ) \
        || fail "the build of FireBAM ${FIREBAM_TAG} failed (make's own lines are above)"
    # build/linux/gcc/<target>/<gcc's version>/bin/firedancer
    while IFS= read -r b; do if [[ -n "$b" ]]; then bins+=("$b"); fi; done \
        < <(find "$FIREBAM_SRC/build" -type f -path '*/bin/firedancer' 2>/dev/null)
    (( ${#bins[@]} == 1 )) \
        || fail "the build of FireBAM ${FIREBAM_TAG} left ${#bins[@]} binaries under ${FIREBAM_SRC}/build, and one was expected: ${bins[*]-}"
    _FD_BUILT=${bins[0]}
    _fd_check_binary "$_FD_BUILT"
}

_fd_sha256() { sha256sum "$1" 2>/dev/null | awk '{print $1}' || true; }

# "<v>26.11.3" and "26.11.3" -> "26.11.3": the same numbers, however they are padded.
_fd_version_numbers() {
    local a b c
    IFS=. read -r a b c <<<"${1#v}"
    printf '%d.%d.%d' "$((10#$a))" "$((10#$b))" "$((10#$c))"
}

# It needs nothing but libc and libm, and it is the release and the commit that were
# fetched. 'firedancer version' prints "26.11.3 (<commit>)".
_fd_check_binary() {                              # <binary>
    local libs lib extra="" said re='^([0-9]+\.[0-9]+\.[0-9]+) \(([0-9a-f]{40})\)$'
    libs=$(ldd "$1" 2>/dev/null || true)
    [[ "$libs" == *libc.so.6* ]] || fail "could not read which libraries ${1} needs (ldd said '${libs}')"
    while read -r lib _; do
        case "${lib##*/}" in
            linux-vdso.so.1|libc.so.6|libm.so.6|ld-linux-x86-64.so.2) ;;
            *) extra="${extra:+$extra }$lib" ;;
        esac
    done <<<"$libs"
    [[ -z "$extra" ]] || fail "refusing to install FireBAM ${FIREBAM_TAG}: the binary needs more than libc and libm: ${extra}"
    said=$("$1" version 2>/dev/null || true); said=${said%%$'\n'*}
    [[ "$said" =~ $re ]] || fail "could not read the version of the binary that was built ('firedancer version' said '${said}')"
    if [[ "$(_fd_version_numbers "${BASH_REMATCH[1]}")" != "$(_fd_version_numbers "$FIREBAM_TAG")" || "${BASH_REMATCH[2]}" != "$_FD_HEAD" ]]; then
        fail "refusing to install FireBAM ${FIREBAM_TAG}: the binary says '${said}', and the source is ${FIREBAM_TAG} at ${_FD_HEAD}"
    fi
    _FD_BUILT_SHA=$(_fd_sha256 "$1")
    [[ "$_FD_BUILT_SHA" =~ ^[0-9a-f]{64}$ ]] || fail "could not read the sha256 of ${1}"
    ok "firedancer ${said}"
}

# --- install -----------------------------------------------------------------
# Copied beside its place and renamed into it: a Firedancer that runs from there
# keeps its file, and an interrupted copy leaves the old one.
fd_install_build() {
    local dir="$FD_ROOT/$FIREBAM_TAG" at
    run install -d -m 0755 "$FD_ROOT" "$dir" "$dir/bin"
    run install -m 0755 "$_FD_BUILT" "$dir/bin/.firedancer.new"
    run mv -f "$dir/bin/.firedancer.new" "$dir/bin/firedancer"
    if ! is_dry_run; then
        [[ "$(_fd_sha256 "$dir/bin/firedancer")" == "$_FD_BUILT_SHA" ]] \
            || fail "${dir}/bin/firedancer is not the binary that was built (its sha256 is not ${_FD_BUILT_SHA})"
        ok "Installed ${dir}/bin/firedancer, sha256 ${_FD_BUILT_SHA}"
    fi
    # Phase 6 has written a unit and a config for one release.
    at=$(_fd_unit_tag)
    if [[ "$at" != "$FIREBAM_TAG" ]] && is_phase_done 6; then
        info "solana.service starts ${at:+FireBAM }${at:-nothing}: the next 'install' runs phase 6 again, for ${FIREBAM_TAG}"
        clear_phase 6
    fi
    state_set firebam_tag "$FIREBAM_TAG"
    state_set firebam_commit "$_FD_HEAD"
    state_set fd_bin "$dir/bin/firedancer"
    state_set fd_bin_sha256 "$_FD_BUILT_SHA"
}

# This release is installed, and the file is the one phase 4 installed.
_fd_is_built() {
    local bin="$FD_ROOT/$FIREBAM_TAG/bin/firedancer" sha
    sha=$(state_get fd_bin_sha256 "")
    [[ -x "$bin" && -n "$sha" && "$(_fd_sha256 "$bin")" == "$sha" ]] || return 1
    ! _fd_is_pin || [[ "$(state_get firebam_commit "")" == "$DEEPLOY_PIN_FIREBAM_COMMIT" ]]
}

# --- orchestrator ------------------------------------------------------------
fd_toolchain_run() {
    require_root
    _fd_tag_resolve
    if [[ "${FORCE:-0}" != 1 ]] && _fd_is_built; then
        fd_anza_cli
        ok "FireBAM ${FIREBAM_TAG} is built and installed already: $(state_get fd_bin), sha256 $(state_get fd_bin_sha256) (--force builds it again)"
        return 0
    fi
    _fd_build_target
    fd_build_deps
    fd_anza_cli
    fd_fetch_source
    _fd_check_isa
    fd_compile
    fd_install_build
}
