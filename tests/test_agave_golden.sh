#!/usr/bin/env bash
# ============================================================================
# DeePloy — the Agave path is what it was before the FireBAM path came in.
# Three simulated boxes run phases 0 to 7 and the reboot gate. Every external
# command is mocked and every path sandboxed, as in test_integration.sh. What
# DeePloy wrote (each file, its mode and its text) and every command it ran
# through run(), in order, is compared byte for byte with the recording of that
# box in tests/golden/.
#
# The recordings were made at v0.1.2, before the first line of the FireBAM path, and
# again for each change meant for both clients: chrony in phase 1, and doublezerod's
# socket (when its drop-ins, too, went into the sandbox).
# A difference is a change of the Agave path. A commit that means to make one
# records again, on the same OS as CI, and says so:
#     bash tests/test_agave_golden.sh --record
#
# The mocks shadow real commands and are called indirectly. SC2016: the mock
# scripts hold literal $1.
# shellcheck disable=SC2329,SC2034,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GOLDEN="$HERE/golden"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

PASS=0; FAIL=0
check() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$3" "$2"; fi; }

# box <name> — run one box in a process of its own; its record goes to stdout.
#   mlx5   mlx5_core, 48 CPUs, two NVMe, BAM, DoubleZero
#   bnxt   bnxt_en, 64 CPUs, two NVMe, the relayer, no DoubleZero
#   plain  a driver without XDP, 32 CPUs, the two NVMe joined in a RAID that is broken up
box() {                                           # <name> [NAME=value]...
    local name=$1; shift
    env -i HOME="$OUT/home-$name" PATH="$PATH" LC_ALL=C TERM=dumb BOX="$name" BOX_ROOT="$ROOT" "$@" bash "$HERE/test_agave_golden.sh" --box
}

# ---------------------------------------------------------------------------
run_box() {                                       # in the process box() starts
    umask 022
    W="$(mktemp -d)"
    trap 'rm -rf "$W"' EXIT
    export HOME="$W/home" TMPDIR="$W/tmp" RUN_TS=20261211-000000
    mkdir -p "$W/home" "$W/tmp" "$W/bin" "$W/sys/etc/default" "$W/sys/root" "$W/sys/etc/needrestart" "$W/install/releases"
    export DEEPLOY_STATE_DIR="$W/state" DEEPLOY_BACKUP_DIR="$W/backups" DEEPLOY_LOG_DIR="$W/logs"
    export NONINTERACTIVE=1 DEEPLOY_COLOR=never ASSUME_YES=1
    # everything DeePloy writes lands under $W/sys, and nothing else does
    local S="$W/sys"
    export GRUB_FILE="$S/etc/default/grub" PERF_SCRIPT_FILE="$S/perf.sh" PERF_SERVICE_FILE="$S/perf.service" CPUFREQ_DEFAULT_FILE="$S/etc/default/cpufrequtils"
    export SYSCTL_FILE="$S/21.conf" SYSCTL_SERVICE_FILE="$S/sysctl.service" LIMITS_FILE="$S/limits.conf" SYSTEM_CONF="$S/system.conf"
    export FSTAB_FILE="$S/etc/fstab" LEDGER_MOUNT="$S/mnt/ledger" ACCOUNTS_MOUNT="$S/mnt/accounts" SOLANA_LINK="$S/root/solana"
    export XFS_SYSCTL_FILE="$S/etc/22-agave-xfs.conf" XFS_MODLOAD_FILE="$S/etc/modules-load-xfs.conf" SWAPFILE="$S/no-swapfile"
    export SOLANA_SERVICE="$S/solana.service" LOGROTATE_FILE="$S/logrotate" NEEDRESTART_DIR="$S/etc/needrestart"
    export MLX5_IRQ_SERVICE="$S/mlx5.service" NIC_TUNING_SERVICE="$S/nic-tuning.service" SSHD_CONFIG="$S/etc/sshd_config"
    export FAIL2BAN_JAIL_DROPIN="$S/etc/fail2ban-deeploy-sshd.local" RESUME_SERVICE_FILE="$S/deeploy-resume.service"
    export CHRONY_SOURCES="$S/etc/chrony/sources.d/deeploy.sources" CHRONY_CONF="$W/chrony.conf" DZ_OVERRIDE_CONF="$S/etc/systemd/system/doublezerod.service.d/override.conf"
    export SOLANA_INSTALL_DIR="$W/install" MOSTLY_THRESHOLD_ROOT="$W/mct" SOLANA_BIN="$W/bin" XDP_COMPAT_SRC="$W/xdp-compat"
    export OS_RELEASE_FILE="$W/os-release" PROC_CPUINFO="$W/cpuinfo" PROC_MEMINFO="$W/meminfo" PROC_MDSTAT="$W/mdstat"
    export SSH_PORT=2222 JITO_TAG=v4.5.0-jito VOTE_ACCOUNT_PUBKEY=Vote1111111111111111111111111111111111111111
    local CPUS DRIVER
    case "$BOX" in
        mlx5)  CPUS=48 DRIVER=mlx5_core; export DZ_ENABLED=true ;;
        bnxt)  CPUS=64 DRIVER=bnxt_en;   export DZ_ENABLED=false MEV_MODE=relayer ;;
        plain) CPUS=32 DRIVER=igb;       export DZ_ENABLED=false ;;
        *)     echo "no such box: $BOX" >&2; return 2 ;;
    esac
    HALF=$((CPUS / 2))
    printf '#Port 22\nPermitRootLogin yes\n' >"$SSHD_CONFIG"
    printf 'GRUB_TIMEOUT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet console=tty0 isolcpus=9"\nGRUB_CMDLINE_LINUX="net.ifnames=0"\n' >"$GRUB_FILE"
    printf '/dev/sda2 / ext4 defaults 0 1\n/swapfile none swap sw 0 0\n' >"$FSTAB_FILE"
    printf 'ENABLE="true"\nGOVERNOR="ondemand"\n' >"$CPUFREQ_DEFAULT_FILE"
    printf '[Manager]\n#DefaultLimitNOFILE=1024:524288\n' >"$SYSTEM_CONF"
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE_FILE"
    { echo "model name : AMD EPYC 9354"; echo "flags : fpu aes sse2 avx"; local i; for ((i = 0; i < CPUS; i++)); do echo "processor : $i"; done; } >"$PROC_CPUINFO"
    printf 'MemTotal:       395264000 kB\nSwapTotal:       2097152 kB\n' >"$PROC_MEMINFO"
    : >"$PROC_MDSTAT"
    [[ "$BOX" != plain ]] || printf 'md127 : active raid0 nvme1n1[1] nvme0n1[0]\n' >"$PROC_MDSTAT"
    printf 'confdir /etc/chrony/conf.d\nsourcedir /etc/chrony/sources.d\n' >"$CHRONY_CONF"
    printf '#!/bin/bash\ncase "$1" in new) for a in "$@"; do [ "$p" = -o ] && o="$a"; p="$a"; done; echo x >"$o" ;; pubkey) case "$2" in *unstaked*) echo Unstaked111111111111111111111111111111111 ;; *) echo Other1111111111111111111111111111111111111 ;; esac ;; esac\n' >"$W/bin/solana-keygen"
    printf '#!/bin/bash\nexit 0\n' >"$W/bin/solana"
    chmod +x "$W/bin/solana-keygen" "$W/bin/solana"

    # shellcheck source-path=SCRIPTDIR source=../deeploy.sh
    source "$ROOT/deeploy.sh"
    DRY_RUN=0 common_init
    CALLS="$W/calls"; : >"$CALLS"

    # --- probes ---
    require_root() { :; }
    eval "_golden_$(declare -f deeploy_path_mode)"   # the real one, under another name: the record prints each file's mode
    deeploy_path_uid()  { echo 0; }
    deeploy_path_mode() { echo 755; }
    uname()        { echo x86_64; }
    _cpu_total()   { echo $((HALF * 2)); }
    _cpu_siblings() { local c=$1; if (( c < HALF )); then echo "$c,$((c + HALF))"; else echo "$((c - HALF)),$c"; fi; }
    eval "ethtool() { if [[ \"\$1\" == -g ]]; then printf 'Ring parameters for %s:\nCurrent hardware settings:\nRX:\t\t\t1024\nTX:\t\t\t1024\n' \"\$2\"; else echo 'driver: $DRIVER'; fi; }"
    ip()           { case "$*" in *"link show doublezero"*) return 1 ;; *"route show default"*) echo "default via 10.0.0.1 dev enp1s0" ;; *"route get"*) echo "1.1.1.1 dev enp1s0 src 203.0.113.7" ;; *) echo "enp1s0 UP" ;; esac; }
    lsblk()        { local last=${!#}; case "$*" in *"NAME,SIZE,TYPE,ROTA,MODEL"*) printf '%s\n' "nvme0n1 1920383410176 disk 0 SAMSUNG" "nvme1n1 1920383410176 disk 0 SAMSUNG" "sda 256060514304 disk 0 BOOT" ;;
                         *"-b -o SIZE"*) echo 1920383410176 ;; *"-o MODEL"*) echo SAMSUNG ;;
                         *"-nr -o MOUNTPOINT"*) case "$last" in */sda) echo "/" ;; *) echo "" ;; esac ;;
                         *"-nr -o FSTYPE"*) echo "" ;; *) echo "  (tree)" ;; esac; }
    findmnt() {
        local last=${!#}
        case "$*" in
            *"-no TARGET"*) case "$*" in *--target*) echo "/" ;; *) case "$last" in "$ACCOUNTS_MOUNT"|"$LEDGER_MOUNT") : ;; *) echo "/" ;; esac ;; esac ;;
            *"-no FSTYPE"*) : ;;
            *"-no SOURCE"*) case "$last" in
                "$ACCOUNTS_MOUNT"|"$LEDGER_MOUNT")        # after 'mount -a': the disk fstab names for the point
                    grep -q '^mount -a' "$CALLS" || return 1
                    awk -v m="$last" '$2 == m {d = $1; sub(/^UUID=UUID-/, "/dev/", d); print d; f = 1} END {exit !f}' "$FSTAB_FILE" ;;
                *) echo "/dev/sda2" ;; esac ;;
            *) echo "/dev/sda2" ;;
        esac
    }
    blkid()        { local d=${!#}; echo "UUID-${d##*/}"; }
    mountpoint()   { return 1; }
    timedatectl()  { echo yes; }
    ss()           { printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:*\n'; }
    sshd()         { return 1; }
    df()           { printf 'FS 1G Used Avail Use Mounted\n/dev/x 1800G 10G 1790G 1%% /m\n'; }
    ping()         { local h=${!#}; case "$h" in *frankfurt*) printf '%s\n' "0% packet loss" "rtt min/avg/max/mdev = 7/8.0/9/0.3 ms" ;; *) printf '%s\n' "100% packet loss"; return 1 ;; esac; }
    curl()         { case "$*" in *getGenesisHash*) printf '{"result":"5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d"}' ;; *http_code*) printf 200 ;; *) : ;; esac; }
    _install_read_isolated() { state_get isolated_set ""; }
    _install_read_cmdline()  { echo "not rebooted"; }
    # --- mutations: nothing runs, and run() below writes each one down ---
    local c
    for c in apt-get ufw systemctl blkdiscard mount swapoff umount mdadm cargo rustup setcap getcap sysctl logger git mkfs.xfs chattr doublezero; do eval "${c}() { :; }"; done
    # a fresh box: systemd-timesyncd keeps the clock until chrony is installed, and no validator runs
    systemctl() {
        case "$*" in
            "is-active --quiet chrony")            grep -q '^apt-get install .* chrony$' "$CALLS" ;;
            "is-active --quiet systemd-timesyncd") ! grep -q '^apt-get install .* chrony$' "$CALLS" ;;
            "is-active --quiet ntp"|"is-active --quiet ntpsec"|"is-active --quiet openntpd"|"is-active --quiet solana") return 1 ;;
        esac
    }
    chronyc() { case "$*" in "-c -n tracking") echo 'C0000201,192.0.2.1,3,1765432100.123456789,-0.000012345,0.000001234,0.000023456,-12.345,0.001,0.123,0.001234567,0.000345678,64.5,Normal' ;;
                             "-c -n sources")  echo '^,*,192.0.2.1,2,6,17,23,-0.000012345,-0.000014567,0.000987654' ;; esac; }
    bash() { :; }                                 # phase 6 runs nic-tuning.sh and checks validator.sh with -n
    GRUB_CFG_CANDIDATES=("$W/grub.cfg")
    update-grub() { printf 'linux /boot/vmlinuz ro %s\n' "$(sed -n 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"$/\1/p' "$GRUB_FILE" | tail -1)" >"$W/grub.cfg"; }
    require_yes()  { return 0; }
    for c in toolchain_deps toolchain_rust toolchain_anza_cli toolchain_fetch_source toolchain_apply_overlay toolchain_inject_lto_profile \
             toolchain_patch_cargo_script toolchain_compile toolchain_install_release toolchain_write_threshold toolchain_setcap toolchain_verify; do eval "${c}() { :; }"; done
    eval "_golden_$(declare -f run)"              # run() itself, under another name
    run() { printf '%s\n' "$*" >>"$CALLS"; _golden_run "$@"; }

    local p
    for p in 0 1 2 3 4 5 6 7; do run_phase "$p" >"$W/phase-$p.out" 2>&1 || { echo "phase $p failed:"; tail -5 "$W/phase-$p.out"; return 1; }; done
    install_run >"$W/gate.out" 2>&1 || { echo "the reboot gate failed:"; tail -5 "$W/gate.out"; return 1; }

    # --- the record ---
    {
        local f
        while IFS= read -r f; do
            if [[ -L "$S/$f" ]]; then printf '=== link %s -> %s\n' "$f" "$(readlink "$S/$f")"
            else printf '=== file %s %s\n' "$f" "$(_golden_deeploy_path_mode "$S/$f")"; cat "$S/$f"; [[ -z "$(tail -c 1 "$S/$f")" ]] || printf '\n(no newline at the end)\n'; fi
        done < <(cd "$S" && find . \( -type f -o -type l \) | LC_ALL=C sort)
        echo '=== the swap, from a keypair file'
        keys_print_swap_steps agave-validator "$LEDGER_PATH" "$STAKED_KEYPAIR"
        echo '=== the swap, over ssh'
        keys_print_swap_steps agave-validator "$LEDGER_PATH"
        echo '=== the commands, in order'
        cat "$CALLS"
    } | sed -e "s|$W|@BOX@|g" -e "s|$ROOT|@REPO@|g" -E -e 's|/tmp/deeploy\.[A-Za-z0-9]{6}|/tmp/deeploy.@@@@@@|g'
}

case "${1:-}" in
    --box) run_box; exit $? ;;
    --record)
        mkdir -p "$GOLDEN"
        for b in mlx5 bnxt plain; do box "$b" >"$GOLDEN/agave-$b.txt" || exit 1; printf '%s: %s lines\n' "$b" "$(wc -l <"$GOLDEN/agave-$b.txt" | tr -d ' ')"; done
        exit 0 ;;
esac

echo "== the Agave path writes and runs what it did at v0.1.2 =="
for b in mlx5 bnxt plain; do
    box "$b" >"$OUT/$b.txt" 2>"$OUT/$b.err"; rc=$?
    check "box $b: the install ran to the reboot gate" "$rc" "0"
    # a record of nothing would equal a recording of nothing
    check "box $b: validator.sh, solana.service, the GRUB line and the commands are in the record" \
        "$(grep -c '^exec agave-validator' "$OUT/$b.txt")|$(grep -c '^ExecStart=.*/validator.sh' "$OUT/$b.txt")|$(grep -c '^GRUB_CMDLINE_LINUX_DEFAULT=' "$OUT/$b.txt")|$(grep -c '^systemctl reboot' "$OUT/$b.txt")" "1|1|1|1"
    if diff "$GOLDEN/agave-$b.txt" "$OUT/$b.txt" >"$OUT/$b.diff" 2>&1; then d=same; else d=differs; sed -n 1,40p "$OUT/$b.diff"; fi
    check "box $b: byte for byte the recording tests/golden/agave-$b.txt" "$d" "same"
done

box mlx5 CLIENT=jito >"$OUT/jito.txt" 2>/dev/null
check "CLIENT=jito is the same as no CLIENT" "$(diff -q "$GOLDEN/agave-mlx5.txt" "$OUT/jito.txt" >/dev/null 2>&1 && echo same || echo differs)" "same"

echo "== a change is seen =="
box mlx5 GOSSIP_PORT=8002 >"$OUT/other.txt" 2>/dev/null
check "another gossip port: validator.sh and the firewall differ from the recording" \
    "$(diff "$GOLDEN/agave-mlx5.txt" "$OUT/other.txt" | grep -c '^> .*8002')" "3"

echo ""
echo "==================================="
printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "==================================="
[[ "$FAIL" -eq 0 ]]
