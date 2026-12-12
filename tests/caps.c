/* Verify KVM's public CPU and MSR interfaces without executing guest code. */
#include <cpuid.h>
#include <fcntl.h>
#include <linux/kvm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <unistd.h>

enum { PKRS = 0x6e1, NR = 512 };

static int checked(int value, const char *name)
{
	if (value < 0) {
		perror(name);
		exit(1);
	}
	return value;
}

int main(int argc, char **argv)
{
	struct kvm_cpuid2 *cpu = calloc(1, sizeof(*cpu) + NR * sizeof(cpu->entries[0]));
	struct kvm_msr_list *list = calloc(1, sizeof(*list) + NR * sizeof(list->indices[0]));
	struct kvm_msrs *msr = calloc(1, sizeof(*msr) + sizeof(msr->entries[0]));
	struct kvm_sregs regs;
	unsigned int a, b, c, d;
	int cpu_pks = 0, listed = 0;
	int dev, vm, vcpu, expected;

	if (!cpu || !list || !msr || argc != 2)
		return 1;
	__cpuid_count(7, 0, a, b, c, d);
	expected = atoi(argv[1]);
	dev = checked(open("/dev/kvm", O_RDWR), "open kvm");
	cpu->nent = list->nmsrs = NR;
	checked(ioctl(dev, KVM_GET_SUPPORTED_CPUID, cpu), "CPUID");
	checked(ioctl(dev, KVM_GET_MSR_INDEX_LIST, list), "MSR list");
	for (unsigned i = 0; i < cpu->nent; i++)
		if (cpu->entries[i].function == 7 && cpu->entries[i].index == 0)
			cpu_pks = cpu->entries[i].ecx >> 31;
	for (unsigned i = 0; i < list->nmsrs; i++)
		listed |= list->indices[i] == PKRS;
	printf("PKS_CAP hardware=%u supported=%u msr=%u expected=%d\n",
	       c >> 31, cpu_pks, listed, expected);
	if (cpu_pks != expected || listed != expected)
		return 1;
	vm = checked(ioctl(dev, KVM_CREATE_VM, 0), "VM");
	vcpu = checked(ioctl(vm, KVM_CREATE_VCPU, 0), "vCPU");
	checked(ioctl(vcpu, KVM_SET_CPUID2, cpu), "set CPUID");
	checked(ioctl(vcpu, KVM_GET_SREGS, &regs), "sregs");
	regs.cr4 |= 1ULL << 24;
	if ((ioctl(vcpu, KVM_SET_SREGS, &regs) == 0) != expected)
		return 1;
	msr->nmsrs = 1;
	msr->entries[0].index = PKRS;
	if (ioctl(vcpu, KVM_GET_MSRS, msr) != expected || msr->entries[0].data)
		return 1;
	if (expected) {
		msr->entries[0].data = 0x21;
		if (ioctl(vcpu, KVM_SET_MSRS, msr) != 1)
			return 1;
		msr->entries[0].data = 1ULL << 32;
		if (ioctl(vcpu, KVM_SET_MSRS, msr) != 0 ||
		    ioctl(vcpu, KVM_GET_MSRS, msr) != 1 || msr->entries[0].data != 0x21)
			return 1;
	}
	puts("PKS_CAP_PASS");
	return 0;
}
