#!/usr/bin/env bash
# Build only. This does not install, replace or load system modules.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?supply output directory}
mkdir -p "$out"
out=$(realpath "$out")
export KDIR=${KDIR:-/lib/modules/$(uname -r)/build}
release=$(cat "$KDIR/include/config/kernel.release")
[[ $release == 7.0.0-44-generic ]] || { echo "Unsupported build headers: $release" >&2; exit 1; }
tmp=$(mktemp -d /tmp/kvm-source.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mirror=${UBUNTU_MIRROR:-https://archive.ubuntu.com/ubuntu}
while read -r hash file; do
    if [[ -n ${UBUNTU_SOURCE_CACHE:-} ]]; then
        cp "$UBUNTU_SOURCE_CACHE/$file" .
    else
        curl -fLSs --retry 2 "$mirror/pool/main/l/linux-hwe-7.0/$file" -o "$file"
    fi
done <"$here/SHA256SUMS"
sha256sum -c "$here/SHA256SUMS"
mkdir linux
tar -xzf linux-hwe-7.0_7.0.0.orig.tar.gz --strip-components=1 -C linux
gzip -dc linux-hwe-7.0_7.0.0-44.44~24.04.1.diff.gz | patch -d linux --silent --batch -p1
patch -d linux -p1 --batch --fuzz=0 <"$here/kvm-pks.patch"
"$here/build-tree.sh" "$tmp/linux" "$out"
for module in kvm.ko kvm-intel.ko; do
    [[ $(modinfo -F vermagic "$out/$module") == "$release "* ]]
done
(cd "$out" && sha256sum kvm.ko kvm-intel.ko >modules.sha256)
