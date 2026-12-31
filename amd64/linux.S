// Linux shim for amd64/core.S: cell memory and console by system call.
// Not part of the measured image.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.

	.code64
	.text
	.globl	_start, RawGet, RawPut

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

	.bss
	.space	65536				# room for symbols
