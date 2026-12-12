# kvm-pks

Experimental Intel VMX support for Protection Keys for Supervisor-mode pages (PKS). This repository builds a matching pair of KVM modules from the Ubuntu kernel source and includes standalone x86 tests. It has no dependency on a particular guest runtime.

## Scope

The build selects the patch from the exact x86-64 header release. Other releases require a port and separate validation.

| KVM host kernel | Pinned source | Tested hardware |
|---|---|---|
| `7.0.0-44-generic` | Ubuntu linux-hwe-7.0 7.0.0-44.44~24.04.1 | Xeon 6710E, QEMU 8.2.2 |
| `6.6.144-0606144-generic` | Linux stable 6.6.144, Ubuntu mainline headers | Xeon Gold 5418Y, QEMU 9.2.2 |

* The Intel module parameter `pks` defaults to off. The experimental configuration uses `pks=1 nested=0`, EPT, unrestricted guest mode, native VMCS and hardware support for both PKRS load controls.
* PKS appears in CPUID leaf 7, subleaf 0, ECX bit 31. KVM validates CR4.PKS and exposes IA32_PKRS (MSR 0x6e1) through the vCPU MSR API. Reserved high bits are rejected.
* VM entry loads the guest PKRS. VM exit saves the guest value and restores the host value sampled on the current CPU. The VMX MSR bitmap respects userspace filters. The software page walker accounts for supervisor data accesses.
* This prototype targets ordinary VMs. Nested virtualization, TDX, live migration, snapshot restore and mixed CPU pools are outside its validated scope.

## Build

Use a build host with the matching headers, GCC 13, binutils, make, kmod, curl, patch and the normal kernel module build dependencies.

```sh
./build.sh "$PWD/out"
(cd out && sha256sum -c modules.sha256)
```

The build checks the source archives, applies the selected patch and builds only `kvm.ko` and `kvm-intel.ko`. It uses a temporary source tree. `KDIR` defaults to the running kernel's build directory. The scripts leave installed modules and boot configuration untouched.

* For 7.0 the build uses `SHA256SUMS`, the Ubuntu distribution diff and `kvm-pks.patch`. Set `UBUNTU_MIRROR` or `UBUNTU_SOURCE_CACHE` for an alternate mirror or a directory containing the two pinned archives.
* For 6.6 it uses `SHA256SUMS-6.6` and `kvm-pks-6.6.patch`. Set `KERNEL_MIRROR` or `KERNEL_SOURCE_CACHE` to override the kernel.org v6.x archive directory or supply a cached tarball. The port also registers IA32_PKRS in the older VMX passthrough MSR list.

## Validation

The test runner uses QEMU, binutils and a static C toolchain. KVM modes require access to /dev/kvm. The nested test also uses a static BusyBox, cpio, gzip, zstd, the matching kernel image and its irqbypass module.

| Command | Expected environment and check |
| --- | --- |
| `./tests/run.sh tcg` | QEMU TCG with PKS. Executes the three-key multiboot payload without changing host modules. |
| `./tests/run.sh stock` | KVM without PKS. Checks that CPUID, the MSR index list and the vCPU interfaces agree. |
| `./tests/run.sh nested out` | Stock KVM with nested VMX. Loads the two modules inside a disposable Linux VM with PKS hidden, tests both parameter values and unloads them. |
| `./tests/run.sh kvm` | PKS-capable KVM. Checks the KVM ABI and runs the multiboot payload with `-cpu host,vmx=off,pks=on,enforce`. |

The multiboot test installs supervisor mappings with three keys, enables CR0.WP and CR4.PKS, enters CPL2 and executes 64 CPUID instructions. It checks read and write faults with the PK error bit, guest read/write, shared read-only data, instruction fetch from a data-disabled key, rejection of WRMSR at CPL2 and the PKRS value on exception entry. The entry stack is writable under the test policy. This CPU test does not establish isolation of a complete OS entry path.

For hardware validation use an idle, authorized test machine. Loading out-of-tree modules can taint the running kernel until reboot. Record the installed module versions and parameters first, ensure no KVM clients or other holders exist, and keep the distribution modules available for restoration. Never force an unload. On a test host where the installed KVM pair has been unloaded and the normal dependencies remain available, the temporary load sequence is

```sh
sudo insmod out/kvm.ko
sudo insmod out/kvm-intel.ko nested=0 pks=1
./tests/run.sh kvm
```

After all test VMs exit, unload the experimental pair and reload the distribution modules with the original settings. Verify their versions, parameters, host PKRS values and the restored KVM capability set. The test runner does not replace host modules.

Both listed platforms passed the nested negative test and the hardware KVM multiboot test. The TCG model was also tested with QEMU 8.2.2. The VMX register encodings and control definitions follow the Intel Software Developer's Manual, Volume 3, sections on protection keys, VM entry, VM exit and VMCS fields.

## Two-vCPU Linux guest

The Linux test uses a separate probe built for an unmodified Ubuntu `6.8.0-155-generic` guest. Install the guest image and its matching headers on the build host alongside the KVM host headers. A static BusyBox, GCC 13, cpio and gzip are also needed. The probe is packaged in a temporary initramfs and loaded inside the guest only. The runner does not change host modules.

```sh
./tests/linux-guest.sh tcg
./tests/linux-guest.sh kvm
./tests/linux-guest.sh kvm --faults
```

Use KVM mode with the experimental modules already active. The CPU model requires PKS. A missing feature stops the experiment instead of selecting emulation.

The probe leaves key zero available for normal Linux data. It verifies three distinct supervisor PTE keys on private test pages, sets CR4.PKS and runs one callback on each virtual CPU. The two callbacks use different PKRS values and check them after each of 64 CPUID instructions. The normal mode exercises permitted reads and writes. It also measures 2048 pairs of PKRS writes and verifies restoration of CR4, PKRS and page contents. Divide `tsc_ticks` by `pairs` to obtain TSC ticks per pair, including the loop. TSC ticks are not necessarily core cycles. Emulation timings are not hardware measurements.

The optional `--faults` mode additionally checks that key 1 denies reads and writes and key 3 denies writes. The probe uses Linux exception-table fixups. Stock Ubuntu 6.8 assumes that supervisor protection-key faults cannot occur and warns at `arch/x86/mm/fault.c:1132`. The runner reports that specific warning in this mode. Any other kernel warning, an oops, a missing result or a failed permission check fails the run. Use only a disposable guest for this experiment.

A successful run prints `checks=0x1d` on both CPUs in normal mode or `checks=0x1f` with the additional denial checks, followed by `LINUX_PKS_GUEST_PASS`. This probe runs at CPL0 in Linux. The multiboot test separately exercises CPL2. Neither test changes the guest kernel source.

## Hardware observations

On the Xeon Gold 5418Y with the 6.6 host modules, KVM reported PKS in CPUID and included IA32_PKRS in its MSR index list. The CPL2 multiboot payload passed. A separate Linux guest running Ubuntu 6.8.0-155-generic produced the following results.

| vCPU | CR4 before / during / after | PKRS before / during / after | Normal / denial checks | TSC ticks per write pair, normal run |
|---|---|---|---|---:|
| 0 | 0x771ef0 / 0x1771ef0 / 0x771ef0 | 0 / 0x184 / 0 | 0x1d / 0x1f | 373.1 |
| 1 | 0x771ef0 / 0x1771ef0 / 0x771ef0 | 0 / 0x484 / 0 | 0x1d / 0x1f | 374.1 |

The explicit denial run produced the guest warning described above. Host PKRS matched its pre-test value on all 24 logical CPUs. A separate run using perf stat on the QEMU process counted 1,720 KVM MSR trace events across guest boot and the test, and zero events filtered to `ecx == 0x6e1`. These observations support native PKRS access on this configuration. They do not estimate application-level latency.

## License

GPL-2.0-only. The patch modifies Linux KVM. The Ubuntu source archives are downloaded during the build and are not vendored.
