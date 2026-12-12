/* Standalone x86 CPU semantics test. K0 = host, K1 = guest and transition
 * stack, K2 = shared read-only. All leaf mappings are supervisor and RW,
 * so data faults in the test must be caused by the protection key.
 */
.set PKRS, 0x6e1
.set GUEST_RIGHTS, 0x21       /* AD0, WD2 */
.set R2_CS, 0x1a
.set R2_DS, 0x22
.text
.code32
.balign 4
.long 0x1badb002, 0, -0x1badb002
.global _start
_start:
	cli
	cld
	movl $7, %eax
	xorl %ecx, %ecx
	cpuid
	testl %ecx, %ecx
	jns no_pks
	movl $pml4, %edi
	movl $pdpt+3, (%edi)
	movl $pd+3, pdpt
	movl $pt+3, pd
	movl $pt, %edi
	xorl %eax, %eax
map:
	movl %eax, %edx
	orl $3, %edx
	movl %edx, (%edi)
	xorl %edx, %edx
	cmpl $guest_begin, %eax
	jb mapped
	movl $0x08000000, %edx
	cmpl $shared_begin, %eax
	jb mapped
	movl $0x10000000, %edx
	cmpl $shared_end, %eax
	jb mapped
	xorl %edx, %edx
mapped:
	movl %edx, 4(%edi)
	addl $8, %edi
	addl $4096, %eax
	cmpl $0x200000, %eax
	jb map
	lgdt gdtr
	movl %cr4, %eax
	orl $(1 << 5), %eax        /* PAE */
	movl %eax, %cr4
	movl $pml4, %eax
	movl %eax, %cr3
	movl $0xc0000080, %ecx
	rdmsr
	orl $(1 << 8), %eax        /* LME */
	wrmsr
	movl %cr0, %eax
	orl $0x80010000, %eax      /* paging and write protection */
	movl %eax, %cr0
	ljmp $8, $long_mode
no_pks:
	movb $'N', %al
	outb %al, $0xe9
	movb $1, %al
	outb %al, $0xf4
	hlt

.code64
long_mode:
	movl $16, %eax
	movw %ax, %ss
	movw %ax, %ds
	movw %ax, %es
	movq $entry_top, %rsp
	movq %rsp, tss+4
	movl $tss, %eax
	movw %ax, tss_desc+2
	shrl $16, %eax
	movb %al, tss_desc+4
	movb %ah, tss_desc+7
	movl $40, %eax
	ltr %ax
	movl $gp, %eax
	movl $idt+13*16, %edi
	call gate
	movl $pf, %eax
	movl $idt+14*16, %edi
	call gate
	movl $finish, %eax
	movl $idt+128*16, %edi
	call gate
	lidt idtr
	movq %cr4, %rax
	orq $(1 << 24), %rax      /* PKS */
	movq %rax, %cr4
	movl $PKRS, %ecx
	movl $GUEST_RIGHTS, %eax
	xorl %edx, %edx
	wrmsr
	xorl %r10d, %r10d
	pushq $R2_DS
	pushq $guest_top
	pushq $2
	pushq $R2_CS
	pushq $guest_begin
	iretq
gate:
	movw %ax, (%rdi)
	movw $8, 2(%rdi)
	movw $0xce00, 4(%rdi)
	shrl $16, %eax
	movw %ax, 6(%rdi)
	ret

/* The entry stack is writable before the first handler instruction.
 * Gate entry leaves PKRS unchanged until the host explicitly updates it.
 */
pf:
	movq %cr2, %rax
	cmpq %rdi, %rax
	jne fail
	jmp expected
gp:
	cmpq $3, %r10
	jne fail
expected:
	cmpq %r9, (%rsp)
	jne fail
	cmpq %r8, 8(%rsp)
	jne fail
	cmpq $R2_CS, 16(%rsp)
	jne fail
	movl $PKRS, %ecx
	rdmsr
	cmpl $GUEST_RIGHTS, %eax
	jne fail
	incq %r10
	addq $8, %rsp
	movq %rsi, (%rsp)
	iretq
finish:
	cmpq $4, %r10
	jne fail
	movl $PKRS, %ecx
	rdmsr
	cmpl $GUEST_RIGHTS, %eax
	jne fail
	xorl %eax, %eax
	xorl %edx, %edx
	wrmsr
	cmpl $123, host_data
	jne fail
	cmpl $456, shared_data
	jne fail
	cmpl $789, guest_data
	jne fail
	movq $success, %rsi
	movl $16, %edi
	jmp report
fail:
	movl $PKRS, %ecx
	xorl %edx, %edx
	xorl %eax, %eax
	wrmsr
	movq $failure, %rsi
	movl $1, %edi
report:
	lodsb
	testb %al, %al
	jz done
	outb %al, $0xe9
	jmp report
done:
	movl %edi, %eax
	outl %eax, $0xf4
	hlt
success: .asciz "PKS CPL2 K0=data-denied,fetch-ok K1=rw K2=ro WRMSR=#GP PKRS=unchanged-on-entry\nKVM_PKS_MODEL_PASS\n"
failure: .asciz "KVM_PKS_MODEL_FAIL\n"
host_data: .long 123
host_text:
	movl $42, %eax
	ret

.balign 4096
guest_begin:
	/* CPUID exits to KVM on VMX. K0 data must remain inaccessible and
	 * K2 read-only on return, even if the vCPU moved to a new host CPU. */
	movl $64, %ebp
crossings:
	xorl %eax, %eax
	cpuid
	decl %ebp
	jnz crossings
	call host_text
	cmpl $42, %eax
	jne unexpected
	movl $789, guest_data
	cmpl $789, guest_data
	jne unexpected
	cmpl $456, shared_data
	jne unexpected

	movq $host_data, %rdi
	movq $deny_read, %r8
	movq $0x21, %r9            /* P + PK */
	movq $after_read, %rsi
deny_read:
	movl (%rdi), %eax
	jmp unexpected
after_read:
	movq $deny_write, %r8
	movq $0x23, %r9            /* P + W + PK */
	movq $after_write, %rsi
deny_write:
	movl $0, (%rdi)
	jmp unexpected
after_write:
	movq $shared_data, %rdi
	movq $deny_shared, %r8
	movq $after_shared, %rsi
deny_shared:
	movl $0, (%rdi)
	jmp unexpected
after_shared:
	movq $deny_msr, %r8
	xorl %r9d, %r9d
	movq $ok, %rsi
	movl $PKRS, %ecx
	xorl %eax, %eax
	xorl %edx, %edx
deny_msr:
	wrmsr
unexpected:
	xorl %r10d, %r10d
ok:
	int $0x80
	ud2
guest_data: .long 0
.balign 4096
	.space 4096
guest_top:
	.space 4096
entry_top:
shared_begin:
shared_data: .long 456
.balign 8
gdt:
	.quad 0, 0x00af9b000000ffff, 0x00cf93000000ffff
	.quad 0x00afdb000000ffff, 0x00cfd3000000ffff
tss_desc:
	.quad 0x0000890000000067, 0
gdtr:
	.word gdtr-gdt-1
	.quad gdt
idtr:
	.word 129*16-1
	.quad idt
tss: .space 104
.balign 16
idt: .space 129*16
.balign 4096
shared_end:
.bss
.balign 4096
pml4: .space 4096
pdpt: .space 4096
pd:   .space 4096
pt:   .space 4096
