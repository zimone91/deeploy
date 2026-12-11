#!/usr/bin/env bash
# deeploy-fd-hk.sh <cpus> — run at boot by deeploy-fd-hk.service, before Firedancer
# starts. <cpus> is the list of the housekeeping CPUs, such as 0,24: everything but
# Firedancer's tiles runs on them, the network card's interrupts first of all.
#
#   1. Their C6 idle states are turned off. A CPU takes 100 us and more to leave C6,
#      and an idle one is in it most of the time, so every packet would wait for that.
#      The other CPUs keep theirs: a tile never sleeps, and its SMT sibling should.
#   2. kswapd and kcompactd are put on them. Before Linux 6.14 these two ask for every
#      CPU of their NUMA node, the isolated ones included, and would push a tile aside.
#
# A kernel without cpuidle has no such states, and that is no error. Exit 0 when all
# there was to do is done. Firedancer starts either way.
set -u
export LC_ALL=C
CPUS=${1:?usage: deeploy-fd-hk.sh <cpus>}
SYS_CPU=${DEEPLOY_SYS_CPU:-/sys/devices/system/cpu}       # overridable for the tests
PROC=${DEEPLOY_PROC:-/proc}
[[ "$CPUS" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] || { echo "deeploy-fd-hk: '${CPUS}' is not a list of CPUs"; exit 2; }

expand() {                                        # 0,24-25 -> one number a line
    local part i IFS=,
    for part in $1; do for ((i = ${part%-*}; i <= ${part#*-}; i++)); do echo "$i"; done; done
}

rc=0 states=0 threads=0
for c in $(expand "$CPUS"); do
    for s in "$SYS_CPU/cpu$c/cpuidle"/state[0-9]*; do
        [[ -r "$s/name" && "$(cat "$s/name")" == C6* ]] || continue
        echo 1 >"$s/disable" 2>/dev/null || true
        if [[ "$(cat "$s/disable" 2>/dev/null)" == 1 ]]; then states=$((states + 1))
        else echo "deeploy-fd-hk: CPU $c: $(cat "$s/name") is still on"; rc=1; fi
    done
done
for p in $(pgrep -x 'kswapd[0-9]+|kcompactd[0-9]+'); do
    taskset -pc "$CPUS" "$p" >/dev/null 2>&1 || true
    got=$(awk '$1 == "Cpus_allowed_list:" {print $2}' "$PROC/$p/status" 2>/dev/null)
    if [[ -n "$got" && "$(expand "$got")" == "$(expand "$CPUS")" ]]; then threads=$((threads + 1))
    else echo "deeploy-fd-hk: $(cat "$PROC/$p/comm" 2>/dev/null || echo "process $p") is on CPUs ${got:-unknown}"; rc=1; fi
done
echo "deeploy-fd-hk: CPUs ${CPUS}: ${states} C6 state(s) off, ${threads} kernel thread(s) moved here"
exit "$rc"
