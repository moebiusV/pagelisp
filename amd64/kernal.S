// KERNAL (versions 2 and 3): the screen and drawing it on a terminal, keys and
// arrow keys, the ends of a typed line, files, and leaving.  Not counted toward
// a page; its code is held under 8K, not counting the Lisp stored with it.
// Copyright (c) 2027 David Walther.  ISC licence, see ../COPYING.
//
// Assembled as it stands for the bare machine (a VT100 on COM1), and with
// LINUX defined for Linux.  Every routine keeps all registers but those it
// returns in.  RawGet and RawPut come from boot.S or linux.S.
//
//	ConPut:     al to the console, and into the screen at CURSOR
//	LineBegin:  rsi = where the next line goes
//	LinePlain:  a line typed with no editing, to rsi; edx its length
//	LineEnd:    the line of edx bytes at rsi is done: end it with al and a
//		    NUL, and show it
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
	.globl	LineBegin, LinePlain, LineEnd, ScreenKey
	.globl	PokeText, PeekText, Bye, Reboot, ConPut
	.globl	FileRead, FileDone, FileWrite

// The console's memory, 64 KiB at one address on every platform, above the
// image and below 2 GiB so that 32 bits reach it: on the bare machine the RAM
// just above the stack.  Programs peek and poke the screen's part of it.
	.set	REGION, 0x7fe80000
	.set	LINE, REGION+0x9000		# the line being typed
	.set	kWidth, REGION+12		# of the screen, in columns
	.set	kTty, REGION+16			# 1: a terminal, made raw
	.set	kEditing, REGION+20		# 1: a line is being typed
	.set	kSaved, REGION+32		# its settings
	.set	kRaw, REGION+96			# and raw ones
	.set	kOn, REGION+24			# 1: the screen is showing
	.set	CURSOR, REGION+0x100		# bytes: row, column,
	.set	ROWS, CURSOR+2			# and the screen's size
	.set	COLS, CURSOR+3
	.set	COLOUR, CURSOR+4		# the default colour byte
	.set	SCREEN, REGION+0x1000		# all that shows
	// The bare machine has 127K here and a screen of 25 by 80, so SEEN lies
	// in what that leaves of SCREEN.
	.ifdef	LINUX
	.set	SCREEN_CELLS, 50*160
	.set	SEEN, REGION+0x1c000		# what of it has been drawn
	.set	REGION_BYTES, 0x24000
	.else
	.set	SCREEN_CELLS, 25*80
	.set	SEEN, REGION+0x3000
	.endif
	.set	SCREEN_END, SCREEN+4*SCREEN_CELLS
	.set	DOS_EDIT, 0x17			# light grey on blue
	.set	kLive, CURSOR+8			# 1: a terminal shows the screen
	.set	kMute, CURSOR+9			# 1: into the screen only
	.set	kEsc, CURSOR+10			# in an escape sequence
	.set	kPend, CURSOR+11		# bytes of a character to come
	.set	kCode, CURSOR+12		# and what has come of it
	.set	kAt, CURSOR+16			# where the terminal's cursor is
	.set	kSize, CURSOR+18		# of the screen as it was set up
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
	call	Restore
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
	movl	$TEXTS,kTexts
	movb	$0,kOn
	movb	$DOS_EDIT,COLOUR
	movw	$0,kSize
	movl	$0,kLive			# and kMute, kEsc, kPend
1:	movl	$80,kWidth
	movb	$1,kEditing
	.ifdef	LINUX
	call	Raw
	.endif
	call	Size
	mov	ROWS,%ax			# rows and columns
	cmp	kSize,%ax
	je	1f
	mov	%ax,kSize
	call	Fresh
1:	cmpb	$0,kOn				# a program drew: go below it
	je	1f
	call	Draw
	movb	$0,kOn
	movzbl	ROWS,%eax
	dec	%eax
	mov	%al,CURSOR
	movb	$0,CURSOR+1
	inc	%eax
	mov	$1,%edx
	call	At
	mov	CURSOR,%ax
	mov	%ax,kAt
	mov	$'\r',%al
	call	ConPut
	mov	$'\n',%al
	call	ConPut
1:	call	Sync
	cmpl	$0x7fffffff,kWidth		# a prompt, if there is a screen
	je	1f
	mov	$'>',%al
	call	ConPut
	mov	$' ',%al
	call	ConPut
1:	mov	$LINE,%esi
	pop	%r11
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

// A line with no editing but backspace: ^D on an empty one leaves.
LinePlain:
	push	%rax
	xor	%edx,%edx
1:	call	Key
	jc	1b				# an arrow or the like
	cmp	$'\r',%al
	je	4f
	cmp	$'\n',%al
	je	4f
	.ifdef	LINUX
	cmp	$3,%al
	je	Quit
	.endif
	cmp	$4,%al
	jne	2f
	test	%edx,%edx
	jz	Quit
	jmp	1b
2:	cmp	$127,%al
	je	3f
	cmp	$8,%al
	je	3f
	cmp	$0x1000,%edx
	jae	1b
	mov	%al,(%rsi,%rdx)
	inc	%edx
	call	RawPut
	jmp	1b
3:	test	%edx,%edx
	jz	1b
	dec	%edx
	jmp	1b
4:	pop	%rax
	ret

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
	cmpb	$0,kEditing			# a program's key: the screen
	jne	1f				# is its own
	movb	$1,kOn
1:	call	Draw
	call	Key
	.ifdef	LINUX
	jc	1f
	cmp	$3,%al				# ^C
	je	Quit
1:	cmpb	$1,kEditing			# a line being typed stays raw
	je	2f
	call	Cooked
2:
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

// Sync: Draw, if anything can be showing it.
Sync:	cmpb	$0,kLive
	jne	Draw
	cmpb	$0,kOn
	jne	Draw
	ret

// Bring the terminal up to date with SCREEN, and put its cursor at CURSOR.
// SEEN holds each cell as it was drawn: a blank for a control, and the default
// colour filled in, so that a changed default repaints.
// ebp is the interpreter's nil, ebx and r9 may be in use: all are kept.
Draw:	push	%rbx
	push	%rbp
	push	%r9
	movzbl	COLOUR,%ebp
	movzbl	ROWS,%eax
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
6:	cmp	$-1,%r9d			# nothing drawn, and the
	jne	11f				# cursor where it was: silence
	mov	CURSOR,%ax
	cmp	kAt,%ax
	je	12f
11:	mov	%ebp,%eax			# what is printed next is in
	call	Colour				# the default
	mov	CURSOR,%ax
	mov	%ax,kAt
	movzbl	CURSOR,%eax
	movzbl	CURSOR+1,%edx
	inc	%eax
	inc	%edx
	call	At
12:
	pop	%r9
	pop	%rbp
	pop	%rbx
	ret
Erase:	.asciz	"\033[2J"

// The screen, blank, with the cursor on its bottom row and what the terminal
// showed in its scrollback.  Where there is no terminal, the top row.
Fresh:	push	%rbx
	xor	%eax,%eax
	mov	$SCREEN,%edi
	mov	$SCREEN_CELLS,%ecx
	rep	stosl
	movzbl	COLOUR,%eax
	shl	$24,%eax
	or	$' ',%eax
	mov	$SEEN,%edi
	mov	$SCREEN_CELLS,%ecx
	rep	stosl
	movw	$0,CURSOR
	.ifdef	LINUX
	mov	kTty,%al
	mov	%al,kLive
	test	%al,%al
	jz	9f
	.else
	movb	$1,kLive
	.endif
	movzbl	COLOUR,%eax
	call	Colour
	mov	$NoTabs,%esi
	call	Puts
	mov	$5,%ebx				# a stop every 4 columns
1:	movzbl	COLS,%eax
	cmp	%eax,%ebx
	ja	2f
	mov	$1,%eax
	mov	%ebx,%edx
	call	At
	mov	$SetTab,%esi
	call	Puts
	add	$4,%ebx
	jmp	1b
2:	mov	$CSI,%esi			# scroll no further down than
	call	Puts				# the screen goes
	mov	$'1',%al
	call	RawPut
	mov	$';',%al
	call	RawPut
	movzbl	ROWS,%eax
	call	PutNum
	mov	$'r',%al
	call	RawPut
	movzbl	ROWS,%eax
	mov	$1,%edx
	call	At
	movzbl	ROWS,%ebx
3:	call	Newline
	dec	%ebx
	jnz	3b
	mov	$Erase,%esi
	call	Puts
	movzbl	ROWS,%eax
	mov	$1,%edx
	call	At
	movzbl	ROWS,%eax
	dec	%eax
	mov	%al,CURSOR
9:	mov	CURSOR,%ax
	mov	%ax,kAt
	pop	%rbx
	ret
NoTabs:	.asciz	"\033[3g"
SetTab:	.asciz	"\033H"

	.ifdef	LINUX
// Leaving: the terminal's own colours, and all of it scrolls again.
Restore:
	cmpb	$1,kLive
	jne	1f
	push	%rax
	push	%rsi
	mov	$Reset,%esi
	call	Puts
	pop	%rsi
	pop	%rax
1:	ret
Reset:	.asciz	"\033[m\033[r\033[999;1H\r\n"
	.endif

// ConPut(al): send it, and put it in the screen as the terminal will show it.
ConPut:	cmpb	$0,Begun(%rip)			# no screen yet
	je	RawPut
	push	%rax
	push	%rbx
	push	%rcx
	push	%rdx
	push	%rsi
	push	%rdi
	movzbl	%al,%ebx
	cmpb	$0,kEsc				# an escape sequence takes no
	jne	Escaped				# room
	cmp	$27,%bl
	jne	1f
	movb	$1,kEsc
	jmp	Send
1:	cmpb	$0,kPend
	je	2f
	mov	%ebx,%eax
	and	$0xc0,%al
	cmp	$0x80,%al
	jne	2f
	mov	kCode,%eax			# one more byte of a character
	shl	$6,%eax
	and	$0x3f,%ebx
	or	%ebx,%eax
	mov	%eax,kCode
	or	$0x80,%bl
	mov	%ebx,%eax
	call	Out
	decb	kPend
	jnz	Done
	mov	kCode,%ebx
	call	Place
	jmp	Done
2:	movb	$0,kPend
	cmp	$'\r',%bl
	jne	3f
	movb	$0,CURSOR+1
	jmp	Send
3:	cmp	$'\n',%bl			# the terminal returns too
	jne	4f
	movb	$0,CURSOR+1
	call	Down
	jmp	Send
4:	cmp	$8,%bl
	jne	5f
	cmpb	$0,CURSOR+1
	je	Send
	decb	CURSOR+1
	jmp	Send
5:	cmp	$'\t',%bl
	jne	6f
	mov	CURSOR+1,%al
	or	$3,%al
	inc	%al
	cmp	COLS,%al
	jb	7f
	mov	COLS,%al
	dec	%al
7:	mov	%al,CURSOR+1
	jmp	Send
6:	cmp	$32,%bl
	jb	Send
	cmp	$127,%bl
	je	Send
	jb	8f
	cmp	$0xc0,%bl
	jb	Send				# a stray byte
	call	Room
	mov	%ebx,%eax
	call	Out
	movb	$1,kPend
	and	$0x1f,%eax
	cmp	$0xe0,%bl
	jb	9f
	movb	$2,kPend
	mov	%ebx,%eax
	and	$0x0f,%eax
	cmp	$0xf0,%bl
	jb	9f
	movb	$3,kPend
	mov	%ebx,%eax
	and	$0x07,%eax
9:	mov	%eax,kCode
	jmp	Done
8:	call	Room
	mov	%ebx,%eax
	call	Out
	call	Place
	jmp	Done
Escaped:
	cmpb	$1,kEsc				# ESC [ runs to a letter
	jne	1f
	movb	$0,kEsc
	cmp	$'[',%bl
	jne	Send
	movb	$2,kEsc
	jmp	Send
1:	cmp	$'@',%bl
	jb	Send
	movb	$0,kEsc
Send:	mov	%ebx,%eax
	call	Out
Done:	mov	CURSOR,%ax
	mov	%ax,kAt
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rcx
	pop	%rbx
	pop	%rax
	ret
// Out(al): to the terminal, unless muted.
Out:	cmpb	$0,kMute
	je	RawPut
	ret
// Room for a character at CURSOR: the terminal there, and past the last
// column onto the next row.
Room:	mov	CURSOR,%ax
	cmp	kAt,%ax				# a program moved it
	je	1f
	mov	%ax,kAt
	cmpb	$1,kLive
	jne	1f
	movzbl	CURSOR,%eax
	movzbl	CURSOR+1,%edx
	inc	%eax
	inc	%edx
	call	At
1:	mov	CURSOR+1,%al
	cmp	COLS,%al
	jb	2f
	movb	$0,CURSOR+1
	call	Down
	cmpb	$1,kLive
	jne	2f
	mov	$27,%al				# ESC E: a new line
	call	Out
	mov	$'E',%al
	call	Out
2:	ret
// Place(ebx = a code point): into the cell at CURSOR, which is drawn.
Place:	movzbl	CURSOR,%eax
	movzbl	COLS,%ecx
	imul	%ecx,%eax
	movzbl	CURSOR+1,%ecx
	add	%ecx,%eax
	mov	%ebx,SCREEN(,%rax,4)
	movzbl	COLOUR,%ecx
	shl	$24,%ecx
	or	%ebx,%ecx
	mov	%ecx,SEEN(,%rax,4)
	incb	CURSOR+1
	ret
// The next row, the screen scrolling up if there is none.
Down:	movzbl	CURSOR,%eax
	inc	%eax
	cmp	ROWS,%al
	jae	1f
	mov	%al,CURSOR
	ret
1:	call	Sync				# what was poked is seen
	movzbl	COLS,%edx			# cells in a row
	movzbl	ROWS,%eax
	dec	%eax
	imul	%edx,%eax			# cells that move
	mov	$SCREEN,%edi
	xor	%ecx,%ecx			# blank
	call	2f
	mov	$SEEN,%edi
	movzbl	COLOUR,%ecx
	shl	$24,%ecx
	or	$' ',%ecx
2:	push	%rax
	push	%rcx
	lea	(%rdi,%rdx,4),%esi
	mov	%eax,%ecx
	rep	movsl
	pop	%rax				# the blank
	mov	%edx,%ecx
	rep	stosl
	pop	%rax
	ret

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

// The line ends: al after it, then a NUL.  It is written again, whole, in
// place of whatever showed it being typed.
LineEnd:push	%rax
	push	%rcx
	mov	%al,(%rsi,%rdx)
	movb	$0,1(%rsi,%rdx)
	cmpl	$0x7fffffff,kWidth		# no terminal: it was echoed
	jne	5f
	movb	$1,kMute
	jmp	2f
5:	mov	$ClearLine,%ecx
	push	%rsi
	mov	%ecx,%esi
	call	Puts
	pop	%rsi
2:	movb	$0,CURSOR+1
	mov	CURSOR,%ax
	mov	%ax,kAt
	cmpl	$0x7fffffff,kWidth
	je	3f
	mov	$'>',%al
	call	ConPut
	mov	$' ',%al
	call	ConPut
3:	xor	%ecx,%ecx
1:	cmp	%edx,%ecx
	jae	4f
	mov	(%rsi,%rcx),%al
	call	ConPut
	inc	%ecx
	jmp	1b
4:	movb	$0,kMute
	mov	$'\r',%al
	call	ConPut
	mov	$'\n',%al
	call	ConPut
	movb	$0,kEditing
	.ifdef	LINUX
	call	Cooked
	.endif
	pop	%rcx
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
