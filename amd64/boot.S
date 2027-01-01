// Boot sector for amd64/core.S: BIOS to long mode, console on COM1.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.
//
// Linked at 0x7fe07c00, followed by core.o.  One page directory serves three
// places of the address space:
//	0x00000000 -> RAM 0	identity, this sector and the stack
//	0x7fe00000 -> RAM 0	the image, and NIL, just below the sign bit
//	0x80000000 -> RAM 0	cells, from 0x80100000: RAM above 1 MB

	.set	HIGH, 0x7fe00000
	.set	PML4, 0x1000
	.set	PDPT, 0x2000
	.set	PD, 0x3000

	.text
	.globl	_start, RawGet, RawPut

	.code16
_start:	cli
	cld
	xor	%ax,%ax
	mov	%ax,%ds
	mov	%ax,%es
	mov	%ax,%ss
	mov	$0x7c00,%sp
	mov	$0x0210,%ax			# read 16 sectors: two pages
	mov	$0x0002,%cx			# cylinder 0, sector 2
	xor	%dh,%dh				# head 0; dl is the boot drive
	mov	$0x7e00,%bx
	int	$0x13
	in	$0x92,%al			# A20
	or	$2,%al
	out	%al,$0x92
	mov	$PML4,%di
	xor	%ax,%ax
	mov	$0x1800,%cx
	rep	stosw
	movw	$PDPT+3,PML4
	movw	$PD+3,PDPT
	movw	$PD+3,PDPT+8
	movw	$PD+3,PDPT+16
	movb	$0x83,PD			# 2 MB page at 0
	movb	$0x83,PD+511*8
	movl	$0x200083,PD+8			# and the next
	mov	$0x20,%eax			# PAE
	mov	%eax,%cr4
	mov	$PML4,%eax
	mov	%eax,%cr3
	mov	$0xc0000080,%ecx		# EFER
	rdmsr
	or	$1,%ah				# long mode enable
	wrmsr
	mov	$0x80000001,%eax		# paging and protection at once
	mov	%eax,%cr0
	lgdtl	Gdtr-HIGH
	ljmp	$8,$(Long-HIGH)

Gdt:	.quad	0
	.quad	0x00209a0000000000		# 64-bit code
Gdtr:	.word	Gdtr-Gdt-1
	.long	Gdt-HIGH

	.code64
Long:	mov	$0x80000,%esp
	mov	$High,%eax
	jmp	*%rax
High:	mov	$kEnd,%edi			# room for symbols, zeroed
	mov	$0x8000,%ecx
	xor	%eax,%eax
	rep	stosb
	mov	$0x80100000,%ecx		# first cell
	jmp	Lisp

RawGet:	push	%rdx
	mov	$0x3fd,%edx
1:	in	%dx,%al
	test	$1,%al				# byte waiting
	jz	1b
	mov	$0xf8,%dl
	in	%dx,%al
	pop	%rdx
	ret

RawPut:	push	%rdx
	push	%rax
	mov	$0x3fd,%edx
1:	in	%dx,%al
	test	$0x20,%al			# transmitter empty
	jz	1b
	pop	%rax
	mov	$0xf8,%dl
	out	%al,%dx
	pop	%rdx
	ret

	.globl	BootEnd
BootEnd:
	.org	510
	.word	0xaa55
