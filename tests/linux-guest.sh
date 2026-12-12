#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# The diagnostic module is only installed inside the disposable guest.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/kvm-pks-linux.XXXXXXXX)
trap 'rm -rf "$out"' EXIT
release=6.8.0-155-generic
qemu=${QEMU:-qemu-system-x86_64}
priv=()
if [[ ! -r /boot/vmlinuz-$release ]]; then priv=(sudo -n); fi
case ${1:-kvm} in
    tcg) cpu=(-machine q35,accel=tcg -cpu max);;
    kvm)
        if [[ ! -w /dev/kvm ]]; then priv=(sudo -n); fi
        cpu=(-machine q35,accel=kvm -cpu host,vmx=off,pks=on,enforce)
        ;;
    *) echo "usage: $0 {kvm|tcg}" >&2; exit 2;;
esac
r=$out/root
mkdir -p "$r"/{bin,dev,proc,sys}
case ${2:-} in
    --faults) touch "$r/negative";;
    "") ;;
    *) echo "expected --faults or no second argument" >&2; exit 2;;
esac
cp -r "$here/linux" "$out/mod"
make -s -C "/lib/modules/$release/build" M="$out/mod" CC=x86_64-linux-gnu-gcc-13 modules
cp "$out/mod/pks_guest.ko" "$r/"
cp /usr/bin/busybox "$r/bin/"
install -m 0755 "$here/linux/init" "$r/init"
(cd "$r"; find . -print0 | cpio --null -o -H newc 2>/dev/null | gzip -1) >"$out/initrd"
rc=0
timeout 100 "${priv[@]}" "$qemu" "${cpu[@]}" -smp 2 -m 1024M \
    -no-reboot -display none -monitor none -nic none -serial stdio \
    -kernel "/boot/vmlinuz-$release" -initrd "$out/initrd" \
    -append 'console=ttyS0 rdinit=/init panic=-1 pti=off ia32_emulation=0' >"$out/serial" 2>&1 || rc=$?
grep 'WARNING: CPU:' "$out/serial" >"$out/warnings" || :
if [[ -e $r/negative ]]; then
    # This stock kernel assumes supervisor page faults cannot be PK faults.
    grep -F 'arch/x86/mm/fault.c:1132 do_kern_addr_fault+' "$out/warnings" || :
    grep -vF 'arch/x86/mm/fault.c:1132 do_kern_addr_fault+' "$out/warnings" >"$out/other" || :
    echo 'Linux supervisor fault test requested. Any PFEC.PK warning above belongs to the guest.'
else
    cp "$out/warnings" "$out/other"
fi
if [[ $rc != 0 || -s $out/other ]] || ! grep -q '^LINUX_PKS_GUEST_PASS' "$out/serial" ||
   grep -Eq 'BUG:|Oops:|Kernel panic' "$out/serial" ||
   [[ $(grep -c 'pks_guest: cpu=' "$out/serial") != 2 ]]; then
    tail -230 "$out/serial"
    exit 1
fi
grep -E '^6\.8\.|pks_guest: cpu=|LINUX_PKS_GUEST_PASS' "$out/serial"
