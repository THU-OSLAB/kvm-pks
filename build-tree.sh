#!/bin/bash
set -euo pipefail
tree=$1
out=$2
KDIR=${KDIR:-/lib/modules/$(uname -r)/build}
mkdir -p "$out"
tmp=$(mktemp -d /tmp/kvm-pks-kbuild.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{virt,arch/x86}
cp -a "$tree/virt/kvm" "$tmp/virt/"
cp -a "$tree/arch/x86/kvm" "$tmp/arch/x86/"
src=$tmp/arch/x86/kvm
ln -s ../../../virt/kvm "$src/core"
{
    echo 'KVM := core'
    echo 'ccflags-y += -I$(src) -I$(src)/core'
    echo 'asflags-y += -I$(src)'
    sed -e '/obj-.*KVM_AMD/d' -e '/^# Fail the build/,$d' -e 's#$(srctree)/virt/kvm/Makefile.kvm#$(src)/core/Makefile.kvm#' "$src/Makefile"
} >"$src/Kbuild"
make -C "$KDIR" -j16 M="$src" CC=x86_64-linux-gnu-gcc-13 modules
cp "$src"/{kvm.ko,kvm-intel.ko,Module.symvers} "$out/"
