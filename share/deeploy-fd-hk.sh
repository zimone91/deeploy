#!/usr/bin/env bash
# deeploy-fd-hk.sh <cpus> — run at boot by deeploy-fd-hk.service, before Firedancer
# starts. <cpus> is the list of the housekeeping CPUs, such as 0,24: everything but
# Firedancer's tiles runs on them, the network card's interrupts first of all.
#
#   1. Their slow idle states are turned off, those a CPU takes more than 10 us to leave:
#      C6 on Intel, C2 on AMD. An idle CPU is in the slowest one most of the time, so every
#      packet would wait for that. C1 and C1E stay. By the time and not by the name: each
#      driver of the kernel has names of its own (intel_idle C6, acpi_idle C2).
#      The other CPUs keep theirs: a tile never sleeps, and its SMT sibling should.
#   2. kswapd and kcompactd are put on them. Before Linux 6.14 these two ask for every
#      CPU of their NUMA node, the isolated ones included, and would push a tile aside.
#
# A kernel without cpuidle has no such states, and that is no error. Exit 0 when all
# there was to do is done. Firedancer starts either way.
set -u
export LC_ALL=C
CPUS=${1:?usage: deeploy-fd-hk.sh <cpus>}
SLOW=10                                           # us. Linux 6.8, Intel CPUs with AVX2: C1E 10 at most, the next state 33 at least
SYS_CPU=${DEEPLOY_SYS_CPU:-/sys/devices/system/cpu}       # overridable for the tests
PROC=${DEEPLOY_PROC:-/proc}
[[ "$CPUS" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] || { echo "deeploy-fd-hk: '${CPUS}' is not a list of CPUs"; exit 2; }

expand() {                                        # 0,24-25 -> one number a line
    local part i IFS=,
    for part in $1; do for ((i = ${part%-*}; i <= ${part#*-}; i++)); do echo "$i"; done; done
}

rc=0 states=0 names="" threads=0
for c in $(expand "$CPUS"); do
    for s in "$SYS_CPU/cpu$c/cpuidle"/state[0-9]*; do
        [[ -d "$s" ]] || continue
        name=$(cat "$s/name" 2>/dev/null) us=$(cat "$s/latency" 2>/dev/null)
        if ! [[ "$us" =~ ^[0-9]+$ ]]; then echo "deeploy-fd-hk: CPU $c: how long ${name:-${s##*/}} takes to leave could not be read"; rc=1; continue; fi
        (( 10#$us > SLOW )) || continue
        echo 1 >"$s/disable" 2>/dev/null || true
        if [[ "$(cat "$s/disable" 2>/dev/null)" == 1 ]]; then
            states=$((states + 1))
            [[ " $names " == *" $name "* ]] || names="${names:+$names }$name"
        else echo "deeploy-fd-hk: CPU $c: ${name} (${us} us) is still on"; rc=1; fi
    done
done
for p in $(pgrep -x 'kswapd[0-9]+|kcompactd[0-9]+'); do
    taskset -pc "$CPUS" "$p" >/dev/null 2>&1 || true
    got=$(awk '$1 == "Cpus_allowed_list:" {print $2}' "$PROC/$p/status" 2>/dev/null)
    if [[ -n "$got" && "$(expand "$got")" == "$(expand "$CPUS")" ]]; then threads=$((threads + 1))
    else echo "deeploy-fd-hk: $(cat "$PROC/$p/comm" 2>/dev/null || echo "process $p") is on CPUs ${got:-unknown}"; rc=1; fi
done
echo "deeploy-fd-hk: CPUs ${CPUS}: ${states} slow idle state(s) off${names:+ (${names})}, ${threads} kernel thread(s) moved here"
exit "$rc"
