// SPDX-License-Identifier: GPL-2.0-only
/* Exercise supervisor keys inside a disposable x86 Linux guest. */
#define pr_fmt(fmt) "pks_guest: " fmt

#include <linux/mm.h>
#include <linux/module.h>
#include <linux/smp.h>
#include <linux/uaccess.h>
#include <linux/vmalloc.h>
#include <asm/msr.h>
#include <asm/processor.h>
#include <asm/tlbflush.h>

#define PKS_ENABLE BIT(24)
#define PKRS_MSR 0x6e1
#define KEY_SHIFT 59
#define PAIRS 2048

/* Stock Linux 6.8 warns about any supervisor #PF with PFEC.PK.
 * Only request these faults explicitly in the disposable test VM.
 */
static bool faults;
module_param(faults, bool, 0444);

struct sample {
	u64 before, restricted, after, ticks;
	unsigned long cr4_before, cr4_during, cr4_after;
	unsigned int checks;
};

static DEFINE_PER_CPU(struct sample, results);

static noinline bool read_word(u32 *address, u32 *value)
{
	__get_kernel_nofault(value, address, u32, fault);
	return true;
fault:
	return false;
}

static noinline bool write_word(u32 *address, u32 value)
{
	__put_kernel_nofault(address, &value, u32, fault);
	return true;
fault:
	return false;
}

static void exercise(void *data)
{
	struct sample *s = this_cpu_ptr(&results);
	unsigned int cpu = smp_processor_id();
	u32 **pages = data;
	u32 *deny = pages[0] + cpu;
	u32 *rw = pages[1] + cpu;
	u32 *ro = pages[2] + cpu;
	u32 a, b, c, d, value;
	u64 t, saved;
	int i;

	/* Leave Linux's key zero alone. K1 denies data, K2 allows both,
	 * K3 denies writes. An unused key distinguishes the two vCPUs.
	 */
	s->restricted = BIT(2) | BIT(7) | BIT(8 + 2 * cpu);
	s->cr4_before = __read_cr4();
	cpuid_count(7, 0, &a, &b, &c, &d);
	if (!(c & BIT(31)) || !(read_cr0() & X86_CR0_WP) ||
	    (s->cr4_before & PKS_ENABLE) || rdmsrl_safe(PKRS_MSR, &s->before))
		return;

	WRITE_ONCE(*deny, 11);
	WRITE_ONCE(*rw, 22);
	WRITE_ONCE(*ro, 33);
	if (wrmsrl_safe(PKRS_MSR, s->restricted))
		return;
	cr4_set_bits_irqsoff(PKS_ENABLE);
	s->cr4_during = __read_cr4();
	if (!(s->cr4_during & PKS_ENABLE))
		goto restore;

	/* CPUID causes a VM exit on VMX, independently of the MSR bitmap. */
	for (i = 0; i < 64; i++) {
		cpuid_count(0, 0, &a, &b, &c, &d);
		rdmsrl(PKRS_MSR, saved);
		if (saved != s->restricted)
			goto restore;
	}
	s->checks |= BIT(0);
	if (faults && !read_word(deny, &value) && !write_word(deny, 44))
		s->checks |= BIT(1);
	if (write_word(rw, 55) && read_word(rw, &value) && value == 55)
		s->checks |= BIT(2);
	if (read_word(ro, &value) && value == 33 && (!faults || !write_word(ro, 66)))
		s->checks |= BIT(3);

	t = rdtsc_ordered();
	for (i = 0; i < PAIRS; i++) {
		wrmsrl(PKRS_MSR, s->before);
		wrmsrl(PKRS_MSR, s->restricted);
	}
	s->ticks = rdtsc_ordered() - t;
restore:
	cr4_clear_bits_irqsoff(PKS_ENABLE);
	wrmsrl(PKRS_MSR, s->before);
	rdmsrl(PKRS_MSR, s->after);
	s->cr4_after = __read_cr4();
	if (s->cr4_before == s->cr4_after && s->after == s->before &&
	    READ_ONCE(*deny) == 11 && READ_ONCE(*ro) == 33 && READ_ONCE(*rw) == 55)
		s->checks |= BIT(4);
}

static int __init pks_guest_init(void)
{
	struct page *backing[3] = {};
	u32 *pages[3] = {};
	unsigned int cpu, i;
	int ret = -ENOMEM;

	if (!boot_cpu_has(X86_FEATURE_HYPERVISOR) ||
	    num_online_cpus() != 2 || !cpu_online(0) || !cpu_online(1))
		return -ENODEV;

	for (i = 0; i < ARRAY_SIZE(pages); i++) {
		unsigned long key = (unsigned long)(i + 1) << KEY_SHIFT;
		unsigned int level;
		pte_t *pte;

		backing[i] = alloc_page(GFP_KERNEL | __GFP_ZERO);
		if (!backing[i])
			goto out;
		pages[i] = vmap(&backing[i], 1, VM_MAP,
				__pgprot(pgprot_val(PAGE_KERNEL) | key));
		if (!pages[i])
			goto out;
		pte = lookup_address((unsigned long)pages[i], &level);
		if (!pte || level != PG_LEVEL_4K || !pte_present(*pte) || !pte_write(*pte) ||
		    (pte_val(*pte) & _PAGE_USER) || ((pte_val(*pte) >> KEY_SHIFT) & 15) != i + 1) {
			pr_err("unexpected page attributes for key %u\n", i + 1);
			ret = -EINVAL;
			goto out;
		}
	}
	on_each_cpu(exercise, pages, 1);
	ret = 0;
	for_each_online_cpu(cpu) {
		struct sample *s = per_cpu_ptr(&results, cpu);

		pr_info("cpu=%u cr4=%#lx/%#lx/%#lx pkrs=%#llx/%#llx/%#llx checks=%#x pairs=%d tsc_ticks=%llu\n",
			cpu, s->cr4_before, s->cr4_during, s->cr4_after,
			s->before, s->restricted, s->after, s->checks, PAIRS, s->ticks);
		if (s->checks != (faults ? 31 : 29))
			ret = -EIO;
	}
out:
	for (i = 0; i < ARRAY_SIZE(pages); i++) {
		if (pages[i])
			vunmap(pages[i]);
		if (backing[i])
			__free_page(backing[i]);
	}
	return ret;
}

module_init(pks_guest_init);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Laboratory test of PKS in a two-vCPU Linux VM");
