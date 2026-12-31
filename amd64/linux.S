// Linux shim for amd64/core.S: cell memory and console by system call.
// Not part of the measured image.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.

	.code64
	.text
	.globl	_start, RawGet, RawPut

// The file is its own ELF header: a flat binary loaded whole at its base
// address.  The program header starts at byte 48, inside the ELF header,
// where only fields that Linux does not read can hold other values.
// See Brian Raiter, "A Whirlwind Tutorial on Creating Really Teensy ELF
// Executables for Linux".
ehdr:	.byte	0x7f
	.ascii	"ELF"
	.byte	2,1,1,0				# 64-bit, little-endian
	.quad	0
	.word	2				# e_type: executable
	.word	62				# e_machine: x86-64
	.long	1				# e_version
	.quad	_start				# e_entry
	.quad	phdr - ehdr			# e_phoff
	.quad	0				# e_shoff: no sections
phdr:	.long	1				# e_flags / p_type: load
	.word	7				# e_ehsize / p_flags: rwx
	.word	56				# e_phentsize / p_flags
	.word	1				# e_phnum / p_offset: byte 1
	.word	0,0,0				# e_sh*  / p_offset
	.quad	ehdr + 1			# p_vaddr
	.quad	0				# p_paddr
	.quad	kEnd - ehdr - 1			# p_filesz
	.quad	kEnd - ehdr + 65536		# p_memsz: room for symbols
	.quad	0				# p_align

_start:	mov	$9,%eax				# mmap
	mov	$0x80100000,%edi		# cells: sign bit set
	mov	$1<<26,%esi
	mov	$3,%edx				# read, write
	mov	$0x32,%r10d			# private, fixed, anonymous
	mov	$-1,%r8
	xor	%r9d,%r9d
	syscall
	cmp	%rdi,%rax
	jne	Fail
	mov	%eax,%ecx
	jmp	Lisp

Fail:	mov	$1,%edi
	jmp	Exit

RawGet:	push	%rax			# its low byte is the buffer
	xor	%eax,%eax			# read
	call	Io
	cmp	$1,%rax
	jne	1f				# end of input
	pop	%rax
	ret
1:	xor	%edi,%edi
Exit:	mov	$60,%eax
	syscall

RawPut:	push	%rax
	mov	$1,%eax				# write
	call	Io
	pop	%rax
	ret

// read or write the byte at the top of the caller's stack.
Io:	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	push	%r11
	mov	%eax,%edi			# 0 input, 1 output
	lea	48(%rsp),%rsi
	mov	$1,%edx
	syscall
	pop	%r11
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rcx
	ret
