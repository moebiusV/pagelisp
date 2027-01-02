// KERNAL: the console's side of line editing (versions 2 and 3): raw keys,
// arrow keys and drawing the line.  Not counted toward a page.
// Copyright (c) 2027 David Walther.  ISC licence, see ../COPYING.
//
// Assembled as it stands for the bare machine (a VT100 on COM1), and with
// LINUX defined for Linux.  Every routine keeps all registers but those it
// returns in.  RawGet and RawPut come from boot.S or linux.S.
//
//	LineBegin:  rsi = where the next line goes
//	LineKey:    al = the next key; arrows and friends as control bytes
//	LineShow:   show the line of edx bytes at rsi, the cursor before byte ebx
//	LineEnd:    the line is done: end it with al and a NUL, keep it

	.code64
	.text
	.globl	LineBegin, LineKey, LineShow, LineEnd, HIST

// The console's memory, 64 KiB above the image, its address below 2 GiB so
// that 32 bits reach it: on the bare machine the RAM just above the stack.
	.ifdef	LINUX
	.set	REGION, 0x7ff80000
	.else
	.set	REGION, 0x7fe80000
	.endif
	.set	kNext, REGION			# where the next line goes
	.set	kLength, REGION+4		# of the line shown
	.set	kCursor, REGION+8		# in bytes
	.set	kWidth, REGION+12		# of the screen, in columns
	.set	kTty, REGION+16			# 1: a terminal, made raw
	.set	kSaved, REGION+32		# its settings
	.set	kRaw, REGION+96			# and raw ones
	.set	SHADOW, REGION+0x1000		# what is on the screen
	.set	HIST, REGION+0x5000		# the lines typed, NUL ended
	.set	HIST_END, REGION+0x7000		# no line starts past this

Begun:	.byte	0

	.ifdef	LINUX
// ioctl(0, esi, rdx): eax, negative if it failed.
Ioctl:	push	%rdi
	push	%rcx
	push	%r11
	mov	$16,%eax
	xor	%edi,%edi
	syscall
	pop	%r11
	pop	%rcx
	pop	%rdi
	ret

// Raw mode, if this is a terminal, and its width.
Raw:	mov	$0x5401,%esi			# TCGETS
	mov	$kSaved,%edx
	call	Ioctl
	movb	$0,kTty
	test	%eax,%eax
	js	1f
	movb	$1,kTty
	mov	$kSaved,%esi
	mov	$kRaw,%edi
	mov	$36,%ecx
	rep	movsb
	andl	$~0xb,kRaw+12			# ISIG ICANON ECHO
	movw	$0x0100,kRaw+22			# VTIME 0, VMIN 1
	mov	$0x5403,%esi			# TCSETSW: keeps typed ahead
	mov	$kRaw,%edx
	call	Ioctl
	mov	$0x5413,%esi			# TIOCGWINSZ
	mov	$kRaw,%edx
	call	Ioctl
	test	%eax,%eax
	js	1f
	movzwl	kRaw+2,%eax
	test	%eax,%eax
	jz	1f
	mov	%eax,kWidth
1:	ret

Cooked:	cmpb	$1,kTty
	jne	1f
	push	%rax
	push	%rdx
	push	%rsi
	mov	$0x5403,%esi
	mov	$kSaved,%edx
	call	Ioctl
	pop	%rsi
	pop	%rdx
	pop	%rax
1:	ret

Bye:	call	Cooked
	mov	$60,%eax
	xor	%edi,%edi
	syscall
	.endif

LineBegin:
	push	%rax
	push	%rcx
	push	%rdx
	push	%rdi
	push	%r8
	push	%r9
	push	%r10
	push	%r11
	cmpb	$0,Begun(%rip)
	jnz	1f
	movb	$1,Begun(%rip)
	.ifdef	LINUX
	mov	$9,%eax				# mmap
	mov	$REGION,%edi
	mov	$0x10000,%esi
	mov	$3,%edx
	mov	$0x32,%r10d			# private, fixed, anonymous
	mov	$-1,%r8
	xor	%r9d,%r9d
	syscall
	.endif
	movl	$HIST,kNext
1:	movl	$80,kWidth
	movl	$0,kLength
	movl	$0,kCursor
	.ifdef	LINUX
	call	Raw
	.endif
	mov	kNext,%esi
	pop	%r11
	pop	%r10
	pop	%r9
	pop	%r8
	pop	%rdi
	pop	%rdx
	pop	%rcx
	pop	%rax
	ret

// A key: ESC [ and ESC O sequences become the control bytes of the editor.
LineKey:
	call	RawGet
	cmp	$27,%al
	je	Escape
	.ifdef	LINUX
	cmp	$3,%al				# ^C
	je	Bye
	cmp	$4,%al				# ^D on an empty line
	jne	1f
	cmpl	$0,kLength
	je	Bye
	.endif
1:	ret
Escape:	call	RawGet
	cmp	$'[',%al
	je	1f
	cmp	$'O',%al
	jne	LineKey				# not one we know
1:	push	%rdx
	xor	%edx,%edx			# the number before the end
2:	call	RawGet
	cmp	$'0',%al
	jb	3f
	cmp	$'9',%al
	ja	3f
	imul	$10,%edx,%edx
	add	%al,%dl
	sub	$'0',%dl
	jmp	2b
3:	cmp	$';',%al			# modifiers: skipped
	je	2b
	cmp	$'~',%al
	jne	4f
	mov	$1,%al				# 1~ 7~ home, 4~ 8~ end
	cmp	$1,%dl
	je	6f
	cmp	$7,%dl
	je	6f
	mov	$5,%al
	cmp	$4,%dl
	je	6f
	cmp	$8,%dl
	je	6f
	cmp	$3,%dl				# delete
	jne	7f
	mov	$4,%al
	cmpl	$0,kLength
	jne	6f
	jmp	7f
4:	push	%rsi
	mov	$Arrows,%esi
5:	cmpb	$0,(%rsi)
	je	8f
	cmp	%al,(%rsi)
	lea	2(%rsi),%rsi
	jne	5b
	mov	-1(%rsi),%al
	pop	%rsi
6:	pop	%rdx
	ret
8:	pop	%rsi
7:	pop	%rdx
	jmp	LineKey
Arrows:	.byte	'A',16, 'B',14, 'C',6, 'D',2, 'H',1, 'F',5, 0

// eax = columns of the ecx bytes at rsi: all but UTF-8 continuations.
Columns:push	%rcx
	push	%rsi
	xor	%eax,%eax
	jrcxz	3f
1:	testb	$0x80,(%rsi)
	jz	2f
	testb	$0x40,(%rsi)
	jz	4f
2:	inc	%eax
4:	inc	%rsi
	loop	1b
3:	pop	%rsi
	pop	%rcx
	ret

// eax, edx = row and column of the byte after the ecx bytes at rsi.
Place:	call	Columns
	xor	%edx,%edx
	divl	kWidth
	ret

Newline:mov	$'\r',%al
	call	RawPut
	mov	$'\n',%al
	jmp	RawPut

// ESC [ eax cl, unless eax is 0.
Move:	test	%eax,%eax
	jz	3f
	push	%rax
	mov	$27,%al
	call	RawPut
	mov	$'[',%al
	call	RawPut
	pop	%rax
	push	%rbx
	mov	$10,%ebx
	xor	%r8d,%r8d
1:	xor	%edx,%edx
	div	%ebx
	push	%rdx
	inc	%r8d
	test	%eax,%eax
	jnz	1b
2:	pop	%rax
	add	$'0',%al
	call	RawPut
	dec	%r8d
	jnz	2b
	mov	%cl,%al
	call	RawPut
	pop	%rbx
3:	ret

LineShow:
	push	%rax
	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	push	%r8
	push	%r9
	mov	%edx,%r9d			# the length
	mov	kLength,%ecx			# the screen's
	// Typing at the end: only the new byte, if the rest is as it was.
	mov	%r9d,%eax
	sub	%ecx,%eax
	cmp	$1,%eax
	ja	Redraw
	cmp	%ebx,kCursor
	je	1f
	test	%eax,%eax
	jz	Redraw
1:	push	%rsi
	mov	$SHADOW,%edi
	test	%ecx,%ecx			# sets ZF if nothing to compare
	repe	cmpsb
	pop	%rsi
	jne	Redraw
	test	%eax,%eax
	jz	Shown				# nothing changed
	cmp	%r9d,%ebx
	jne	Redraw
	mov	kLength,%ecx
	cmp	%ecx,kCursor
	jne	Redraw
	mov	-1(%rsi,%r9),%al
	call	RawPut				# the terminal wraps
	mov	%al,SHADOW(%rcx)
	jmp	Shown
Redraw:	push	%rsi
	mov	$SHADOW,%esi			# up to where the line starts
	mov	kCursor,%ecx
	call	Place
	pop	%rsi
	test	%edx,%edx			# at the edge a terminal
	jnz	5f				# may still wait to wrap:
	test	%eax,%eax			# a space makes it, and
	jz	5f				# is erased below
	push	%rax
	mov	$' ',%al
	call	RawPut
	mov	$'\r',%al
	call	RawPut
	pop	%rax
5:	mov	$'A',%cl
	call	Move
	mov	$'\r',%al
	call	RawPut
	mov	$27,%al
	call	RawPut
	mov	$'[',%al
	call	RawPut
	mov	$'J',%al
	call	RawPut
	xor	%ecx,%ecx
1:	cmp	%r9d,%ecx
	jae	3f
	mov	(%rsi,%rcx),%al
	mov	%al,SHADOW(%rcx)
	cmp	$'\t',%al			# one column, as counted
	jne	2f
	mov	$' ',%al
2:	call	RawPut
	inc	%ecx
	jmp	1b
3:	mov	%r9d,%ecx
	call	Place
	mov	%eax,%edi			# the last row
	test	%r9d,%r9d
	jz	4f
	test	%edx,%edx
	jnz	4f
	call	Newline
4:	mov	%ebx,%ecx			# back to the cursor
	call	Place
	push	%rdx
	sub	%eax,%edi
	mov	%edi,%eax
	mov	$'A',%cl
	call	Move
	mov	$'\r',%al
	call	RawPut
	pop	%rax
	mov	$'C',%cl
	call	Move
Shown:	mov	%r9d,kLength
	mov	%ebx,kCursor
	pop	%r9
	pop	%r8
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rcx
	pop	%rax
	ret

// The line ends: al after it, then a NUL.  An empty one is not kept.
LineEnd:push	%rax
	push	%rbx
	mov	%edx,%ebx			# the cursor to its end
	call	LineShow
	mov	%al,(%rsi,%rdx)
	movb	$0,1(%rsi,%rdx)
	call	Newline
	test	%edx,%edx
	jz	1f
	lea	2(%rsi,%rdx),%eax
	cmp	$HIST_END,%eax
	jb	2f
	mov	$HIST,%eax			# full: start over
2:	mov	%eax,kNext
1:
	.ifdef	LINUX
	call	Cooked
	.endif
	pop	%rbx
	pop	%rax
	ret
