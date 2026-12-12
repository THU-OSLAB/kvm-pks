#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# This runner never inserts or removes modules on the host.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
mode=${1:-tcg}
qemu=${QEMU:-qemu-system-x86_64}
out=$(mktemp -d /tmp/kvm-pks-test.XXXXXXXX)
trap 'rm -rf "$out"' EXIT
case $mode in
    tcg) vm=("$qemu" -machine q35,accel=tcg -cpu max) ;;
    kvm|nested|stock)
        priv=()
        if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then priv=(sudo -n); fi
        cc -O2 -Wall -Wextra -Werror -static "$src/caps.c" -o "$out/caps"
        vm=("${priv[@]}" "$qemu" -machine q35,accel=kvm)
        ;;
    *) echo "usage: $0 {tcg|stock|nested [module-directory]|kvm}" >&2; exit 2 ;;
esac
case $mode in
    stock) "${priv[@]}" "$out/caps" 0; exit ;;
    kvm)
        "${priv[@]}" "$out/caps" 1
        vm+=(-cpu host,vmx=off,pks=on,enforce)
        ;;
    nested)
        mods=${2:-$src/../out}
        release=$(modinfo -F vermagic "$mods/kvm.ko" | cut -d' ' -f1)
        case $release in
            7.0.0-44-generic|6.6.144-0606144-generic) ;;
            *) echo "Unsupported VM release: $release" >&2; exit 1 ;;
        esac
        r=$out/root
        mkdir -p "$r"/{bin,proc,sys,dev}
        cp /usr/bin/busybox "$r/bin/"
        cp "$out/caps" "$r/bin/"
        cp "$mods"/{kvm.ko,kvm-intel.ko} "$r/"
        zstd -qdc "$(modinfo -k "$release" -n irqbypass)" >"$r/irqbypass.ko"
        install -m 755 "$src/nested-init" "$r/init"
        (cd "$r"; find . -print0 | cpio --null -o -H newc 2>/dev/null | gzip -1) >"$out/initrd"
        timeout 45 "${vm[@]}" -cpu host,vmx=on,pks=off -smp 2 -m 2048M \
            -kernel "/boot/vmlinuz-$release" -initrd "$out/initrd" \
            -append 'console=ttyS0 rdinit=/init panic=-1' -display none -monitor none \
            -serial stdio -no-reboot -nic none >"$out/serial" 2>&1 || { tail -45 "$out/serial"; exit 1; }
        grep -E 'PKS_|kvm_intel:|WARNING: CPU|BUG:' "$out/serial" || :
        grep -q '^PKS_NESTED_GATE_PASS' "$out/serial" || { tail -45 "$out/serial"; exit 1; }
        exit 0
        ;;
esac
as --64 "$src/model.S" -o "$out/model.o"
ld -m elf_x86_64 -Ttext=0x100000 -nostdlib "$out/model.o" -o "$out/long.elf"
objcopy -O elf32-i386 "$out/long.elf" "$out/model.elf"
rc=0
timeout 15 "${vm[@]}" -m 32M -smp 1 -kernel "$out/model.elf" -no-reboot -display none \
    -monitor none -serial none -nic none -debugcon stdio \
    -device isa-debug-exit,iobase=0xf4,iosize=4 >"$out/status" 2>&1 || rc=$?
cat "$out/status"
[[ $rc == 33 ]] && grep -qx KVM_PKS_MODEL_PASS "$out/status"
