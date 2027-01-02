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
//	ScreenKey:  show the screen, and al = the next key
//
//	PokeText:   rsi = ecx bytes for rdi; on the screen, UTF-8 into cells
//	PeekText:   ecx bytes, or cells of the screen, from rsi to rdi, which
//		    is left past them
//
//	FileRead:   rsi = a NUL ended name: rsi = the file's text, edx its
//		    length, then a CR and a NUL.  Carry if there is none.
//	FileDone:   rsi = that text, which is not needed any more
//	FileWrite:  rsi = a name, rdi = edx bytes for it.  Carry if it cannot.
//
// A program's screen is rows * columns cells of four bytes at SCREEN: the
// character's code point in three, and CGA's colours in the fourth, the
// background high; 0 is the default, the byte at COLOUR.  It is drawn when a
// key is waited for.

	.code64
	.text
	.globl	LineBegin, LineKey, LineShow, LineEnd, ScreenKey, HIST
	.globl	LineFresh, PokeText, PeekText, Bye, Reboot
	.globl	FileRead, FileDone, FileWrite

// The console's memory, 64 KiB at one address on every platform, above the
// image and below 2 GiB so that 32 bits reach it: on the bare machine the RAM
// just above the stack.  Programs peek and poke the screen's part of it.
	.set	REGION, 0x7fe80000
	.set	kNext, REGION			# where the next line goes
	.set	kLength, REGION+4		# of the line shown
	.set	kCursor, REGION+8		# in bytes
	.set	kWidth, REGION+12		# of the screen, in columns
	.set	kTty, REGION+16			# 1: a terminal, made raw
	.set	kScroll, REGION+20		# columns off the left edge
	.set	kSaved, REGION+32		# its settings
	.set	kRaw, REGION+96			# and raw ones
	.set	kOn, REGION+24			# 1: the screen is showing
	.set	CURSOR, REGION+0x100		# bytes: row, column,
	.set	ROWS, CURSOR+2			# and the screen's size
	.set	COLS, CURSOR+3
	.set	COLOUR, CURSOR+4		# the default colour byte
	.set	SCREEN, REGION+0x1000		# a program's
	// The bare machine has 127K here and a screen of 25 by 80, so SEEN and
	// SHADOW lie in what that leaves of SCREEN.
	.ifdef	LINUX
	.set	SCREEN_CELLS, 50*160
	.set	SEEN, REGION+0x1c000		# what of it has been drawn
	.set	SHADOW, REGION+0x24000		# the line as it is shown
	.set	REGION_BYTES, 0x28000
	.else
	.set	SCREEN_CELLS, 25*80
	.set	SEEN, REGION+0x3000
	.set	SHADOW, REGION+0x5000
	.endif
	.set	SCREEN_END, SCREEN+4*SCREEN_CELLS
	.set	DOS_EDIT, 0x17			# light grey on blue
	.set	HIST, REGION+0x9000		# the lines typed, NUL ended
	.set	HIST_END, REGION+0xb000		# no line starts past this
	.set	HIST_KEEP, 0x1000		# of the newest, kept when full
	.set	kTexts, REGION+28		# where the next file's text goes
// Past the console's: 32 KiB for programs, then the texts of files being read.
	.set	BUFFER, REGION+0x10000
	.set	TEXTS, REGION+0x18000
	.set	TEXTS_END, REGION+0x1c000

Begun:	.byte	0
Held:	.byte	0, 0				# a key read too far, if 1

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

// Bye(al = the status): leave.  Reboot is the same here, with status 0.
Reboot:	xor	%eax,%eax
Bye:	call	Cooked
	movzbl	%al,%edi
	mov	$60,%eax
	syscall
	.else
// Bye: say so and halt.  Reboot: the keyboard controller pulls the reset line;
// if there is none, a fault with nowhere to go resets the processor.
Bye:	mov	$Halted,%esi
	call	Puts
	cli
1:	hlt
	jmp	1b
Reboot:	mov	$Rebooting,%esi
	call	Puts
	cli
	mov	$0xfe,%al
	out	%al,$0x64
	mov	$0x100000,%ecx
1:	pause
	loop	1b
	push	$0
	push	$0
	lidt	(%rsp)
	int3
Halted:	.asciz	"\r\nmachine halted\r\n"
Rebooting:
	.asciz	"\r\nrebooting\r\n"
	.endif
// ^C and ^D: a status of 0.
Quit:	xor	%eax,%eax
	jmp	Bye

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
	mov	$REGION_BYTES,%esi
	mov	$3,%edx
	mov	$0x32,%r10d			# private, fixed, anonymous
	mov	$-1,%r8
	xor	%r9d,%r9d
	syscall
	.endif
	movl	$HIST,kNext
	movl	$TEXTS,kTexts
	movb	$0,kOn
	movw	$0,CURSOR
	movb	$DOS_EDIT,COLOUR
	xor	%eax,%eax
	mov	$SCREEN,%edi
	mov	$SCREEN_CELLS,%ecx
	rep	stosl
1:	movl	$80,kWidth
	movl	$0,kLength
	movl	$0,kCursor
	movl	$0,kScroll
	.ifdef	LINUX
	call	Raw
	.endif
	call	Size
	cmpb	$0,kOn				# a program drew: go below it
	je	1f
	movb	$0,kOn
	movzbl	ROWS,%eax
	mov	$1,%edx
	call	At
	call	Newline
1:	call	Prompt
	// Full: the oldest lines go.  Those that start in the last HIST_KEEP
	// bytes slide down.  Not at Enter: the line is still being read then.
	mov	kNext,%esi
	cmp	$HIST_END,%esi
	jb	3f
	lea	-HIST_KEEP(%rsi),%ecx
1:	cmpb	$0,-1(%rcx)			# to where a line starts
	je	2f
	inc	%ecx
	jmp	1b
2:	sub	%ecx,%esi			# the bytes kept
	xchg	%esi,%ecx
	mov	$HIST,%edi
	rep	movsb
	mov	%edi,kNext
	mov	%edi,%esi
3:	pop	%r11
	pop	%r10
	pop	%r9
	pop	%r8
	pop	%rdi
	pop	%rdx
	pop	%rcx
	pop	%rax
	ret

// The screen's size, for programs: 25 by 80 unless a terminal says.
Size:	movw	$25+80*256,ROWS
	.ifdef	LINUX
	cmpb	$1,kTty
	jne	2f
	mov	$0x5413,%esi			# TIOCGWINSZ
	mov	$kRaw,%edx
	call	Ioctl
	test	%eax,%eax
	js	2f
	movzwl	kRaw,%eax			# rows, to 50
	cmp	$50,%eax
	jbe	1f
	mov	$50,%al
1:	test	%al,%al
	jz	2f
	mov	%al,ROWS
	movzwl	kRaw+2,%eax			# columns, to 160
	cmp	$160,%eax
	jbe	1f
	mov	$160,%eax
1:	cmp	$8,%al
	jb	2f
	mov	%al,COLS
2:
	.endif
	ret

// al = the next byte typed.
Get:	cmpb	$0,Held+1
	je	RawGet
	movb	$0,Held+1
	mov	Held,%al
	ret

// ZF clear if a byte comes in about a twentieth of a second: an escape
// sequence's next one does, a person's after ESC does not.
Waiting:cmpb	$0,Held+1
	jne	2f
	push	%rax
	push	%rcx
	push	%rdx
	.ifdef	LINUX
	push	%rsi
	push	%rdi
	push	%r11
	mov	$7,%eax				# poll
	mov	$Poll,%edi
	mov	$1,%esi
	mov	$50,%edx
	syscall
	test	%eax,%eax
	pop	%r11
	pop	%rdi
	pop	%rsi
	.else
	mov	$0x3fd,%dx
	mov	$100000,%ecx
1:	in	%dx,%al
	test	$1,%al
	jnz	3f
	pause
	loop	1b
3:
	.endif
	pop	%rdx
	pop	%rcx
	pop	%rax
2:	ret
	.ifdef	LINUX
Poll:	.long	0
	.word	1, 0				# POLLIN
	.endif

// al = the next key: ESC [ and ESC O sequences become the control bytes of
// the editor, and then carry is set.
Key:	call	Get
	cmp	$27,%al
	je	Escape
1:	clc
	ret
Escape:	call	Waiting
	jz	9f				# ESC alone
	call	Get
	cmp	$'[',%al
	je	1f
	cmp	$'O',%al
	je	1f
	mov	%al,Held			# ESC, then this
	movb	$1,Held+1
9:	mov	$27,%al
	clc
	ret
1:	push	%rdx
	xor	%edx,%edx			# the number before the end
2:	call	Get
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
	mov	$4,%al				# 3~ delete
	cmp	$3,%dl
	je	6f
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
	stc
	ret
8:	pop	%rsi
7:	pop	%rdx				# not one we know
	jmp	Key
Arrows:	.byte	'A',16, 'B',14, 'C',6, 'D',2, 'H',1, 'F',5, 0

// Something was printed under the line: show it again below.
LineFresh:
	movl	$0,kLength
	movl	$0,kScroll
	jmp	Prompt

// A key for the line editor: ^D on an empty line leaves, and on Linux ^C.
LineKey:
	call	Key
	jc	1f
	.ifdef	LINUX
	cmp	$3,%al
	je	Quit
	.endif
	cmp	$4,%al
	jne	1f
	cmpl	$0,kLength
	je	Quit
1:	ret

// A key for a program, which has the screen it has poked shown first.
ScreenKey:
	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	push	%r8
	.ifdef	LINUX
	call	Raw
	.endif
	call	Draw
	call	Key
	.ifdef	LINUX
	jc	1f
	cmp	$3,%al				# ^C
	je	Quit
1:	call	Cooked
	.endif
	pop	%r8
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rcx
	ret

// Send eax in decimal.  Uses rdx and r8.
PutNum:	push	%rax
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
	pop	%rbx
	pop	%rax
	ret

CSI:	.asciz	"\033["

// Put the terminal's cursor at row eax, column edx, both from 1.
At:	push	%rsi
	mov	$CSI,%esi
	call	Puts
	pop	%rsi
	push	%rdx
	call	PutNum
	mov	$';',%al
	call	RawPut
	mov	(%rsp),%eax
	call	PutNum
	pop	%rdx
	mov	$'H',%al
	jmp	RawPut

// Bring the terminal up to date with SCREEN, and put its cursor at CURSOR.
// SEEN holds each cell as it was drawn: a blank for a control, and the default
// colour filled in, so that a changed default repaints.
// ebp is the interpreter's nil, ebx and r9 may be in use: all are kept.
Draw:	push	%rbx
	push	%rbp
	push	%r9
	movzbl	COLOUR,%ebp
	cmpb	$0,kOn
	jne	1f
	movb	$1,kOn
	mov	%ebp,%eax
	call	Colour
	mov	$Erase,%esi			# in the default's background
	call	Puts
	mov	%ebp,%eax
	shl	$24,%eax
	or	$' ',%eax
	mov	$SEEN,%edi
	mov	$SCREEN_CELLS,%ecx
	rep	stosl
1:	movzbl	ROWS,%eax
	movzbl	COLS,%edi
	imul	%edi,%eax			# cells
	mov	%eax,%esi
	xor	%ecx,%ecx			# the cell
	mov	$-1,%edi			# where the terminal's cursor is
	mov	$-1,%r9d			# and its colour
2:	cmp	%esi,%ecx
	jae	6f
	mov	SCREEN(,%rcx,4),%ebx
	mov	%ebx,%eax
	shr	$24,%eax			# the colour
	cmovz	%ebp,%eax
	and	$0xffffff,%ebx			# the code point
	cmp	$32,%ebx
	jb	3f
	cmp	$127,%ebx
	jne	4f
3:	mov	$' ',%ebx
4:	mov	%eax,%edx
	shl	$24,%edx
	or	%ebx,%edx
	cmp	SEEN(,%rcx,4),%edx
	je	5f
	mov	%edx,SEEN(,%rcx,4)
	cmp	%eax,%r9d
	je	7f
	mov	%eax,%r9d
	call	Colour
7:	cmp	%ecx,%edi
	je	8f
	mov	%ecx,%eax
	xor	%edx,%edx
	movzbl	COLS,%edi
	div	%edi
	inc	%eax
	inc	%edx
	call	At
8:	lea	1(%rcx),%edi
	// Past a row's end the terminal waits, and a character past ASCII may
	// take two columns: then say where the next one goes.
	mov	%edi,%eax
	xor	%edx,%edx
	push	%rcx
	movzbl	COLS,%ecx
	div	%ecx
	pop	%rcx
	test	%edx,%edx
	jz	9f
	cmp	$127,%ebx
	jb	10f
9:	mov	$-1,%edi
10:	call	PutRune
5:	inc	%ecx
	jmp	2b
6:	mov	$Plain,%esi
	call	Puts
	movzbl	CURSOR,%eax
	movzbl	CURSOR+1,%edx
	inc	%eax
	inc	%edx
	call	At
	pop	%r9
	pop	%rbp
	pop	%rbx
	ret
Erase:	.asciz	"\033[2J"

// Send the code point in ebx as UTF-8.  Uses eax.
PutRune:mov	%ebx,%eax
	cmp	$0x80,%ebx
	jb	RawPut
	push	%rcx
	push	%rdx
	mov	$1,%ecx				# bytes to follow
	cmp	$0x800,%ebx
	jb	1f
	inc	%ecx
	cmp	$0x10000,%ebx
	jb	1f
	inc	%ecx
1:	imul	$6,%ecx,%edx
	push	%rcx
	mov	%edx,%ecx
	mov	%ebx,%eax
	shr	%cl,%eax
	pop	%rcx
	push	%rcx
	mov	$0xff80,%edx			# the lead: 110, 1110, 11110
	shr	%cl,%edx
	or	%dl,%al
	pop	%rcx
	call	RawPut
2:	dec	%ecx
	imul	$6,%ecx,%edx
	push	%rcx
	mov	%edx,%ecx
	mov	%ebx,%eax
	shr	%cl,%eax
	pop	%rcx
	and	$0x3f,%al
	or	$0x80,%al
	call	RawPut
	test	%ecx,%ecx
	jnz	2b
	pop	%rdx
	pop	%rcx
	ret

// Tell the terminal the colours of the byte in eax, as 24-bit ones.
Colour:	push	%rax
	push	%rbx
	push	%rdx
	push	%rsi
	push	%r8
	mov	%eax,%ebx
	mov	$Fore,%esi
	call	Puts
	mov	%ebx,%eax
	and	$15,%eax
	call	RGB
	mov	$Back,%esi
	call	Puts
	mov	%ebx,%eax
	shr	$4,%eax
	call	RGB
	mov	$'m',%al
	call	RawPut
	pop	%r8
	pop	%rsi
	pop	%rdx
	pop	%rbx
	pop	%rax
	ret
// RGB: send CGA's colour eax as "r;g;b".
RGB:	push	%rbx
	push	%rcx
	lea	(%rax,%rax,2),%ecx
	mov	$3,%ebx
1:	movzbl	CGA(%rcx),%eax
	call	PutNum
	inc	%ecx
	dec	%ebx
	jz	2f
	mov	$';',%al
	call	RawPut
	jmp	1b
2:	pop	%rcx
	pop	%rbx
	ret
Fore:	.asciz	"\033[38;2;"
Back:	.asciz	";48;2;"
CGA:	.byte	0,0,0, 0,0,170, 0,170,0, 0,170,170
	.byte	170,0,0, 170,0,170, 170,85,0, 170,170,170
	.byte	85,85,85, 85,85,255, 85,255,85, 85,255,255
	.byte	255,85,85, 255,85,255, 255,255,85, 255,255,255

// On the screen, text goes in as a character a cell, each keeping its colour.
PokeText:
	cmp	$SCREEN,%rdi
	jb	9f
	cmp	$SCREEN_END,%rdi
	jae	9f
	test	$3,%edi
	jnz	9f
	push	%rax
	push	%rbx
	push	%rdx
	lea	(%rsi,%rcx),%rdx		# the text's end
1:	cmp	%rdx,%rsi
	jae	4f
	cmp	$SCREEN_END,%rdi
	jae	4f
	movzbl	(%rsi),%eax
	inc	%rsi
	cmp	$0xc0,%al			# a lead byte?
	jb	3f
	mov	$0x1f,%ebx			# its bits: 5, 4 or 3
	cmp	$0xe0,%al
	jb	2f
	mov	$0x0f,%ebx
	cmp	$0xf0,%al
	jb	2f
	mov	$0x07,%ebx
2:	and	%ebx,%eax
5:	cmp	%rdx,%rsi			# and those that follow
	jae	3f
	movzbl	(%rsi),%ebx
	xor	$0x80,%bl
	cmp	$0x40,%bl
	jae	3f
	shl	$6,%eax
	or	%ebx,%eax
	inc	%rsi
	jmp	5b
3:	mov	%ax,(%rdi)
	shr	$16,%eax
	mov	%al,2(%rdi)
	add	$4,%rdi
	jmp	1b
4:	pop	%rdx
	pop	%rbx
	pop	%rax
	ret
9:	rep	movsb
	ret

PeekText:
	cmp	$SCREEN,%rsi
	jb	9b
	cmp	$SCREEN_END,%rsi
	jae	9b
	test	$3,%esi
	jnz	9b
	push	%rax
	push	%rbx
	push	%rdx
	push	%rbp
1:	sub	$1,%ecx
	jc	3f
	cmp	$SCREEN_END,%rsi
	jae	3f
	mov	(%rsi),%ebx
	add	$4,%rsi
	and	$0xffffff,%ebx
	jnz	2f
	mov	$' ',%ebx			# a cell never written
2:	call	Encode
	jmp	1b
3:	pop	%rbp
	pop	%rdx
	pop	%rbx
	pop	%rax
	ret
// Encode: the code point in ebx as UTF-8 at rdi, which is left past it.
Encode:	mov	%ebx,%eax
	cmp	$0x80,%ebx
	jb	3f
	push	%rcx
	mov	$6,%ecx				# bits in the bytes to follow
	cmp	$0x800,%ebx
	jb	1f
	add	$6,%ecx
	cmp	$0x10000,%ebx
	jb	1f
	add	$6,%ecx
1:	mov	%ebx,%eax
	shr	%cl,%eax
	mov	%ecx,%ebp
	push	%rcx
	mov	%ecx,%eax
	xor	%edx,%edx
	mov	$6,%ecx
	div	%ecx				# how many follow
	mov	%eax,%ecx
	mov	$0xff80,%edx
	shr	%cl,%edx
	pop	%rcx
	mov	%ebx,%eax
	shr	%cl,%eax
	or	%dl,%al
	stosb
2:	sub	$6,%ecx
	mov	%ebx,%eax
	shr	%cl,%eax
	and	$0x3f,%al
	or	$0x80,%al
	stosb
	test	%ecx,%ecx
	jnz	2b
	pop	%rcx
	ret
3:	stosb
	ret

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
	jz	1f
	push	%rsi
	mov	$CSI,%esi
	call	Puts
	pop	%rsi
	call	PutNum
	mov	%cl,%al
	call	RawPut
1:	ret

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
	mov	%eax,kNext
1:
	.ifdef	LINUX
	call	Cooked
	.endif
	pop	%rbx
	pop	%rax
	ret

// ------------------------------------------------------------------- files
// On Linux the file system's; and on every platform those built in here.
FileRead:
	push	%rax
	push	%rcx
	push	%rdi
	push	%r11
	mov	kTexts,%ecx			# room, but for CR and NUL
	.ifdef	LINUX
	mov	$2,%eax				# open
	mov	%rsi,%rdi
	push	%rsi
	push	%rcx
	xor	%esi,%esi			# to read
	xor	%edx,%edx
	syscall
	pop	%rcx
	pop	%rsi
	test	%eax,%eax
	js	3f
	push	%rsi
	push	%rcx
	mov	%eax,%edi
	mov	%ecx,%esi
1:	mov	$TEXTS_END-2,%edx
	sub	%esi,%edx
	xor	%eax,%eax			# read
	syscall
	test	%rax,%rax
	jle	2f
	add	%eax,%esi
	jmp	1b
2:	mov	%esi,%edx
	mov	$3,%eax				# close
	syscall
	pop	%rcx
	pop	%rsi
	sub	%ecx,%edx			# the length
	jmp	7f
3:
	.endif
	mov	$Builtin,%edi			# name, text, each NUL ended
3:	cmpb	$0,(%rdi)
	je	8f
	push	%rsi
4:	mov	(%rdi),%al			# this one?
	cmp	(%rsi),%al
	jne	5f
	inc	%rdi
	inc	%rsi
	test	%al,%al
	jnz	4b
	pop	%rsi
	xor	%edx,%edx
6:	mov	(%rdi,%rdx),%al
	test	%al,%al
	jz	9f
	mov	%al,(%rcx,%rdx)
	inc	%edx
	jmp	6b
9:	jmp	7f
5:	pop	%rsi				# no: past its name and text
	mov	$2,%ah
4:	cmpb	$1,(%rdi)
	inc	%rdi
	jnc	4b
	dec	%ah
	jnz	4b
	jmp	3b
7:	movw	$'\r',(%rcx,%rdx)		# and a NUL
	lea	2(%rcx,%rdx),%eax
	mov	%eax,kTexts
	mov	%ecx,%esi
	clc
	jmp	9f
8:	stc
9:	pop	%r11
	pop	%rdi
	pop	%rcx
	pop	%rax
	ret

FileDone:
	mov	%esi,kTexts
	ret

FileWrite:
	.ifdef	LINUX
	push	%rax
	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	push	%r11
	push	%rdi				# the bytes
	push	%rdx				# how many
	mov	%rsi,%rdi
	mov	$2,%eax				# open
	mov	$0x241,%esi			# write, create, truncate
	mov	$0644,%edx
	syscall
	pop	%rdx
	pop	%rsi
	test	%eax,%eax
	js	2f
	mov	%eax,%edi
1:	test	%edx,%edx
	jz	3f
	mov	$1,%eax				# write
	syscall
	test	%rax,%rax
	jle	4f
	add	%rax,%rsi
	sub	%eax,%edx
	jmp	1b
4:	mov	$3,%eax
	syscall
2:	stc
	jmp	5f
3:	mov	$3,%eax				# close
	syscall
	clc
5:	pop	%r11
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rcx
	pop	%rax
	ret
	.else
	stc					# no file system yet
	ret
	.endif

Builtin:
	.asciz	"vi.lsp"
	.incbin	"lib/vi.lsp"
	.byte	0
	.byte	0				# no more
