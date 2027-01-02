// KERNAL: the console's side of line editing (versions 2 and 3): raw keys,
// arrow keys and drawing the line.  Not counted toward a page.
// Copyright (c) 2027 David Walther.  ISC licence, see ../COPYING.
//
// Assembled as it stands for the bare machine (a VT100 on COM1), and with
// LINUX defined for Linux.  Every routine keeps all registers but those it
// returns in.  RawGet and RawPut come from boot.S or linux.S.
//
// A line wider than the screen scrolls sideways, with < and > where more of
// it lies, and is written whole when it ends.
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
	.set	kScroll, REGION+20		# columns off the left edge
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
	jns	2f
	movl	$0x7fffffff,kWidth		# no screen: nothing scrolls
	ret
2:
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
	cmp	$8,%eax				# too narrow to believe
	jb	1f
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
	movl	$0,kScroll
	.ifdef	LINUX
	call	Raw
	.endif
	call	Prompt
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

Newline:mov	$'\r',%al
	call	RawPut
	mov	$'\n',%al
	jmp	RawPut

// Send the string at esi, which a NUL ends.
Puts:	push	%rax
	push	%rsi
1:	mov	(%rsi),%al
	inc	%esi
	test	%al,%al
	jz	2f
	call	RawPut
	jmp	1b
2:	pop	%rsi
	pop	%rax
	ret

// The prompt, if there is a screen.
Prompt:	cmpl	$0x7fffffff,kWidth
	je	1f
	push	%rsi
	mov	$Mark,%esi
	call	Puts
	pop	%rsi
1:	ret
Mark:	.asciz	"> "

ClearLine:
	.asciz	"\r\033[K"
Reverse:.asciz	"\033[7m"
Plain:	.asciz	"\033[m"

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

// The screen shows one row: the columns from kScroll, one fewer than it is
// wide, so that the terminal never wraps.
LineShow:
	push	%rax
	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	push	%r8
	push	%r9
	push	%r10
	push	%r11
	mov	%edx,%r9d			# the length
	mov	kWidth,%r10d
	sub	$3,%r10d			# the line's, past the prompt
	mov	%r9d,%ecx
	call	Columns
	mov	%eax,%edi			# of the line
	mov	%ebx,%ecx
	call	Columns				# eax: before the cursor
	// Where to start (edx): where we were, if the cursor shows there.
	xor	%edx,%edx
	cmp	%r10d,%edi
	jbe	3f
	mov	kScroll,%r11d
	mov	%eax,%edx
	sub	%r11d,%edx			# the cursor's column
	jl	2f
	jg	1f
	test	%r11d,%r11d			# under the <
	jnz	2f
1:	mov	%r10d,%ecx			# the last it may be in
	lea	(%r11,%r10),%r8d
	cmp	%r8d,%edi
	jbe	1f
	sub	$2,%ecx				# left of the >
1:	cmp	%ecx,%edx
	mov	%r11d,%edx
	jle	3f
2:	mov	%r10d,%ecx			# else half a screen back
	shr	$1,%ecx
	mov	%eax,%edx
	sub	%ecx,%edx
	jns	3f
	xor	%edx,%edx
3:	sub	%edx,%eax
	mov	%eax,%r8d			# the cursor's screen column
	cmp	kScroll,%edx
	jne	Redraw
	// Typing at the end: only the new byte, if the rest is as it was.
	mov	kLength,%ecx			# the screen's
	mov	%r9d,%eax
	sub	%ecx,%eax
	cmp	$1,%eax
	ja	Redraw
	cmp	%ebx,kCursor
	je	1f
	test	%eax,%eax
	jz	Redraw
1:	push	%rsi
	push	%rdi
	mov	$SHADOW,%edi
	test	%ecx,%ecx			# sets ZF if nothing to compare
	repe	cmpsb
	pop	%rdi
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
	mov	%al,SHADOW(%rcx)
	cmp	$'\t',%al
	jne	1f
	cmpl	$0x7fffffff,kWidth
	je	1f
	mov	$' ',%al
1:	call	RawPut
	jmp	Shown
Redraw:	mov	%edx,kScroll
	push	%rsi
	mov	$ClearLine,%esi
	call	Puts
	pop	%rsi
	call	Prompt
	// edi and edx: the columns of the line where < and > go, if they do.
	mov	%edx,%ecx
	add	%r10d,%ecx			# the first column past
	cmp	%ecx,%edi
	mov	$-1,%edi
	jbe	1f
	lea	-1(%rcx),%edi
1:	xchg	%edi,%edx
	test	%edi,%edi
	jnz	1f
	dec	%edi
1:	xor	%ecx,%ecx			# the byte
	push	%r8
	mov	$-1,%r8d			# and its character's column
	xor	%r11d,%r11d			# 1: it shows
2:	cmp	%r9d,%ecx
	jae	6f
	mov	(%rsi,%rcx),%al
	mov	%al,SHADOW(%rcx)
	inc	%ecx
	mov	%al,%ah
	and	$0xc0,%ah
	cmp	$0x80,%ah
	je	3f
	inc	%r8d
	xor	%r11d,%r11d
	mov	$'<',%ah
	cmp	%edi,%r8d
	je	5f
	mov	$'>',%ah
	cmp	%edx,%r8d
	je	5f
	mov	%r8d,%r11d
	sub	kScroll,%r11d
	cmp	%r10d,%r11d
	setb	%r11b
3:	test	%r11b,%r11b
	jz	2b
	cmp	$'\t',%al			# one column, as counted
	jne	4f
	mov	$' ',%al
4:	call	RawPut
	jmp	2b
5:	push	%rsi
	mov	$Reverse,%esi
	call	Puts
	mov	%ah,%al
	call	RawPut
	mov	$Plain,%esi
	call	Puts
	pop	%rsi
	jmp	2b
6:	mov	$'\r',%al
	call	RawPut
	pop	%rax
	cmpl	$0x7fffffff,kWidth
	je	1f
	add	$2,%eax				# the prompt
1:	mov	$'C',%cl
	call	Move
Shown:	mov	%r9d,kLength
	mov	%ebx,kCursor
	pop	%r11
	pop	%r10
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
	push	%rcx				# if it did not all show,
	mov	%edx,%ecx			# write it out whole
	call	Columns
	add	$2,%eax				# and the prompt
	cmp	kWidth,%eax
	jb	2f
	push	%rsi
	mov	$ClearLine,%esi
	call	Puts
	pop	%rsi
	call	Prompt
	xor	%ecx,%ecx
1:	mov	(%rsi,%rcx),%al
	call	RawPut
	inc	%ecx
	cmp	%edx,%ecx
	jb	1b
2:	pop	%rcx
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
