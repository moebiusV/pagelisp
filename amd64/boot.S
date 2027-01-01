// Boot sector for amd64/core.S: BIOS to long mode, console on COM1.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.
//
// Linked at 0x7fe07c00, followed by core.o.  One page directory serves three
// places of the address space:
//	0x00000000 -> RAM 0	identity, this sector and the stack
//	0x7fe00000 -> RAM 0	the image, and NIL, just below the sign bit
//	0x80000000 -> RAM 0	cells, from 0x80100000: RAM above 1 MB

// Sectors loaded after this one: any number from 1 to about 900, which is
// where the stack begins.  The build refuses an image that does not fit.
// Override with --defsym SECTORS=n (make BOOT_SECTORS=n).
	.ifndef	SECTORS
	.set	SECTORS, 16			# two pages
	.endif

	.set	HIGH, 0x7fe00000
	.set	PML4, 0x1000
	.set	PDPT, 0x2000
	.set	PD, 0x3000

	.text
	.globl	_start, RawGet, RawPut, SECTORS

	.code16
_start:	cli
	cld
	xor	%ax,%ax
	mov	%ax,%ds
	mov	%ax,%es
	mov	%ax,%ss
	mov	$0x7c00,%sp
	// One sector a call: a read may cross neither a track nor a 64 KB
	// boundary.  The BIOS says how many sectors a track and heads the
	// drive has; if it will not, take a 1.44 MB floppy's.
	push	%dx				# dl is the boot drive
	mov	$8,%ah
	int	$0x13				# cl sectors, dh last head
	jnc	3f
	mov	$18,%cl
	mov	$1,%dh
3:	and	$0x3f,%cx
	mov	%cx,%bp				# sectors a track
	shr	$8,%dx
	mov	%dx,%di				# the last head
	pop	%dx
	xor	%dh,%dh				# head 0
	mov	$SECTORS,%si
	mov	$0x0002,%cx			# cylinder 0, sector 2
	xor	%bx,%bx
	mov	$0x7e0,%ax			# to es:0, from 0x7e00 up
1:	mov	%ax,%es
	mov	$0x0201,%ax
	int	$0x13
	inc	%cl
	mov	%bp,%ax
	cmp	%al,%cl
	jbe	2f
	mov	$1,%cl				# the next head
	inc	%dh
	mov	%di,%ax
	cmp	%al,%dh
	jbe	2f
	xor	%dh,%dh				# the next cylinder
	inc	%ch
2:	mov	%es,%ax
	add	$0x20,%ax
	dec	%si
	jnz	1b
	push	%ds				# es back to 0
	pop	%es
	in	$0x92,%al			# A20
	or	$2,%al
	out	%al,$0x92
	mov	$PML4,%di
	xor	%eax,%eax
	mov	$0x1800,%cx
	rep	stosw
	movw	$PDPT+3,PML4
	mov	$PD+3,%ax
	mov	%ax,PDPT
	mov	%ax,PDPT+8
	mov	%ax,PDPT+16
	mov	$0x83,%al
	mov	%al,PD				# 2 MB page at 0
	mov	%al,PD+511*8
	movl	$0x200083,PD+8			# and the next
	xor	%eax,%eax
	mov	$0x20,%al			# PAE
	mov	%eax,%cr4
	mov	$PML4,%ax
	mov	%eax,%cr3
	mov	$0xc0000080,%ecx		# EFER
	rdmsr
	or	$1,%ah				# long mode enable
	wrmsr
	mov	$0x80000001,%eax		# paging and protection at once
	mov	%eax,%cr0
	lgdtl	Gdt-HIGH
	ljmpl	$8,$High			# into the high alias

// The first descriptor is never used: it holds the table's own pointer.
Gdt:	.word	2*8-1
	.long	Gdt-HIGH
	.word	0
	.quad	0x00209a0000000000		# 64-bit code

	.code64
High:	mov	$0x80000,%esp
	mov	$kEnd,%edi			# room for symbols, zeroed
	mov	$0x8000,%ecx
	xor	%eax,%eax
	rep	stosb
	mov	$0x80100000,%ecx		# first cell
	jmp	Lisp

RawGet:	push	%rdx
	mov	$0x3fd,%dx
1:	in	%dx,%al
	test	$1,%al				# byte waiting
	jz	1b
	mov	$0xf8,%dl
	in	%dx,%al
	pop	%rdx
	ret

RawPut:	push	%rdx
	push	%rax
	mov	$0x3fd,%dx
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
