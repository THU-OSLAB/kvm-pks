#!/usr/bin/env bash
# Build only. This does not install, replace or load system modules.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?supply output directory}
mkdir -p "$out"
out=$(realpath "$out")
export KDIR=${KDIR:-/lib/modules/$(uname -r)/build}
release=$(cat "$KDIR/include/config/kernel.release")
case $release in
    7.0.0-44-generic)
        sums=SHA256SUMS
        patchfile=kvm-pks.patch
        base=${UBUNTU_MIRROR:-https://archive.ubuntu.com/ubuntu}/pool/main/l/linux-hwe-7.0
        cache=${UBUNTU_SOURCE_CACHE:-}
        ;;
    6.6.144-0606144-generic)
        sums=SHA256SUMS-6.6
        patchfile=kvm-pks-6.6.patch
        base=${KERNEL_MIRROR:-https://cdn.kernel.org/pub/linux/kernel/v6.x}
        cache=${KERNEL_SOURCE_CACHE:-}
        ;;
    *) echo "Unsupported build headers: $release" >&2; exit 1 ;;
esac
[[ -z $cache ]] || cache=$(realpath "$cache")
tmp=$(mktemp -d /tmp/kvm-source.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
while read -r hash file; do
    if [[ -n $cache ]]; then
        cp "$cache/$file" .
    else
        curl -fLSs --retry 2 "$base/$file" -o "$file"
    fi
done <"$here/$sums"
sha256sum -c "$here/$sums"
mkdir linux
if [[ $release == 7.0.0-44-generic ]]; then
    tar -xzf linux-hwe-7.0_7.0.0.orig.tar.gz --strip-components=1 -C linux
    gzip -dc linux-hwe-7.0_7.0.0-44.44~24.04.1.diff.gz | patch -d linux --silent --batch -p1
else
    tar -xJf linux-6.6.144.tar.xz --strip-components=1 -C linux \
        linux-6.6.144/arch/x86/kvm linux-6.6.144/virt/kvm
fi
patch -d linux -p1 --batch --fuzz=0 <"$here/$patchfile"
"$here/build-tree.sh" "$tmp/linux" "$out"
for module in kvm.ko kvm-intel.ko; do
    [[ $(modinfo -F vermagic "$out/$module") == "$release "* ]]
done
(cd "$out" && sha256sum kvm.ko kvm-intel.ko >modules.sha256)
