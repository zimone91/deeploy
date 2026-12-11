#!/usr/bin/env bash
# From DeePloy: a CPU for each receive channel of the network card.
#
#   deeploy-fd-irqpin.sh <interface> <driver> <CPUs, such as 0,24>
#
# deeploy-fd-irqpin.service runs it after every start of the validator. When
# Firedancer starts, it lets every interrupt that can move run on any of the
# housekeeping CPUs, and the kernel may then put two channels of the card on one of
# them. This gives channel 0 the first CPU of the list, channel 1 the second, and so
# on, round the list. It prints a line for each interrupt and changes nothing else.
# The validator does not wait for it, and starts whether it works or not.
set -uo pipefail
export LC_ALL=C

XDP_WAIT=60                                       # seconds
ROOT="${DEEPLOY_IRQPIN_ROOT:-}"                   # tests: a directory with a proc/ and a sys/ of its own

nic=${1:-} driver=${2:-} list=${3:-}
if [[ -z "$nic" || -z "$driver" ]] || ! [[ "$list" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]]; then
    echo "usage: ${0##*/} <interface> <driver> <CPUs, such as 0,24>" >&2
    exit 2
fi
cpus=()
for part in ${list//,/ }; do
    for ((c = ${part%-*}; c <= ${part#*-}; c++)); do cpus+=("$c"); done
done

# systemd runs this after every start of the validator, and one time more: the moment
# it dies, while the seconds to its restart are counted. That run has to end at once. If
# it still waited here when the restart comes, systemd would not begin another one, and
# the time left might be too short.
validator_is_up() { [[ "$(systemctl is-active solana.service 2>/dev/null)" == active ]]; }

# Firedancer attaches its XDP program when the card is ready. Before that its own
# start may still change the channels, and their interrupts with them.
xdp_is_on() {
    local link
    link=$(ip link show dev "$nic" 2>/dev/null) || return 1
    grep -qE '[[:space:]]xdp(generic|offload|multi)?[[:space:]]|prog/xdp' <<<"$link"
}
for ((waited = 0; ; waited++)); do
    if ! validator_is_up; then
        echo "${nic}: solana.service is not up, so there is nothing to do until it starts"
        exit 0
    fi
    xdp_is_on && break
    if (( waited >= XDP_WAIT )); then
        echo "${nic}: no XDP program on it after ${XDP_WAIT} s, so Firedancer does not use it: nothing was changed"
        exit 1
    fi
    sleep 1
done

# The interrupts of the card's own PCI function, by number. Not simply every line of
# /proc/interrupts with the right name: a second port of the card has the same names.
card_interrupts() {
    local f
    for f in "$ROOT/sys/class/net/$nic/device/msi_irqs"/*; do
        if [[ "${f##*/}" =~ ^[0-9]+$ ]]; then echo "${f##*/}"; fi
    done | sort -n
}
handler() { awk -v irq="$1:" '$1 == irq {print $NF; exit}' "$ROOT/proc/interrupts" 2>/dev/null; }

pin() {                                           # <interrupt> <channel>
    local cpu=${cpus[$(( $2 % ${#cpus[@]} ))]} file="$ROOT/proc/irq/$1/smp_affinity_list" now
    { echo "$cpu" >"$file"; } 2>/dev/null
    now=$(cat "$file" 2>/dev/null)
    if [[ "$now" == "$cpu" ]]; then echo "${nic}: channel $2 (interrupt $1) is on CPU ${cpu}"
    else echo "${nic}: channel $2 (interrupt $1) could not be put on CPU ${cpu}; it stays on ${now:-a CPU that could not be read}"; fi
}

found=0
for irq in $(card_interrupts); do
    name=$(handler "$irq")
    case "$driver:$name" in
        mlx5_core:mlx5_comp*@*) channel=${name#mlx5_comp}; channel=${channel%%@*} ;;
        "ice:ice-$nic-TxRx-"* | "i40e:i40e-$nic-TxRx-"* | "ixgbe:$nic-TxRx-"*) channel=${name##*-} ;;
        # <interface>-TxRx-<channel>, but the driver cuts it at 17 characters, so the
        # channel is usually lost: they are taken in the order of their numbers.
        "bnxt_en:$nic-T"*) channel=$found ;;
        *) continue ;;
    esac
    [[ "$channel" =~ ^[0-9]+$ ]] || continue
    pin "$irq" "$channel"
    found=$((found + 1))
done
if (( found == 0 )); then echo "${nic} (${driver}): no interrupt of a receive channel was found, so nothing was changed"; fi
exit 0
