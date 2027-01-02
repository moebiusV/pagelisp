// Boot sector for amd64/core.S: BIOS to long mode, console on COM1.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.
//
// Linked at 0x7fe07c00, followed by core.o.  One page directory serves three
// places of the address space:
//	0x00000000 -> RAM 0	identity, this sector and the stack
//	0x7fe00000 -> RAM 0	the image, and NIL, just below the sign bit
//	0x80000000 -> RAM 0	cells, from 0x80100000: RAM above 1 MB
//
// The sector also boots from a USB stick: it starts by jumping over the room
// a disk's parameter block would take, which some BIOSes write into, and it
// ends with a partition table, which some want to see.

// Sectors loaded after this one: any number from 1 to about 900, which is
// where the stack begins.  The build refuses an image that does not fit.
// Override with --defsym SECTORS=n (make BOOT_SECTORS=n).
	.ifndef	SECTORS
	.set	SECTORS, 96			# three pages, library, KERNAL
	.endif

	.set	HIGH, 0x7fe00000
	.set	PML4, 0x1000
	.set	PDPT, 0x2000
	.set	PD, 0x3000

	.text
	.globl	_start, RawGet, RawPut, SECTORS, HEADER
	.set	HEADER, 0x5a - 3		# zeros: not code

	.code16
_start:	jmp	Boot
	nop
	.org	0x5a				# past a FAT32 parameter block
Boot:	cli
	cld
	xor	%ax,%ax
	mov	%ax,%ds
	mov	%ax,%ss
	mov	$0x7c00,%sp
	// One sector a call: a read may cross neither a track nor a 64 KB
	// boundary.  Hard disks and USB sticks are read by sector number,
	// which needs no geometry: a small stick may have none to give.
	mov	$0x41,%ah			# dl is the boot drive
	mov	$0x55aa,%bx
	int	$0x13				# can it?
	jc	Chs
	cmp	$0xaa55,%bx
	jne	Chs
	shr	$1,%cl
	jnc	Chs
	mov	$SECTORS,%cx
	mov	$Packet-HIGH,%si
1:	mov	$0x42,%ah
	int	$0x13
	jc	Chs
	addw	$0x20,6(%si)			# 512 bytes further up
	incw	8(%si)				# the next sector
	loop	1b
	jmp	Loaded
	// A floppy is read by track.  The BIOS says how many sectors a track
	// and heads it has; if it will not, take a 1.44 MB floppy's.
Chs:	push	%dx
	mov	$8,%ah
	int	$0x13				# cl sectors, dh last head
	jc	4f
	and	$0x3f,%cx
	jnz	3f
4:	mov	$18,%cl
	mov	$1,%dh
3:	mov	%cx,%bp				# sectors a track
	mov	%dx,%di				# last head in high byte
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
	cmp	%ah,%dh
	jbe	2f
	xor	%dh,%dh				# the next cylinder
	inc	%ch
2:	mov	%es,%ax
	add	$0x20,%ax
	dec	%si
	jnz	1b
Loaded:	push	%ds				# es = 0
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
	mov	%al,PD+8			# and the next
	mov	$0x20,%ax			# PAE (upper eax is 0)
	mov	%al,PD+10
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

// What to read: one sector, to 0x7e0:0, from sector 1.
Packet:	.byte	16, 0
	.word	1, 0, 0x7e0
	.quad	1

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
// Partition table.  One active entry, the third, which starts at this sector
// and holds the image.
	.org	446
	.fill	32, 1, 0
	.byte	0x80, 0, 1, 0			# active; cylinder 0, sector 1
	.byte	0x7f, 0xfe, 0xff, 0xff		# type; last sector
	.long	0, SECTORS + 1			# first sector, sectors
	.fill	16, 1, 0
	.word	0xaa55
