// pagelisp for x86-64: a small Lisp with newLISP semantics.
//
// Inspired by sectorlisp and newLISP.  ISC licence, see ../COPYING:
// Copyright 2020 Justine Alexandra Roberts Tunney
// Copyright 2021 Alain Greppin
// Some size optimisations by Peter Ferrie
// Copyright 2022 Hikaru Ikuta
// Copyright 2026 David Walther
//
// A value is a 32-bit address.  With the sign bit set it is a cell of two
// words (car, cdr), else a symbol: the address of its name.  A list ends in
// nil; there are no dotted pairs.
//
// The symbol table ends the image.  A builtin entry is a 2-byte handler
// offset and the name; a symbol read later is a 4-byte value and the name.
//
// Memory is ORO: every cell has one owner.  Eval returns a value the caller
// owns and must Free or hand on.
//
// ebp nil    ecx top of the cells    bl lookahead    r14d source
// Eval, Step, Copy, Cons and the printer keep ecx, ebp and ebx only.
//
// The platform supplies RawGet (byte in %al) and RawPut (byte from %al), both
// preserving every other register, and enters at Lisp with %ecx at the
// bottom of the cell memory, %bl zero and a stack.

	.code64
	.text
	.balign	4				# the section starts here: no padding
// Upper limits of the ranges of (first<<8 | second), alternately bad and
// good.  The alignment matters: the entry found is told by the address.
kUtf8:	.word	0xc27f,0xdfff,0xe09f,0xed9f,0xedff,0xefff,0xf08f,0xf48f,0xffff
	.globl	Lisp, kEnd

// Variables before "nil" in the symbol table.  All live in zeroed RAM after
// kEnd, unpacked by Lisp at startup.
	.set	oTable, -2
	.set	oFree, -6			# the free list
	.set	oState, -7			# 0, ERROR or THROWN
	.set	oThrown, -11			# the message, or what was thrown
	.set	oFrames, -19			# the innermost frame
	.set	oOut, -23			# where PutChar writes, if not 0
	.set	oRun, -27			# the end of the run, or 0
	.set	vEnd, -31
	.set	oInString, -128			# reading a string
	.set	SCRATCH, 0x30000		# string space above the cells
	.set	SCRATCH2, 0x50000		# and for the printer
	.set	SCRATCH3, 0x70000		# bytes 80..FF being read
// The longest string.  MakeString makes cells from the top of them upward
// while it reads the bytes from SCRATCH: longer, and the cells would reach
// bytes not yet read.
	.set	STRING_MAX, SCRATCH/2
	.set	ERROR, 1
	.set	THROWN, 2
// Frequent calls go through addresses below these, 3 bytes against 5.
	.set	vNext, -39
	.set	vFree, -47
	.set	vCons, -55
	.set	vCopy, -63
	.set	vEvalNext, -71
	.set	vEvalAx, -79
	.set	vTake, -87
	.set	vAdvance, -95
	.set	vEval, -103
	.set	vPutChar, -111
	.set	vFalsy, -119
	.set	vChars, -127
// Live symbol-table addresses in zeroed RAM after kEnd.
	.set	kLiveNil, kEnd + 128
	.set	kLiveTable, kLiveNil + oTable
// Version 2 ends the table with user symbols of its own.  Those up to MAIN
// only the interpreter changes.
	.ifdef	PAGE2
	.set	kLiveEnd, kLiveTable + (kSymEnd - kTableInit)
	.set	kArgs, kLiveTable + (lArgs - kTableInit)
	.set	kIt, kLiveTable + (lIt - kTableInit)
	.set	kIdx, kLiveTable + (lIdx - kTableInit)
	.set	kCtx, kLiveTable + (lCtx - kTableInit)
	.set	kGlobals, kLiveTable + (lGlobals - kTableInit)
	.set	kMain, kLiveTable + (lMain - kTableInit)
	.set	kDict, kLiveTable + (lDict - kTableInit)
	.set	kTab, kLiveTable + (lTab - kTableInit)
	.set	kRead, kLiveTable + (lRead - kTableInit)
	.set	kLazy, kLiveTable + (lLazy - kTableInit)
// After the table: where the next symbol goes, MAIN's tree, and the symbols.
// A symbol made at run time has, before its name: 1 byte, not 0 if red; the
// links left and right; for a context the tree of its symbols; its value.
	.set	kTop, kLiveTable + (kTableEnd + 1 - kTableInit)
	.set	kRoot, kTop + 4
	.set	sRED, -17
	.set	sLEFT, -16
	.set	sRIGHT, -12
	.set	sROOT, -8
	.set	kLambdaMacro, kLiveNil + (kLambdaMacroInit - kNilInit)
	.else
	.set	kLiveEnd, kLiveTable + (kTableEnd - kTableInit)
	.endif
	.set	kNil, kLiveNil
	.set	kEmpty, kLiveNil + oEmpty
	.set	kTrue, kLiveNil + (kTrueInit - kNilInit)
	.set	kQuote, kLiveNil + (kQuoteInit - kNilInit)
	.set	kLambda, kLiveNil + (kLambdaInit - kNilInit)
	.set	kSet, kLiveNil + (kSetInit - kNilInit)
	.set	kPop, kLiveNil + (kPopInit - kNilInit)
	.set	kFunctions, kLiveNil + (kFunctionsInit - kNilInit)
	.set	kPopRunning, kLiveNil + (kPopRunningInit - kNilInit)
	.ifdef	PAGE2
	.set	kInUse, kLiveNil + (kInUseInit - kNilInit)
	.set	kOverflow, kLiveNil + (kOverflowInit - kNilInit)
	.endif
	.set	kNoCatch, kLiveNil + (kNoCatchInit - kNilInit)
	.set	kDivZero, kLiveNil + (kDivZeroInit - kNilInit)
	.set	kNotNumber, kLiveNil + (kNotNumberInit - kNilInit)
	.set	kBadUtf8, kLiveNil + (kBadUtf8Init - kNilInit)
	.set	kTooLong, kLiveNil + (kTooLongInit - kNilInit)
// Fixed disp8 offsets from kNil, checked against k*Init at EOF.
	.set	oEmpty, 5
	.set	oTrue, 9
	.set	oQuote, 15
	.set	oLambda, 22
	.set	oPop, 87
	.ifdef	PAGE2
	.set	oLambdaMacro, 112
	.endif
// While oState is not 0, Eval gives nil and nothing is changed, so every call
// returns the ordinary way, until a catch or the top level takes it.

Lisp:	mov	$kLiveNil,%ebp
	push	%rcx
	mov	$kVTableInit,%esi
	lea	vChars(%rbp),%edi
	push	$12
	pop	%rcx
1:	xor	%eax,%eax
	lodsw
	add	$Lisp,%eax
	stosq
	loop	1b
	mov	$kLiveEnd,%eax
	stosl					# vEnd at -31(%rbp)
	lea	oTable(%rbp),%edi
	mov	$kTableEnd+1-kTableInit,%cx
	rep	movsb
	mov	%esi,%r14d			# the library, read first
	.ifdef	PAGE2
	lea	oEmpty(%rbp),%eax
	mov	%eax,kArgs-4			# $args is ()
	mov	%ebp,kIt-4
	mov	%ebp,kIdx-4
	movl	$kMain,kCtx-4
	mov	%ebp,kGlobals-4
	movl	$kMain,kMain-4
	mov	%ebp,kDict-4
	mov	%ebp,kTab-4
	mov	%ebp,kRead-4
	movl	$kRoot+4,kTop
	xor	%r15d,%r15d			# Intern creates
	.ifdef	PAGE3
	fninit					# floating point
	mov	%cs,%eax			# on the bare machine, SSE
	test	$3,%al				# is ours to turn on
	jnz	1f
	mov	%cr4,%rax
	or	$0x200,%eax			# OSFXSR
	mov	%rax,%cr4
1:
	.endif
	.endif
	pop	%rcx
	.ifdef	CHECK
	mov	%ecx,Base(%rip)
	.endif
Main:	mov	$'\r',%al
	call	*vPutChar(%rbp)
	call	Read
	push	%rax
	xchg	%eax,%esi
	call	*vEval(%rbp)
	push	%rax
	xchg	%eax,%esi
	cmpb	$ERROR,oState(%rbp)
	jb	2f
	mov	oThrown(%rbp),%esi		# an error nobody caught
	je	1f
	xchg	%esi,%eax
	call	*vFree(%rbp)				# what was thrown
	mov	$kNoCatch,%esi
1:	movb	$0,oState(%rbp)
2:	call	PrintObject
	pop	%rax
	call	*vFree(%rbp)
	pop	%rax
	call	*vFree(%rbp)
	.ifdef	CHECK
	call	Check
	.endif
	jmp	Main

// ---------------------------------------------------------------- reader

GetToken:					# -> al, token at (cx)..(di)
0:	mov	%ecx,%edi			# after every blank: a line typed
1:	mov	%bl,%al				# may end here, and Tab in the
	cmp	$' ',%al			# next one allocates cells
	jbe	2f
	stosb
	xchg	%eax,%esi
2:	call	*vAdvance(%rbp)			# al = the byte just used
	cmp	$' ',%al
	jbe	0b
	cmp	$'{',%al
	je	3f
	mov	%al,%dl
	call	Delim
	jc	3f
	mov	%bl,%dl
	call	Delim
	jnc	1b
3:	movb	$0,(%rdi)
	xchg	%esi,%eax
	ret

// Delim(dl): CF=1 iff dl is whitespace or a delimiter (' " ( )).
Delim:	cmp	$'!',%dl			# CF=1 iff <= ' '
	jb	1f
	cmp	$'"',%dl
	stc
	je	1f
	sub	$'\'',%dl
	cmp	$3,%dl				# CF=1 iff ' ( )
1:	ret

	.ifdef	PAGE2
// ------------------------------------------------------------ memory and keys

// (peek address [bytes]): the byte there, or a string of that many.
FPeek:	call	Num
	push	%rax
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	je	1f
	call	IntOf
	cmp	$STRING_MAX,%rax
	ja	2f
	pop	%rsi
	lea	SCRATCH(%rcx),%edi		# clear of the cells it makes
	push	%rdi
	push	%rcx
	mov	%eax,%ecx
	call	PeekText
	pop	%rcx
	pop	%rsi
	jmp	MakeString
1:	pop	%rax
	movzbl	(%rax),%eax
	jmp	BoxInt
2:	pop	%rax
	jmp	TooLong

// (poke address byte-or-string): put it there.
FPoke:	call	Num
	push	%rax
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	1f
	test	$1,%al
	jz	1f
	call	*vChars(%rbp)
	mov	%edi,%eax
	sub	%esi,%eax
	pop	%rdi
	push	%rcx
	mov	%eax,%ecx
	call	PokeText
	pop	%rcx
	jmp	RetT0
1:	call	IntOf
	pop	%rdi
	cmpb	$0,oState(%rbp)			# not a number: nothing
	jne	LX6
	mov	%al,(%rdi)
	jmp	RetT0

// (exit [status]), as newLISP's; (halt) is the same; (reboot).  The KERNAL
// does the work.
FExit:	xor	%eax,%eax
	test	%esi,%esi
	jns	1f
	call	Num
	cmpb	$0,oState(%rbp)			# not a number: stay
	jne	LX6
1:	jmp	Bye
FReboot:jmp	Reboot

// (read-key): the next key, once the screen shows what was poked.
FReadKey:
	call	ScreenKey
	movzbl	%al,%eax
	jmp	BoxInt

// ------------------------------------------------------------------- files

// The next argument, a string, as a NUL ended name at rsi; carry if it is
// no string.  Then the text of the file of that name.
OpenFile:
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	1f
	test	$1,%al
	jz	1f
	call	*vChars(%rbp)
	movb	$0,(%rdi)
	jmp	FileRead
1:	stc
	ret

// (read-file name): its bytes, or nil.
FReadFile:
	call	OpenFile
	jc	LX6
	call	FileDone
	lea	SCRATCH(%rcx),%edi		# clear of the cells
	push	%rdi
	push	%rcx
	mov	%edx,%ecx
	rep	movsb
	pop	%rcx
	pop	%rsi
	jmp	MakeString

// (write-file name string): its length, or nil.
FWriteFile:
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	LX6
	test	$1,%al
	jz	LX6
	push	%rsi
	call	*vChars(%rbp)
	movb	$0,(%rdi)
	mov	%esi,%edx			# the name
	pop	%rsi
	push	%rdx
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	1f
	test	$1,%al
	jz	1f
	call	Unpack2
	sub	%esi,%edi
	mov	%edi,%edx
	mov	%esi,%edi
	pop	%rsi
	call	FileWrite
	jc	LX6
	mov	%edx,%eax
	jmp	BoxInt
1:	pop	%rax
	jmp	LX6

// (load name): read and evaluate each expression of a file; the last's value.
FLoad:	call	OpenFile
	jc	LX6
	push	%rsi				# the text
	push	%r14
	push	%rbx				# the console's lookahead
	pushq	kCtx-4
	push	%rbp				# the value so far: nil
	mov	%esi,%r14d
	call	*vAdvance(%rbp)
1:	mov	%r14d,%esi			# anything but blanks left?
	mov	%bl,%al
2:	test	%al,%al
	jz	4f
	cmp	$' ',%al
	ja	3f
	lodsb
	jmp	2b
3:	pop	%rax
	call	*vFree(%rbp)
	call	Read
	push	%rax
	xchg	%eax,%esi
	call	*vEval(%rbp)
	pop	%rsi
	push	%rax
	xchg	%eax,%esi
	call	*vFree(%rbp)			# the expression
	cmpb	$0,oState(%rbp)
	je	1b
4:	pop	%rax
	pop	%rdx
	mov	%edx,kCtx-4
	pop	%rbx
	pop	%r14
	pop	%rsi
	jmp	FileDone

	.endif

// Advance: al = the lookahead byte, bl = the next one.  It comes
// from the source at r14 up to its NUL, then from the console:
// in version 2 from lines edited there, in version 1 byte by byte, echoed.
Advance:mov	(%r14),%al
	test	%al,%al
	.ifdef	PAGE2
	jnz	5f
	call	ReadLine
	jmp	Advance
5:	inc	%r14d
	.else
	jz	5f
	inc	%r14d
	jmp	6f
5:	call	RawGet
6:
	.endif
	push	%rdi
	xor	%edi,%edi
	xchg	%edi,oRun(%rbp)
	test	%al,%al
	jns	2f
	test	%edi,%edi			# collect a run of 80..FF
	jnz	1f
	lea	SCRATCH3(%rcx),%edi
1:	stosb
	mov	%edi,oRun(%rbp)
	jmp	3f
2:	test	%edi,%edi			# a run has ended: ASCII
	jz	3f				# cannot be inside a sequence
	push	%rax
	push	%rsi
	push	%rdx
	mov	%edi,%edx
	lea	SCRATCH3(%rcx),%esi
	call	Utf8
	jnc	4f
	mov	$kBadUtf8,%eax			# read on, evaluate nothing
	call	Raise
4:	pop	%rdx
	pop	%rsi
	pop	%rax
3:	pop	%rdi
	.ifndef	PAGE2
	call	*vPutChar(%rbp)			# echo; CR becomes LF
	.endif
	xchg	%eax,%ebx
	ret

GetList:call	GetToken
	cmp	$')',%al
	jne	1f
	lea	oEmpty(%rbp),%eax
	ret
1:	call	GetObject
	push	%rax
	call	GetList
	xchg	%eax,%edx
	pop	%rax
	jmp	*vCons(%rbp)

// BoxInt(rax): eax = an integer of that value.
BoxInt:	mov	%rax,%rdx
	shr	$32,%rdx
	call	*vCons(%rbp)
	btr	$31,%eax
	ret

Intern:	push	%rcx				# Intern(cx..di): eax
	sub	%ecx,%edi
	mov	%edi,%edx			# length
	lea	oTable(%rbp),%edi
1:	cmp	vEnd(%rbp),%edi			# builtins have 2 bytes before
	jb	2f				# the name; others a NUL, ended
	add	$3,%edi				# by now, and 4 of value
2:	add	$2,%edi
	pop	%rsi
	push	%rsi
	mov	%edx,%ecx
	mov	%edi,%eax
	cmpb	$0,(%rdi)
	je	3f
	repe	cmpsb
	jne	6f
	cmpb	$0x20,(%rdi)			# ends here too?
	jb	4f
6:	dec	%edi
	mov	$0x1f,%al
5:	scasb					# past the bytes of the name
	jb	5b
	dec	%edi
	jmp	1b
3:
	.ifndef	PAGE2
	mov	%ebp,-4(%rdi)			# a new symbol is nil
	rep	movsb
4:	pop	%rcx
	ret
	.else
	pop	%rcx				# ecx..edi the name again
	lea	(%rcx,%rdx),%edi
	push	%rcx
	call	TreeOf
	xchg	%eax,%edi
	push	%rdi
	call	Tree
	pop	%rdi
	mov	(%rdi),%esi			# a root is black
	test	%esi,%esi
	jz	4f
	movb	$0,sRED(%rsi)
4:	pop	%rcx
	ret

// TreeOf(cx = a name, dx = its length): eax = the link to its tree's root.
// Keeps cx, dx and di.
TreeOf:	push	%rdi
	lea	(%rcx,%rdx),%edi
	mov	%ecx,%esi
5:	inc	%esi				# a colon, not first or last
	cmp	%esi,%edi
	jbe	7f
	cmpb	$':',(%rsi)
	jne	5b
	lea	1(%rsi),%eax
	cmp	%edi,%eax
	je	7f
	push	%rdx
	mov	%esi,%edi
	call	Intern				# the context
	pop	%rdx
	cmp	$kMain,%eax
	jle	7f
	add	$sROOT,%eax
	jmp	8f
7:	mov	$kRoot,%eax
8:	pop	%rdi
	ret

// Tree(di = a link, cx = a name, dx = its length): eax = its symbol, made if
// it is not there, or 0 if only looking.  A left-leaning red-black tree.
Tree:	mov	(%rdi),%eax
	test	%eax,%eax
	jnz	1f
	test	%r15b,%r15b
	jnz	9f
	push	%rdi
	mov	kTop,%edi
	push	%rcx
	push	$-sRED				# no links yet, whatever the
	pop	%rcx				# memory held
	xor	%eax,%eax
	rep	stosb
	movb	$1,sRED(%rdi)			# a new symbol is red,
	mov	%ebp,-4(%rdi)			# and nil
	mov	%edi,%eax
	mov	(%rsp),%esi			# the name
	mov	%edx,%ecx
	rep	movsb
	pop	%rcx
	movb	$0,(%rdi)
	inc	%edi
	mov	%edi,kTop
	pop	%rdi
	mov	%eax,(%rdi)
9:	ret
1:	call	NameCmp
	je	9b				# found
	sbb	%esi,%esi			# -1 if less
	push	%rdi
	lea	sRIGHT(%rax,%rsi,4),%edi
	call	Tree
	pop	%rdi
	push	%rax
	call	Balance
	pop	%rax
	ret

// NameCmp(ax = a symbol, cx = a name, dx = its length): flags as for the
// compare of the name with the symbol's.  Keeps cx, dx and di.
NameCmp:push	%rdi
	push	%rcx
	mov	%eax,%edi
	mov	%ecx,%esi
	mov	%edx,%ecx
	repe	cmpsb
	jne	1f
	cmpb	$0,(%rdi)
	je	1f
	stc					# it is the shorter
	inc	%edi				# and ZF clear
1:	pop	%rcx
	pop	%rdi
	ret

// Balance(di = a link to h): restore the left-leaning red-black shape at h.
Balance:mov	(%rdi),%eax
	mov	sRIGHT(%rax),%esi		# a red link to the right
	call	Red
	jz	3f
	push	$sRIGHT
	pop	%rsi
	call	Rotate
3:	mov	(%rdi),%eax			# two reds to the left
	mov	sLEFT(%rax),%esi
	call	Red
	jz	4f
	mov	sLEFT(%rsi),%esi
	call	Red
	jz	4f
	push	$sLEFT
	pop	%rsi
	call	Rotate
4:	mov	(%rdi),%eax			# both red: pass it up
	mov	sRIGHT(%rax),%esi
	call	Red
	jz	5f
	mov	sLEFT(%rax),%esi
	call	Red
	jz	5f
	jmp	Flip
5:	ret

// Flip(ax = h): change the colour of h and of both its children.
Flip:	xorb	$1,sRED(%rax)
	mov	sLEFT(%rax),%esi
	xorb	$1,sRED(%rsi)
	mov	sRIGHT(%rax),%esi
	xorb	$1,sRED(%rsi)
	ret

// MoveRedLeft and MoveRedRight(di = a link to h): make h's child on that side,
// or one of its children, red, before going down to delete there.
MoveRedLeft:
	mov	(%rdi),%eax
	call	Flip
	mov	sRIGHT(%rax),%esi
	mov	sLEFT(%rsi),%esi
	call	Red
	jz	1f
	push	%rdi
	lea	sRIGHT(%rax),%edi
	push	$sLEFT
	pop	%rsi
	call	Rotate
	pop	%rdi
	push	$sRIGHT
	jmp	2f
MoveRedRight:
	mov	(%rdi),%eax
	call	Flip
	mov	sLEFT(%rax),%esi
	mov	sLEFT(%rsi),%esi
	call	Red
	jz	1f
	push	$sLEFT
2:	pop	%rsi
	call	Rotate
	mov	(%rdi),%eax
	call	Flip
1:	ret

// DelMin(di = a link to a tree): eax = its least symbol, taken out.
DelMin:	mov	(%rdi),%eax
	cmpl	$0,sLEFT(%rax)
	jne	1f
	movl	$0,(%rdi)
	ret
1:	mov	sLEFT(%rax),%esi
	call	Red
	jnz	2f
	mov	sLEFT(%rsi),%esi
	call	Red
	jnz	2f
	call	MoveRedLeft
2:	mov	(%rdi),%eax
	push	%rdi
	lea	sLEFT(%rax),%edi
	call	DelMin
	pop	%rdi
	push	%rax
	call	Balance
	pop	%rax
	ret

// Del(di = a link to a tree, cx = a symbol in it, dx = its length): take it
// out.  Symbols do not move, so its successor is linked into its place.
Del:	mov	(%rdi),%eax
	cmp	%eax,%ecx
	je	Right
	call	NameCmp
	jnc	Right
	mov	sLEFT(%rax),%esi
	call	Red
	jnz	1f
	mov	sLEFT(%rsi),%esi
	call	Red
	jnz	1f
	call	MoveRedLeft
1:	mov	(%rdi),%eax
	push	%rdi
	lea	sLEFT(%rax),%edi
	call	Del
	pop	%rdi
	jmp	Balance
Right:	mov	sLEFT(%rax),%esi
	call	Red
	jz	2f
	push	$sLEFT
	pop	%rsi
	call	Rotate
2:	mov	(%rdi),%eax
	cmp	%eax,%ecx
	jne	3f
	cmpl	$0,sRIGHT(%rax)
	jne	3f
	movl	$0,(%rdi)
	ret
3:	mov	sRIGHT(%rax),%esi
	call	Red
	jnz	4f
	mov	sLEFT(%rsi),%esi
	call	Red
	jnz	4f
	call	MoveRedRight
4:	mov	(%rdi),%eax
	push	%rdi
	cmp	%eax,%ecx
	lea	sRIGHT(%rax),%edi
	jne	5f
	call	DelMin				# the successor
	mov	(%rsp),%rdi
	mov	(%rdi),%esi
	mov	sLEFT(%rsi),%r8			# both links
	mov	%r8,sLEFT(%rax)
	mov	sRED(%rsi),%r8b
	mov	%r8b,sRED(%rax)
	mov	%eax,(%rdi)
	jmp	6f
5:	call	Del
6:	pop	%rdi
	jmp	Balance

// Red(esi = a symbol or 0): ZF set if it is not red.
Red:	test	%esi,%esi
	jz	1f
	cmpb	$0,sRED(%rsi)
1:	ret

// Rotate(di = a link to h, rsi = the offset of h's red child x): x takes h's
// place and colour, h becomes its red child.
Rotate:	push	%rdx
	mov	(%rdi),%eax
	mov	(%rax,%rsi),%edx		# x
	push	$sLEFT+sRIGHT
	pop	%r8
	sub	%rsi,%r8			# the other side
	mov	(%rdx,%r8),%r9d
	mov	%r9d,(%rax,%rsi)
	mov	%eax,(%rdx,%r8)
	mov	sRED(%rax),%r9b
	mov	%r9b,sRED(%rdx)
	movb	$1,sRED(%rax)
	mov	%edx,(%rdi)
	pop	%rdx
	ret
	.endif

	.ifdef	PAGE2
// ---------------------------------------------------------------- contexts
// A context is a symbol whose value is itself.  The symbol x of the context C
// is the symbol named "C:x"; those of MAIN have their bare names.  A name is
// resolved when it is read.

// Resolve(cx..di = a token): eax = its symbol, as read now.
Resolve:mov	%ecx,%esi
1:	inc	%esi				# a colon, not first or last
	lea	1(%rsi),%eax
	cmp	%edi,%eax
	jae	4f
	cmpb	$':',(%rsi)
	jne	1b
	lea	-4(%rsi),%eax
	cmp	%ecx,%eax
	jne	2f
	cmpl	$0x4e49414d,(%rcx)		# "MAIN:x" is x
	jne	2f
	push	%rcx
	lea	5(%rcx),%ecx
	call	Intern
	pop	%rcx
	ret
2:	push	%rdi
	mov	%esi,%edi
	call	Intern				# the context: make it one
	cmp	vEnd(%rbp),%eax
	jl	3f
	cmp	%ebp,-4(%rax)
	jne	3f
	mov	%eax,-4(%rax)
3:	pop	%rdi
	jmp	Intern
4:	cmpl	$kMain,kCtx-4			# a bare name
	je	Intern
	cmpb	$'$',(%rcx)			# a $ name is global
	je	Intern
	push	%rdi
	mov	$1,%r15b
	call	Intern				# is there one already,
	mov	$0,%r15b
	pop	%rdi
	test	%eax,%eax
	jz	5f
	call	IsGlobal			# seen everywhere?
	je	9f
5:	mov	kCtx-4,%eax
// InContext(ax = a context, cx..di = a name): eax = its symbol "ax:name".
InContext:
	push	%rcx
	mov	%edi,%edx			# the end of the name
	mov	%ecx,%esi
	lea	SCRATCH2(%rcx),%edi
	mov	%edi,%ecx
	push	%rsi
	mov	%eax,%esi
6:	lodsb
	cmp	$0x20,%al
	jb	7f
	stosb
	jmp	6b
7:	mov	$':',%al
	stosb
	pop	%rsi
8:	movsb
	cmp	%edx,%esi
	jb	8b
	call	Intern
	pop	%rcx
9:	ret

// IsGlobal(ax = a symbol): ZF set if every context sees it: a builtin, one of
// the interpreter's, a context or a name given to global.  Clobbers dx.
IsGlobal:
	cmp	$kMain,%eax
	jle	2f
	cmp	-4(%rax),%eax
	je	3f
	mov	kGlobals-4,%edx
1:	test	%edx,%edx
	jns	4f
	cmp	%eax,(%rdx)
	je	3f
	mov	4(%rdx),%edx
	jmp	1b
2:	cmp	%eax,%eax
3:	ret
4:	test	%ebp,%ebp
	ret

// PrintPrefix(si = a symbol about to be printed): outside MAIN, leave out the
// current context's "C:", and mark MAIN's own with "MAIN:".
PrintPrefix:
	cmpl	$kMain,kCtx-4
	je	7f
	push	%rax
	push	%rdx
	push	%rdi
	mov	kCtx-4,%edx
	mov	%esi,%edi
1:	mov	(%rdx),%al
	cmp	$0x20,%al
	jb	2f
	cmp	%al,(%rdi)
	jne	3f
	inc	%edx
	inc	%edi
	jmp	1b
2:	cmpb	$':',(%rdi)
	jne	3f
	lea	1(%rdi),%esi
	jmp	6f
3:	mov	%esi,%eax
	call	IsGlobal
	je	6f
	mov	%esi,%edi
4:	mov	(%rdi),%al			# another context's: as is
	inc	%edi
	cmp	$':',%al
	je	6f
	cmp	$0x20,%al
	jae	4b
	mov	$kMain,%edi
5:	mov	(%rdi),%al
	call	*vPutChar(%rbp)
	inc	%edi
	cmpb	$0x20,(%rdi)
	jae	5b
	mov	$':',%al
	call	*vPutChar(%rbp)
6:	pop	%rdi
	pop	%rdx
	pop	%rax
7:	ret

// (context), (context 'C), (context C): change to C, or say where we are.
FContext:
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	je	3f
	test	%eax,%eax
	jns	1f
	call	*vEvalAx(%rbp)			# 'C
	test	%eax,%eax
	jns	1f
	call	*vFree(%rbp)
	jmp	3f
1:	cmp	vEnd(%rbp),%eax			# signed: not a builtin or
	jl	3f				# a boxed value
	mov	-4(%rax),%edx
	cmp	%ebp,%edx
	je	2f
	cmp	vEnd(%rbp),%edx			# a variable holding one
	jl	3f
	cmp	-4(%rdx),%edx
	jne	3f
	mov	%edx,%eax
2:	mov	%eax,-4(%rax)
	mov	%eax,kCtx-4
3:	mov	kCtx-4,%eax
	ret

// (context? x)
FContextP:
	call	*vNext(%rbp)
	cmp	vEnd(%rbp),%eax
	jl	1f
	cmp	-4(%rax),%eax
	je	RetT0
1:	mov	%ebp,%eax
	ret

// (global 'a 'b ...): the last symbol given.  What is no user symbol is left.
FGlobal:mov	%ebp,%eax
1:	test	%esi,%esi
	jns	3f
	push	%rax
	call	*vNext(%rbp)			# borrowed
	cmp	vEnd(%rbp),%eax
	jl	2f
	push	%rax
	mov	kGlobals-4,%edx
	call	*vCons(%rbp)
	mov	%eax,kGlobals-4
	pop	%rax
	add	$8,%rsp
	jmp	1b
2:	pop	%rax
	jmp	1b
3:	ret

// (sym string [context]): the symbol of that name; nil for an empty or long
// one, or one with control characters.
FSym:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	3f
	test	$1,%al
	jz	3f
	push	%rsi
	mov	%ecx,%edi
	call	Unpack
	pop	%rsi
	mov	%edi,%eax
	sub	%ecx,%eax
	dec	%eax
	cmp	$254,%eax
	ja	3f
	mov	%ecx,%edx
1:	cmpb	$0x20,(%rdx)
	jb	3f
	inc	%edx
	cmp	%edi,%edx
	jb	1b
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	je	Resolve
	cmp	vEnd(%rbp),%eax
	jl	3f
	cmp	-4(%rax),%eax
	jne	3f
	cmp	$kMain,%eax
	je	Intern
	jmp	InContext
3:	mov	%ebp,%eax
	ret

// Remove(ax = a symbol made at run time): take it out of its tree, if it is
// there.  Its room is not used again, so what still holds it does no harm.
Remove:	push	%rsi
	push	%rcx				# the top of the cells
	mov	%eax,%ecx			# the symbol, as a name
	mov	%eax,%edi
1:	inc	%edi
	cmpb	$0,(%rdi)
	jne	1b
	mov	%edi,%edx
	sub	%ecx,%edx			# its length
	call	TreeOf
	xchg	%eax,%edi
	mov	$1,%r15b			# only looking
	push	%rdi
	call	Tree
	pop	%rdi
	xor	%r15d,%r15d
	cmp	%eax,%ecx			# is it there?
	jne	4f
2:	mov	(%rdi),%eax
	mov	sLEFT(%rax),%esi
	call	Red
	jnz	3f
	mov	sRIGHT(%rax),%esi
	call	Red
	jnz	3f
	movb	$1,sRED(%rax)
3:	call	Del
	mov	(%rdi),%esi
	test	%esi,%esi
	jz	4f
	movb	$0,sRED(%rsi)
4:	pop	%rcx
	pop	%rsi
	ret

// Refs(r10 = a symbol): r12 counts the places that hold it; with r11b set
// each of them is made nil.
Refs:	xor	%r12d,%r12d
	push	%rsi
	mov	$kLiveEnd+1,%esi		# the interpreter's own symbols
1:	add	$4,%esi
	cmp	$kTop,%esi			# past the table
	jae	3f
	call	Value
	jmp	1b
3:	mov	$kRoot+4,%esi			# and those made since
4:	cmp	kTop,%esi
	jae	6f
	add	$-sRED,%esi
	call	Value
	jmp	4b
6:	pop	%rsi
	ret
// Value(si = a symbol): Scan its value; si = past its name.
Value:	lea	-4(%rsi),%edi
	call	Scan
1:	lodsb
	test	%al,%al
	jnz	1b
	ret
// Scan(di = where a value is): that value and all in it.
Scan:	mov	(%rdi),%eax
	cmp	%r10d,%eax
	jne	1f
	inc	%r12d
	test	%r11b,%r11b
	jz	1f
	mov	%ebp,(%rdi)
1:	test	%eax,%eax
	jns	2f
	push	%rax
	xchg	%eax,%edi
	call	Scan				# the car
	pop	%rdi
	add	$4,%edi
	jmp	Scan
2:	ret

// (delete symbol [flag]), as newLISP's: with no flag what held it holds nil,
// with true it stays if anything does, with nil nothing is looked for.  A
// context loses its symbols first and stays as a plain symbol.
FDelete:call	*vNext(%rbp)
	cmp	$kMain,%eax			# signed: boxed values too
	jle	8f
	cmp	kCtx-4,%eax
	je	8f
	xchg	%eax,%r10d
	mov	$1,%r11b			# r11b: change what holds it
	test	%esi,%esi
	jns	2f
	xor	%r11d,%r11d
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	je	2f
	call	Refs				# true: only if nothing does
	test	%r12d,%r12d
	jnz	8f
2:	cmp	-4(%r10),%r10d
	jne	4f
5:	mov	sROOT(%r10),%eax		# a context: empty it,
	test	%eax,%eax
	jnz	6f
	movl	%ebp,-4(%r10)			# then it is a plain symbol
	jmp	RetT0
6:	push	%r10
	xchg	%eax,%r10d
	call	Forget
	pop	%r10
	cmpb	$0,oState(%rbp)
	je	5b
8:	mov	%ebp,%eax
	ret
4:	call	Quiet
	jmp	RetT0
// Forget(r10 = a symbol): all that held it hold nil, and it is gone.
Forget:	mov	$1,%r11b
Quiet:	call	InUse
	jc	2f
	call	Refs
Gone:	mov	-4(%r10),%eax
	mov	%ebp,-4(%r10)
	call	*vFree(%rbp)
	mov	%r10d,%eax
	jmp	Remove
2:	ret

// InUse(r10 = a symbol): CF set, after an error, if a call or a let has it
// bound or its function is running.  (newLISP crashes on these.)
InUse:	mov	-4(%r10),%eax
	mov	oFrames(%rbp),%rdi
1:	test	%rdi,%rdi
	jz	9f				# CF clear
	test	%eax,%eax
	jns	2f
	cmp	%eax,8(%rdi)
	je	8f
2:	cmpq	$0,24(%rdi)			# a frame for arguments only
	je	5f
	mov	48(%rdi),%edx
3:	test	%edx,%edx
	jns	5f
	cmp	%r10d,(%rdx)
	je	8f
	mov	4(%rdx),%edx
	mov	4(%rdx),%edx
	jmp	3b
5:	mov	(%rdi),%rdi
	jmp	1b
8:	mov	$kInUse,%eax
	call	Raise
	stc
9:	ret

// ($symbols context): its symbols, sorted.  MAIN's: details tbd.
FSymbols:
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jne	1f
	mov	kCtx-4,%eax
1:	lea	oEmpty(%rbp),%edx		# the result
	cmp	$kMain,%eax			# signed: boxed values too
	je	3f
	jl	2f
	mov	sROOT(%rax),%eax
	call	Walk
2:	mov	%edx,%eax
	ret
3:	mov	kRoot,%eax			# MAIN: its symbols, and the
	call	Walk				# builtins
	mov	$kLiveNil-2,%esi
4:	add	$2,%esi				# past a handler
	cmp	$kPopRunning,%esi		# the messages start here
	jae	2b
	mov	%esi,%eax
	cmp	$kLambda,%esi			# neither: a list headed by one
	je	5f				# is a function
	cmp	$kLambdaMacro,%esi
	je	5f
	call	*vCons(%rbp)
	mov	%eax,%edx
5:	inc	%esi
	cmpb	$0x20,(%rsi)
	jae	5b
	jmp	4b
// Walk(ax = a tree): its symbols consed on dx, greatest first.
Walk:	test	%eax,%eax
	jz	1f
	push	%rax
	mov	sRIGHT(%rax),%eax
	call	Walk
	mov	(%rsp),%eax
	call	*vCons(%rbp)
	mov	%eax,%edx
	pop	%rax
	mov	sLEFT(%rax),%eax
	jmp	Walk
1:	ret
	.endif

Read:	call	GetToken
GetObject:					# GetObject(al): eax
	cmp	$'(',%al
	je	GetList
	cmp	$'"',%al
	je	ReadString
	cmp	$'{',%al
	je	ReadBraces
	cmp	$'\'',%al
	jne	1f
	call	Read
	lea	oEmpty(%rbp),%edx
	call	*vCons(%rbp)
	xchg	%eax,%edx
	lea	oQuote(%rbp),%eax
	jmp	*vCons(%rbp)
1:	mov	%ecx,%esi			# the token: a number?
	call	ParseNum
	jnc	BoxInt
	.ifdef	PAGE3
	push	%rdi				# a float, "+1", or a name
	mov	%ecx,%esi
	call	ParseF
	pop	%rdi
	jc	Resolve
	cmpb	$0,(%rsi)			# all of it?
	jne	2f
	test	%r11b,%r11b			# with a point or exponent?
	jnz	PopFloat
	call	Truncate
	jmp	BoxInt
2:	fstp	%st(0)
	jmp	Resolve
	.else
	.ifdef	PAGE2
	jmp	Resolve
	.else
	jmp	Intern
	.endif
	.endif

// {raw text}, in which braces nest.
ReadBraces:
	.ifdef	PAGE2
	movb	$1,oInString(%rbp)
	.endif
	xor	%eax,%eax
	call	*vChars(%rbp)
	push	$1
	pop	%rdx
1:	call	*vAdvance(%rbp)
	cmp	$'{',%al
	jne	2f
	inc	%edx
2:	cmp	$'}',%al
	jne	3f
	dec	%edx
	jz	MakeString
3:	stosb
	jmp	1b

// MakeString(si, di): eax = a string of the bytes from si up to di.
MakeString:
	.ifdef	PAGE2
	movb	$0,oInString(%rbp)
	.endif
	andl	$0,(%rdi)
	sub	%esi,%edi
	cmp	$STRING_MAX,%edi
	ja	TooLong
	push	%rdi				# the length
	xor	%eax,%eax
	dec	%edi
	js	2f
	and	$-4,%edi
1:	mov	(%rsi,%rdi),%edx
	push	%rdi
	call	*vCons(%rbp)
	pop	%rdi
	sub	$4,%edi
	jns	1b
2:	pop	%rdx
	call	*vCons(%rbp)
	btr	$31,%eax
	inc	%eax
	ret
TooLong:mov	$kTooLong,%eax
	jmp	Raise

ReadString:
	.ifdef	PAGE2
	movb	$1,oInString(%rbp)
	.endif
	call	*vChars(%rbp)
1:	call	*vAdvance(%rbp)
	cmp	$'"',%al
	je	MakeString
	cmp	$'\\',%al
	jne	2f
	call	*vAdvance(%rbp)
	cmp	$'u',%al
	je	5f
	cmp	$'x',%al
	je	4f
	mov	%al,%dl
	sub	$'0',%dl
	cmp	$9,%dl
	jbe	3f
	push	%rsi				# a named escape, else the
	mov	$kEscapes,%esi			# character itself
	xchg	%eax,%edx
6:	lodsw
	test	%al,%al
	je	7f
	cmp	%al,%dl
	jne	6b
	mov	%ah,%dl
7:	xchg	%edx,%eax
	pop	%rsi
2:	stosb
	jmp	1b
3:	movzbl	%dl,%edx			# \ddd
	mov	$0x020a,%ax			# two more digits, base 10
	jmp	8f
4:	xor	%edx,%edx			# \xhh
	mov	$0x0210,%ax
8:	call	Digits
	xchg	%edx,%eax
	jmp	2b
5:	xor	%edx,%edx			# \uhhhh, as UTF-8
	mov	$0x0410,%ax
	call	Digits
	mov	%edx,%eax
	cmp	$0x7f,%edx
	jbe	2b
	cmp	$8,%dh
	jb	9f
	shr	$12,%eax
	or	$0xe0,%al
	stosb
	mov	%edx,%eax
	shr	$6,%eax
	and	$0x3f,%al
	or	$0x80,%al
	jmp	10f
9:	shr	$6,%eax
	or	$0xc0,%al
10:	stosb
	xchg	%edx,%eax
	and	$0x3f,%al
	or	$0x80,%al
	jmp	2b

// Digits(ah = how many, al = base, dx = those already read): dx = the value.
Digits:	push	%rsi
	push	%rdi
	movzbl	%al,%edi
	movzbl	%ah,%esi
2:	imul	%edi,%edx
	call	*vAdvance(%rbp)
	sub	$'0',%al
	cmp	$9,%al
	jbe	1f
	or	$0x20,%al
	sub	$'a'-'0'-10,%al
1:	movzbl	%al,%eax
	add	%eax,%edx
	dec	%esi
	jnz	2b
	pop	%rdi
	pop	%rsi
	ret

// ParseNum(si = a string): rax = its value, CF set if it is not an integer.
ParseNum:
	push	%rdi
	mov	%esi,%edi
	xor	%eax,%eax
	cmpb	$'-',(%rsi)
	jne	1f
	inc	%esi
1:	movzbl	(%rsi),%edx			# at least one digit
	inc	%esi
	sub	$'0',%edx
	cmp	$9,%edx
	ja	3f
	imul	$10,%rax,%rax
	add	%rdx,%rax
	cmpb	$0,(%rsi)
	jne	1b
	cmpb	$'-',(%rdi)			# no carry: digits are above '-'
	jne	2f
	neg	%rax
	clc
2:	pop	%rdi
	ret
3:	stc
	pop	%rdi
	ret

// ---------------------------------------------------------------- printer

// Display(ax): as print shows it, a string without quotes.
Display:mov	%eax,%esi
	cmp	%ebp,%eax
	jae	PrintObject
	test	$1,%al
	jz	PrintObject
	call	Unpack2
1:	cmp	%edi,%esi
	je	2f
	lodsb
	call	*vPutChar(%rbp)
	jmp	1b
2:	ret

PrintObject:					# PrintObject(si)
	test	%esi,%esi
	js	PrintList
	cmp	%ebp,%esi			# a boxed value is below
	jb	PrintBox
	.ifdef	PAGE2
	call	PrintPrefix
	.endif
1:	lodsb
	cmp	$0x20,%al
	jb	2f
	call	*vPutChar(%rbp)
	jmp	1b
2:	ret

PrintList:
	mov	$'(',%al
1:	call	*vPutChar(%rbp)
	call	*vNext(%rbp)
	push	%rsi
	xchg	%eax,%esi
	call	PrintObject
	pop	%rsi
	mov	$' ',%al
	test	%esi,%esi
	js	1b
	mov	$')',%al
	jmp	*vPutChar(%rbp)

PrintBox:
	xchg	%esi,%eax
	test	$1,%al
	jnz	PrintQuoted
	.ifdef	PAGE3
	test	$2,%al
	jnz	PrintFloat
	.endif
	call	IntOf
	test	%rax,%rax
	jns	1f
	push	%rax
	mov	$'-',%al
	call	*vPutChar(%rbp)
	pop	%rax
	neg	%rax
PrintUInt:
1:	push	$10
	pop	%rdi
2:	xor	%edx,%edx
	div	%rdi
	push	%rdx
	test	%rax,%rax
	jz	3f
	call	2b
3:	pop	%rax
	add	$'0',%al
	jmp	*vPutChar(%rbp)

PrintQuoted:
	call	Unpack2
	mov	$'"',%al
	call	*vPutChar(%rbp)
1:	cmp	%edi,%esi
	je	5f
	lodsb
	xchg	%eax,%edx
	push	%rsi
	mov	$kEscapes,%esi
6:	lodsw
	test	%al,%al
	je	7f
	cmp	%ah,%dl
	jne	6b
	xchg	%eax,%edx
	pop	%rsi
	jmp	3f
7:	pop	%rsi
	xchg	%edx,%eax
	cmp	$32,%al
	jae	4f
	xchg	%edx,%eax
3:	mov	$'\\',%al
	call	*vPutChar(%rbp)
	xchg	%edx,%eax
	cmp	$32,%al
	jae	4f
	xor	%ah,%ah				# \0dd
	mov	$10,%dl
	div	%dl
	add	$0x3030,%ax
	xchg	%eax,%edx
	mov	$'0',%al
	call	*vPutChar(%rbp)
	mov	%dl,%al
	call	*vPutChar(%rbp)
	mov	%dh,%al
4:	call	*vPutChar(%rbp)
	jmp	1b
5:	mov	$'"',%al
	jmp	*vPutChar(%rbp)

// ---------------------------------------------------------------- strings
// A string is a chain of cells: the first holds the next one's address and the
// length, the others the next one's address and four bytes.  Its value is the first cell's address with the
// sign bit off and bit 0 on; an integer's is its cell with the sign bit off.

// Chars(ax): si and di around the string's bytes, none if not a string.
Chars:	lea	SCRATCH(%rcx),%edi
	mov	%edi,%esi
	test	$1,%al
	jz	1f
	cmp	%ebp,%eax
	jb	Unpack
CharRet:
1:	ret

// Unpack2(ax): si and di around a string's bytes, in the second buffer.
Unpack2:lea	SCRATCH2(%rcx),%edi
	mov	%edi,%esi
// Unpack(ax, di): the string's bytes to di, leaving di after them.
Unpack:	bts	$31,%eax
	dec	%eax
	mov	4(%rax),%edx
	add	%edi,%edx
	push	%rdx				# where they end
1:	mov	(%rax),%edx
	test	%edx,%edx
	jns	2f
	mov	4(%rdx),%eax
	stosl
	xchg	%edx,%eax
	jmp	1b
2:	pop	%rdi
	ret

PutChar:push	%rdi
	mov	oOut(%rbp),%edi
	test	%edi,%edi
	jz	2f
	stosb
	sub	%ecx,%edi			# stop at one byte too many:
	cmp	$SCRATCH+STRING_MAX+1,%edi	# MakeString refuses it
	ja	3f
	add	%ecx,%edi
	mov	%edi,oOut(%rbp)
3:
	pop	%rdi
	ret
2:	pop	%rdi
	.ifdef	PAGE2
	cmp	$kEnd-1,%r14d			# nothing shows while the
	jb	CharRet				# library is read
	.else
	cmpb	$0,(%r14)			# nothing shows while the
	jnz	CharRet				# library is read
	.endif
	cmp	$'\r',%al
	jne	1f
	.ifdef	PAGE2
	call	ConPut				# into the screen too
	mov	$'\n',%al
1:	jmp	ConPut
	.else
	call	RawPut
	mov	$'\n',%al
1:	jmp	RawPut
	.endif

// ---------------------------------------------------------------- memory

Cons:	mov	oFree(%rbp),%edi		# Cons(ax, dx): eax
	test	%edi,%edi
	jz	1f
	xchg	%eax,(%rdi)			# car in, next free out
	mov	%eax,oFree(%rbp)
	jmp	2f
1:	mov	%ecx,%edi
	add	$8,%ecx
	mov	%eax,(%rdi)
2:	mov	%edx,4(%rdi)
	xchg	%edi,%eax
	ret

Free:	test	%eax,%eax			# Free(ax); clobbers ax dx di
	jns	FreeBox
	xchg	%eax,%edi
	mov	4(%rdi),%eax
	push	%rax				# the cdr
	mov	oFree(%rbp),%eax
	xchg	%eax,(%rdi)			# link; ax = the car
	mov	%edi,oFree(%rbp)
	call	*vFree(%rbp)
	pop	%rax
	jmp	*vFree(%rbp)
FreeBox:cmp	%ebp,%eax
	jae	3f				# a symbol
	bts	$31,%eax
	.ifdef	PAGE3
	and	$~2,%al				# a float's tag
	.endif
	btr	$0,%eax
	jc	2f
	andl	$0,(%rax)			# one cell
2:	xchg	%eax,%edi
	mov	oFree(%rbp),%edx
	xchg	%edx,(%rdi)
	mov	%edi,oFree(%rbp)
	xchg	%edx,%eax
	test	%eax,%eax
	js	2b
3:	ret

// EvalNext(si): ax = the value of the car, si = the cdr.
// EvalAx(ax): the value of ax, keeping si.
EvalNext:
	call	*vNext(%rbp)
EvalAx:	push	%rsi
	xchg	%eax,%esi
	call	*vEval(%rbp)
	pop	%rsi
	ret

// Next(si): ax = the car or nil, si = the cdr.  The cell keeps its car.
Next:	mov	%ebp,%eax
	test	%esi,%esi
	jns	2f
	mov	(%rsi),%eax
1:	mov	4(%rsi),%esi
2:	ret

// Take(si): as Next, but the car moves to the caller and the cell gets nil.
Take:	mov	%ebp,%eax
	test	%esi,%esi
	jns	2b
	xchg	%eax,(%rsi)
	jmp	1b

// Copy(ax): eax
Copy:	test	%eax,%eax
	jns	CopyBox
	mov	(%rax),%edx
	mov	4(%rax),%eax
	push	%rdx
	call	*vCopy(%rbp)			# the cdr
	pop	%rdx
	push	%rax
	xchg	%eax,%edx
	call	*vCopy(%rbp)			# the car
	pop	%rdx
	jmp	*vCons(%rbp)

// ---------------------------------------------------------------- evaluator
// Eval makes an activation on the stack and calls Step.  A tail expression is
// run by jumping to Step or Body in the same activation, so tail calls grow
// neither the stack nor, for names already bound here, the saved bindings.
//	 0 previous frame	Frames is the innermost
//	 8 function		being run
//	16 to free		code no symbol holds, kept while it may run
//	24 expression		given to Eval
//	32 element		the body element being run in its place
//	40 cursor		the cell of that element, to find any after it
//	44 discarded		1: nothing will read the value, so push need
//				not copy its list (PAGE2)
//	48 saves		(symbol old symbol old ...)
// A frame made while arguments are evaluated has only the first five.

RetNil0:mov	%ebp,%eax
	ret

Eval:	cmpb	$0,oState(%rbp)			# Eval(si): eax, owned
	jne	RetNil0
	test	%esi,%esi
	jns	Step				# a symbol needs no frame
	.ifdef	PAGE2
	xor	%edi,%edi
EvalFlag:
	push	%rbp
	push	%rdi
	.else
	push	%rbp
	push	$0
	.endif
	push	$0
	push	%rsi
	push	%rbp
	push	$0
	pushq	oFrames(%rbp)
	mov	%rsp,oFrames(%rbp)
	call	Step
1:	mov	40(%rsp),%esi
	test	%esi,%esi
	jns	2f
	mov	4(%rsi),%esi			# was the body added to?
	test	%esi,%esi
	jns	2f
	call	*vFree(%rbp)
	call	Body
	jmp	1b
2:	push	%rax				# the value
	mov	56(%rsp),%esi
3:	test	%esi,%esi			# restore the bindings
	jns	4f
	call	*vTake(%rbp)
	xchg	%eax,%edi			# symbol
	call	*vTake(%rbp)			# old value
	xchg	%eax,-4(%rdi)
	call	*vFree(%rbp)
	jmp	3b
4:	mov	56(%rsp),%eax
	call	*vFree(%rbp)
	mov	24(%rsp),%eax
	call	*vFree(%rbp)
	pop	%rax
	popq	oFrames(%rbp)
	add	$48,%rsp
	ret

	.ifdef	PAGE2
// EvalDrop(si): Eval, the value to be thrown away.  DropAx(ax) is EvalAx.
DropAx:	push	%rsi
	xchg	%eax,%esi
	call	EvalDrop
	pop	%rsi
	ret
EvalDrop:
	cmpb	$0,oState(%rbp)
	jne	RetNil0
	test	%esi,%esi
	jns	Step
	push	$1
	pop	%rdi
	shl	$32,%rdi
	jmp	EvalFlag

// A discarded push gives not a copy of its list but this mark, a symbol no
// program can write, holding the list's name.  Settle(ax): where the value is
// wanted after all, the list.
Settle:	cmp	$kLazy,%eax
	jne	1f
	mov	kLazy-4,%eax
	mov	-4(%rax),%eax
	jmp	*vCopy(%rbp)
1:	ret
	.endif

CopyBox:cmp	%ebp,%eax
	jae	2f				# a symbol
	test	$1,%al
	jnz	1f
	.ifdef	PAGE3
	test	$2,%al
	jz	3f
	call	ToDouble
	jmp	BoxFloat
3:
	.endif
	call	IntOf
	jmp	BoxInt
1:	push	%rsi
	call	*vChars(%rbp)
	call	MakeString
	pop	%rsi
2:
LX1:	ret

Step:	mov	%esi,%eax			# Step(si): eax
	test	%esi,%esi
	js	1f
	cmp	%ebp,%eax
	jb	CopyBox
	cmp	vEnd(%rbp),%eax			# builtins are themselves
	jb	LX1
	mov	-4(%rax),%eax
	jmp	*vCopy(%rbp)
1:	lodsl					# ax = the head
	mov	(%rsi),%esi			# si = the arguments
	cmp	vEnd(%rbp),%eax			# signed: a user's symbol,
	jl	2f
	mov	-4(%rax),%edi			# holding a list, is a function
	test	%edi,%edi			# that runs where it is
	jns	2f
	xchg	%edi,%eax
	mov	%ebp,%edx			# nothing to free after
	jmp	Call
2:	call	*vEvalAx(%rbp)
	cmp	%ebp,%eax			# a number is no function
	jb	4f
	cmp	$kFunctions,%eax		# unsigned: cells are above
	jb	Dispatch			# a special form
4:
	mov	%eax,%edx			# ours to free after
// Call(function ax, arguments si, to free dx)
Call:	push	$0
	push	$0
	push	%rdx
	push	%rax
	pushq	oFrames(%rbp)
	mov	%rsp,oFrames(%rbp)
	.ifdef	PAGE2
	call	Values
	.else
	call	Evlis
	.endif
	xchg	%eax,%esi			# the argument values
	popq	oFrames(%rbp)
	pop	%rax				# the function
	pop	%rdx
	add	$16,%rsp
	cmpb	$0,oState(%rbp)
	jne	Drop
// Invoke(function ax, values si, to free dx)
Invoke:	test	%eax,%eax
	js	Lambda
	cmp	%ebp,%eax
	jb	Drop
	cmp	vEnd(%rbp),%eax
	jl	1f
	.ifdef	PAGE2
	cmp	-4(%rax),%eax			# a context holds itself
	je	Dict
	.endif
	mov	-4(%rax),%eax			# a function's name
	test	%eax,%eax
	js	Lambda
	jmp	Drop				# not a function
1:	push	%rsi
	push	%rdx
	cmp	$kSet,%eax			# apply's values, not code
	jne	3f
	call	FSetV
	jmp	4f
3:	call	Dispatch
4:	pop	%rdx
	pop	%rsi
	push	%rax
5:	call	2f
	pop	%rax
LX2:	ret
Drop:	push	%rbp				# nil is the result
	jmp	5b
2:	push	%rdx
	xchg	%esi,%eax
	call	*vFree(%rbp)			# the values
	pop	%rax
	jmp	*vFree(%rbp)

	.ifdef	PAGE2
// A context called: run $dict with it before the values.
Dict:	push	%rdx
	mov	%esi,%edx
	call	*vCons(%rbp)
	xchg	%eax,%esi
	pop	%rdx
	mov	kDict-4,%eax
	test	%eax,%eax
	js	Lambda
	jmp	Drop
	.endif

Dispatch:
	movzwl	-2(%rax),%edx			# the two bytes before the name
	xchg	%dl,%dh
	add	$Lisp,%edx
	jmp	*%rdx

FApply:	call	*vEvalNext(%rbp)
	push	%rax				# the function
	call	*vEvalNext(%rbp)
	xchg	%eax,%esi			# its arguments
	pop	%rax
	mov	%eax,%edx
	jmp	Invoke

// A call of a list.  The activation takes it over: what it held to free can
// no longer be run.
Lambda:	push	%rax				# the function
	push	%rsi				# the values
	mov	oFrames(%rbp),%rdi
	mov	%eax,8(%rdi)
	andl	$0,40(%rdi)
	xchg	%edx,16(%rdi)
	xchg	%edx,%eax
	call	*vFree(%rbp)
	pop	%rdx				# the values
	pop	%rsi				# the function
	call	*vNext(%rbp)				# "lambda"
	call	*vNext(%rbp)				# ax = params, si = body
	push	%rsi
	push	%rdx
	xchg	%eax,%edi
	mov	%edx,%esi
	call	Bind
	.ifdef	PAGE2
	call	BindArgs			# si = what is left
	.endif
	pop	%rax
	call	*vFree(%rbp)				# the list of values
	pop	%rsi
// Body(si): run a list of expressions, the last in this activation.
Body:	mov	%ebp,%eax
	test	%esi,%esi
	jns	LX2
1:	mov	4(%rsi),%eax
	test	%eax,%eax
	jns	2f
	mov	(%rsi),%eax			# si stays at the cell
	.ifdef	PAGE2
	call	DropAx
	.else
	call	*vEvalAx(%rbp)
	.endif
	mov	4(%rsi),%esi			# the next one is read after
	test	%esi,%esi
	.ifdef	PAGE2
	jns	Settle				# it became the last
	.else
	jns	LX2				# it became the last
	.endif
	call	*vFree(%rbp)
	jmp	1b
2:	mov	oFrames(%rbp),%rdi
	mov	%esi,40(%rdi)
	mov	(%rsi),%esi
	mov	%esi,32(%rdi)
	jmp	Step

FLet:	call	*vNext(%rbp)			# (let ((a x) ...) body...)
	push	%rsi				# (let (a x ...) body...)
	xchg	%eax,%esi
	call	LetSplit			# ax = names, dx = values
	push	%rax
	push	%rdx
	xchg	%eax,%edi
	mov	%edx,%esi
	call	Bind
	pop	%rax
	call	*vFree(%rbp)
	pop	%rax
	call	*vFree(%rbp)
	pop	%rsi				# the body
	jmp	Body

// Bind(params di, values si): the values move into the symbols, and the old
// ones into the activation, once for each symbol.
Bind:	test	%edi,%edi
	jns	6f
	mov	(%rdi),%eax			# the parameter
	mov	4(%rdi),%edi
	push	%rdi
	push	%rax
	call	*vTake(%rbp)				# its value
	pop	%rdi
	cmp	vEnd(%rbp),%edi			# signed: not a builtin,
	jg	1f				# not a list
	call	*vFree(%rbp)
	jmp	4f
	.ifdef	PAGE2
// BindOne(symbol di, value ax): bind it in this activation.
BindOne:push	%rbp				# no parameters follow
	jmp	BindSym
	.endif
BindSym:
1:	mov	oFrames(%rbp),%rdx
	mov	48(%rdx),%edx
	push	%rdx
2:	test	%edx,%edx			# saved here already?
	jns	3f
	cmp	%edi,(%rdx)
	je	5f
	mov	4(%rdx),%edx
	mov	4(%rdx),%edx
	jmp	2b
3:	pop	%rdx
	push	%rdi
	xchg	%eax,-4(%rdi)
	call	*vCons(%rbp)			# (old . saves)
	xchg	%eax,%edx
	pop	%rax
	call	*vCons(%rbp)			# (symbol old . saves)
	mov	oFrames(%rbp),%rdx
	mov	%eax,48(%rdx)
	jmp	4f
5:	pop	%rdx
	xchg	%eax,-4(%rdi)
	call	Retire				# may be the running function
4:	pop	%rdi
	jmp	Bind
6:	ret

Evlis:	lea	oEmpty(%rbp),%eax		# Evlis(si): eax, owned
	test	%esi,%esi
	jns	LX3
	call	*vEvalNext(%rbp)
	push	%rax
	call	Evlis
	xchg	%eax,%edx
	pop	%rax
	jmp	*vCons(%rbp)

	.ifdef	PAGE2
// Values(function ax, arguments si): eax = what the parameters get: a copy
// of the arguments for a lambda-macro, else their values.
Values:	test	%eax,%eax
	jns	Evlis
	cmpl	$kLambdaMacro,(%rax)
	jne	Evlis
	xchg	%esi,%eax
	jmp	*vCopy(%rbp)

// BindArgs(si): bind $args to a copy of the values no parameter took.
BindArgs:
	xchg	%esi,%eax
	call	*vCopy(%rbp)
	cmp	$kEmpty,%eax
	jne	1f
	cmpl	$kEmpty,kArgs-4			# () already: nothing to save
	je	2f
1:	push	%rbp				# no parameters follow
	mov	$kArgs,%edi
	jmp	BindSym
2:	ret

// (args) and (args i): $args, or its element i, from the end if negative;
// nil past either end or on error.
FArgs:	test	%esi,%esi
	js	1f
	mov	kArgs-4,%eax
	jmp	*vCopy(%rbp)
1:	call	Num
	cmpb	$0,oState(%rbp)
	jne	2f
	xchg	%eax,%edx
	mov	$kArgs-4,%edi
	mov	(%rdi),%eax
	test	%edx,%edx
	jns	4f
	xor	%esi,%esi			# count length
3:	test	%eax,%eax
	jns	35f
	inc	%esi
	mov	4(%rax),%eax
	jmp	3b
35:	add	%esi,%edx
	js	2f				# past the front
	mov	(%rdi),%eax
4:	test	%eax,%eax
	jns	2f				# past the end
	test	%edx,%edx
	jz	5f
	mov	4(%rax),%eax
	dec	%edx
	jmp	4b
5:	mov	(%rax),%eax
	jmp	*vCopy(%rbp)
2:	mov	%ebp,%eax
	ret

	.endif
// Falsy(ax): below or equal if ax is nil or (), above if anything else.
Falsy:	push	%rax
	sub	%ebp,%eax
	cmp	$oEmpty,%eax
	pop	%rax
	ret

// Retire(ax): free a value a symbol no longer holds, unless a frame is running
// it: then the outermost such frame frees it.
Retire:	xor	%edx,%edx
	mov	oFrames(%rbp),%rdi
1:	test	%rdi,%rdi
	jz	3f
	cmp	%eax,8(%rdi)
	jne	2f
	push	%rdi
	pop	%rdx
2:	mov	(%rdi),%rdi
	jmp	1b
3:	test	%rdx,%rdx
	jnz	1f
	jmp	*vFree(%rbp)
1:	push	%rdx
	mov	16(%rdx),%edx
	call	*vCons(%rbp)
	pop	%rdx
	mov	%eax,16(%rdx)
LX3:	ret

// Assign(symbol di, value ax): eax = a copy of the value, which the symbol
// now owns.  Anything else than a user's symbol is left alone and gives nil.
Assign:	cmpb	$0,oState(%rbp)
	jne	1f
	cmp	vEnd(%rbp),%edi
	jl	1f
	.ifdef	PAGE2
	cmp	$kMain,%edi			# $args .. MAIN
	jle	1f
	.endif
	push	%rax
	xchg	%eax,-4(%rdi)
	call	Retire				# the old value
	pop	%rax
	jmp	*vCopy(%rbp)
Drop1:
1:	call	*vFree(%rbp)
RetNil:	mov	%ebp,%eax
RetAx:	ret

// ----------------------------------------------------------- special forms
// si = the arguments, unevaluated; ax = the builtin.

FQuote:	call	*vNext(%rbp)
	jmp	*vCopy(%rbp)

FLambda:push	%rax				# (lambda . args), itself
	xchg	%esi,%eax
	call	*vCopy(%rbp)
	xchg	%eax,%edx
	pop	%rax
	jmp	*vCons(%rbp)

	.ifdef	PAGE2
FDefineMacro:
	lea	oLambdaMacro(%rbp),%eax
	jmp	1f
FDefine:lea	oLambda(%rbp),%eax
1:	push	%rax				# the head
	call	*vNext(%rbp)
	.else
FDefine:call	*vNext(%rbp)				# (define name x)
	.endif
	test	%eax,%eax			# (define (name . params) ...)
	js	1f
	push	%rax
	call	*vEvalNext(%rbp)
	jmp	2f
1:	push	%rsi				# the body
	xchg	%eax,%esi
	call	*vNext(%rbp)
	xchg	%eax,(%rsp)			# stack: name; ax = body
	push	%rax
	xchg	%eax,%esi			# ax = params
	call	*vCopy(%rbp)
	xchg	%eax,(%rsp)			# stack: params, name; ax = body
	call	*vCopy(%rbp)			# the body
	xchg	%eax,%edx
	pop	%rax
	call	*vCons(%rbp)			# (params . body)
	xchg	%eax,%edx
	.ifdef	PAGE2
	mov	8(%rsp),%eax			# under the name
	.else
	lea	oLambda(%rbp),%eax
	.endif
	call	*vCons(%rbp)
2:	pop	%rdi
	.ifdef	PAGE2
	pop	%rdx
	.endif
	jmp	Assign

// (set 'a x 'b y ...): each pair is evaluated and assigned before the next,
// and the last value is the result.  Under apply the arguments are values
// already and are taken as they are.  Which of the two is on the stack.
FSetV:	pushq	vTake(%rbp)
	jmp	1f
FSet:	pushq	vEvalNext(%rbp)
1:	mov	%ebp,%eax
2:	test	%esi,%esi
	jns	3f
	call	*vFree(%rbp)				# the earlier result
	call	*(%rsp)
	push	%rax				# the symbol
	call	*8(%rsp)
	pop	%rdi
	push	%rsi
	push	%rdi
	call	Assign
	pop	%rdx
	push	%rax
	xchg	%edx,%eax
	call	*vFree(%rbp)				# it may not be a symbol
	pop	%rax
	pop	%rsi
	jmp	2b
3:	pop	%rdx
	ret

	.ifdef	PAGE2
// (setq a x b y ...): as set, but the names are not evaluated, and $it is the
// old value while the new one is.
FSetq:	mov	%ebp,%eax
1:	test	%esi,%esi
	jns	3f
	call	*vFree(%rbp)			# the earlier result
	call	*vNext(%rbp)			# the name
	push	%rax
	cmp	vEnd(%rbp),%eax			# signed: a user's symbol
	jl	2f
	mov	-4(%rax),%eax
	push	%rsi
	call	*vCopy(%rbp)
	mov	$kIt,%edi
	call	BindOne
	pop	%rsi
2:	call	*vEvalNext(%rbp)
	pop	%rdi
	push	%rsi
	call	Assign				# frees what it cannot give
	pop	%rsi
	jmp	1b
3:	ret
	.endif

	.ifndef	PAGE2
	.set	FIfMore, FIf
	.endif
FIf:	call	*vNext(%rbp)				# (if c a c2 b ... else)
	test	%esi,%esi
	jns	JStep				# one left: the else, or none
	call	*vEvalAx(%rbp)
	.ifdef	PAGE2
	push	%rsi				# $it is the condition, until
	push	%rax				# this activation ends
	call	*vCopy(%rbp)
	mov	$kIt,%edi
	call	BindOne
	pop	%rax
	pop	%rsi
	jmp	2f				# later conditions leave $it
FIfMore:
	call	*vNext(%rbp)
	test	%esi,%esi
	jns	JStep
	call	*vEvalAx(%rbp)
2:
	.endif
	call	*vFalsy(%rbp)
	jbe	1f
	call	*vFree(%rbp)
	call	*vNext(%rbp)
	jmp	JStep
1:	push	%rax
	call	*vNext(%rbp)
	pop	%rax
	test	%esi,%esi
	js	FIfMore
LX4:	ret
JStep:	xchg	%eax,%esi
JStep1:	jmp	Step

FCond:	call	*vNext(%rbp)				# (cond (c body...) ...)
	cmp	%ebp,%eax
	je	LX4
	push	%rsi
	xchg	%eax,%esi
	call	*vNext(%rbp)
	push	%rsi				# the body
	xchg	%eax,%esi
	call	*vEval(%rbp)
	pop	%rdx
	pop	%rsi
	call	*vFalsy(%rbp)
	jbe	FCond
	test	%edx,%edx
	jns	LX4				# no body: the condition
	mov	%edx,%esi
	call	*vFree(%rbp)
	jmp	Body

// and, or: go on while (result is not nil) is what is on the stack.
FAnd:	push	$1
	lea	oTrue(%rbp),%eax
	jmp	1f
FOr:	push	$0
	mov	%ebp,%eax
1:	test	%esi,%esi
	jns	2f
	call	*vFree(%rbp)
	call	*vNext(%rbp)
	test	%esi,%esi
	jns	3f				# the last is run in place
	call	*vEvalAx(%rbp)
	call	*vFalsy(%rbp)
	seta	%dl
	cmp	%dl,(%rsp)
	je	1b
2:	pop	%rdx
	ret
3:	pop	%rdx
	jmp	JStep

// (eval x) and (apply f values) are forms so that they can end in a tail.
FEval:	call	*vEvalNext(%rbp)
	mov	%eax,%esi
	mov	oFrames(%rbp),%rdi		# keep the code while it runs
	mov	16(%rdi),%edx
	push	%rdi
	call	*vCons(%rbp)
	pop	%rdi
	mov	%eax,16(%rdi)
	jmp	JStep1

FWhile:	call	*vNext(%rbp)				# (while c body...)
	.ifdef	PAGE2
	push	$0				# $idx, the passes made
	.endif
	push	%rbp				# the result so far
1:	push	%rax				# c
	push	%rsi				# body
	xchg	%eax,%esi
	.ifdef	PAGE2
	test	%esi,%esi			# a variable is tested where
	js	9f				# it lies: a long list is not
	cmp	vEnd(%rbp),%esi			# copied for every pass
	jl	9f
	cmpb	$0,oState(%rbp)
	jne	9f
	mov	-4(%rsi),%eax
	call	*vFalsy(%rbp)
	jbe	2f
	jmp	7f
9:
	.endif
	call	*vEval(%rbp)
	call	*vFalsy(%rbp)
	jbe	2f
	call	*vFree(%rbp)
	.ifdef	PAGE2
7:
	mov	24(%rsp),%rax
	incq	24(%rsp)
	call	BoxInt
	mov	$kIdx,%edi
	call	BindOne
	.endif
	mov	16(%rsp),%eax
	mov	(%rsp),%esi
3:	test	%esi,%esi
	jns	4f
	call	*vFree(%rbp)
	mov	(%rsi),%eax			# si stays at the cell
	.ifdef	PAGE2
	call	DropAx				# read only when the loop ends
	.else
	call	*vEvalAx(%rbp)
	.endif
	mov	4(%rsi),%esi			# the next one is read after
	jmp	3b
4:	mov	%eax,16(%rsp)
	.ifdef	PAGE2
	mov	kLazy-4,%edi			# whose push, if it was one
	mov	%edi,20(%rsp)
	.endif
	pop	%rsi
	pop	%rax
	jmp	1b
2:	pop	%rsi
	pop	%rax
	pop	%rax
	.ifdef	PAGE2
	pop	%rdx
	cmp	$kLazy,%eax			# push's mark: copy its list
	jne	8f
	shr	$32,%rax
	mov	-4(%rax),%eax
	jmp	*vCopy(%rbp)
8:
	.endif
	ret

LetSplit:
	test	%esi,%esi
	js	1f
	mov	%ebp,%eax
	mov	%ebp,%edx
	ret
1:	call	*vNext(%rbp)
	test	%eax,%eax
	js	2f
	push	%rax				# name
	call	*vNext(%rbp)				# ax = expression
	jmp	3f
2:	push	%rsi
	xchg	%eax,%esi
	call	*vNext(%rbp)
	push	%rax				# name
	call	*vNext(%rbp)				# ax = expression
	pop	%rdi
	pop	%rsi
	push	%rdi
3:	call	*vEvalAx(%rbp)
	push	%rax				# value
	call	LetSplit
	xchg	%eax,%edi			# names
	pop	%rax
	push	%rdi
	call	*vCons(%rbp)				# (value . values)
	xchg	%eax,%edx
	pop	%rdi
	pop	%rax
	push	%rdx
	mov	%edi,%edx
	call	*vCons(%rbp)				# (name . names)
	pop	%rdx
	ret

// (push x name [index]) and (pop name [index]) change the list a symbol
// holds.  In a lambda list the leading symbol is not counted, so index 0 is
// the parameters, as in newLISP.

FPush:	call	*vNext(%rbp)				# x
	push	%rsi
	xchg	%eax,%esi
	test	%esi,%esi			# x written as (pop ...)
	jns	2f
	lea	oPop(%rbp),%edi
	cmp	%edi,(%rsi)
	jne	2f
	mov	(%rsp),%edi			# moved to a user's symbol,
	test	%edi,%edi
	jns	2f
	mov	(%rdi),%eax
	cmp	vEnd(%rbp),%eax
	jl	2f
	.ifdef	PAGE2
	cmp	$kMain,%eax
	jle	2f
	.endif
	mov	-4(%rax),%edx			# whose value is a list or nil
	xchg	%eax,%edx
	call	*vFalsy(%rbp)
	xchg	%eax,%edx
	jbe	5f
	test	%edx,%edx
	jns	2f
5:	push	%rsi				# (pop ...)
	push	%rax				# dest symbol
	mov	4(%rdi),%esi
	call	Index				# eval dest index before popping
	pop	%rdi				# dest symbol
	pop	%rsi				# (pop ...)
	cmpb	$0,oState(%rbp)
	jne	7f
	mov	-4(%rdi),%eax
	test	%eax,%eax
	js	6f
	call	*vFalsy(%rbp)
	ja	7f				# dest became non-list
6:	push	%rdi				# dest symbol
	push	%rdx				# dest index
	mov	4(%rsi),%esi			# it is not discarded, so it
	mov	$1,%al				# may be popped while running
	call	PopIt
	pop	%rdx
	pop	%rdi
	pop	%rsi				# rest of push args (unused)
	push	%rax				# popped value
	jmp	4f
7:	pop	%rsi
	mov	%ebp,%eax
	ret
2:	call	*vEval(%rbp)
3:	pop	%rsi
	push	%rax				# the value
	call	*vNext(%rbp)				# the name
	push	%rax
	call	Index
	pop	%rdi
4:	cmpb	$0,oState(%rbp)
	jne	1f
	cmp	vEnd(%rbp),%edi
	jl	1f
	.ifdef	PAGE2
	cmp	$kMain,%edi			# $args .. MAIN
	jle	1f
	.endif
	push	%rdi
	push	$1				# -1 is after the last
	pop	%rsi
	call	Place
	mov	(%rdi),%edx
	pop	%rsi				# the name
	test	%edx,%edx
	js	8f
	xchg	%eax,%edx
	call	*vFalsy(%rbp)
	ja	1f				# do not build an improper pair
	lea	oEmpty(%rbp),%edx
8:	pop	%rax				# the value
	push	%rdi
	call	*vCons(%rbp)
	pop	%rdi
	mov	%eax,(%rdi)
	.ifdef	PAGE2
	mov	oFrames(%rbp),%rdi
	testb	$1,44(%rdi)
	jz	9f
	mov	%esi,kLazy-4			# discarded: note the name
	mov	$kLazy,%eax
	ret
9:
	.endif
	mov	-4(%rsi),%eax
	jmp	*vCopy(%rbp)				# the list
1:	pop	%rax
	jmp	Drop1

FPop:	xor	%eax,%eax			# 1 when push takes the value
// PopIt(si = name [index], al = allow running).
PopIt:	push	%rax
	call	*vNext(%rbp)			# the name
	push	%rax
	call	Index
	pop	%rdi
	cmpb	$0,oState(%rbp)
	jne	7f
	cmp	vEnd(%rbp),%edi
	jl	7f
	.ifdef	PAGE2
	cmp	$kArgs,%edi
	je	7f
	.endif
	xor	%esi,%esi			# -1 is the last
	call	Place
	mov	(%rdi),%eax
	test	%eax,%eax
	jns	7f
	cmpb	$0,(%rsp)
	jne	2f
	mov	(%rax),%esi			# is what it holds running?
	mov	oFrames(%rbp),%rdx
1:	test	%rdx,%rdx
	jz	2f
	cmp	%esi,24(%rdx)
	je	8f
	cmp	%esi,32(%rdx)
	je	8f
	mov	(%rdx),%rdx
	jmp	1b
2:	mov	4(%rax),%edx			# unlink the cell
	mov	%edx,(%rdi)
	mov	oFree(%rbp),%edx		# take what it held
	xchg	%edx,(%rax)
	mov	%eax,oFree(%rbp)
	xchg	%edx,%eax
	jmp	9f
8:	mov	$kPopRunning,%eax
	call	Raise
7:	mov	%ebp,%eax
9:	pop	%rdx
	ret

// (catch expression [symbol]) and (throw value), as in newLISP: without a
// symbol only a throw is caught and its value returned; with one, errors are
// caught too, the symbol gets the value, thrown value or message, and the
// result is true, or nil for an error.
FCatch:	call	*vNext(%rbp)				# the expression
	push	%rax
	call	*vNext(%rbp)
	xchg	%eax,%esi
	call	*vEval(%rbp)				# the symbol, or nil
	pop	%rsi
	push	%rax
	call	*vEval(%rbp)
	pop	%rdi
	cmpb	$ERROR,oState(%rbp)
	jb	1f
	je	3f
	call	Caught				# thrown
1:	cmp	%ebp,%edi
	je	LX5
	call	4f
	lea	oTrue(%rbp),%eax
	ret
3:	cmp	%ebp,%edi			# an error
	je	LX5
	call	Caught
	call	4f
LX5n:	mov	%ebp,%eax
LX5:	ret
4:	push	%rdi
	call	Assign
	call	*vFree(%rbp)
	pop	%rax
	jmp	*vFree(%rbp)
// Caught(ax, di): free ax; ax = what was thrown, and nothing is any more.
Caught:	push	%rdi
	call	*vFree(%rbp)
	pop	%rdi
	mov	oThrown(%rbp),%eax
	movb	$0,oState(%rbp)
	ret

FThrow:	call	*vTake(%rbp)
	mov	%eax,oThrown(%rbp)
	movb	$THROWN,oState(%rbp)
	jmp	LX5n

// Index(si): edx = the value of the next argument, a number, else 0.
Index:	xor	%edx,%edx
	test	%esi,%esi
	jns	1f
	call	*vEvalNext(%rbp)
	push	%rax
	call	IntOf
	xchg	%eax,%edx
	pop	%rax
	push	%rdx
	call	*vFree(%rbp)
	pop	%rdx
1:	ret

// Place(symbol di, index dx, end si): di = the link holding element dx.
Place:	sub	$4,%edi				# the value cell
	mov	(%rdi),%eax
	test	%eax,%eax
	jns	2f
	cmpl	$kLambda,(%rax)
	.ifdef	PAGE2
	je	1f
	cmpl	$kLambdaMacro,(%rax)
	.endif
	jne	2f
1:	lea	4(%rax),%edi			# skip "lambda"
2:	test	%edx,%edx
	jns	4f
	mov	(%rdi),%eax			# from the end: count
3:	test	%eax,%eax
	jns	35f
	inc	%esi
	mov	4(%rax),%eax
	jmp	3b
35:	add	%esi,%edx
4:	test	%edx,%edx
	jle	5f
	mov	(%rdi),%eax
	test	%eax,%eax
	jns	5f
	lea	4(%rax),%edi
	dec	%edx
	jmp	4b
5:	ret

// --------------------------------------------------------------- functions
// si = the argument values, which the caller frees: copy or Take.

FAtom:	call	*vNext(%rbp)
	test	%eax,%eax
	js	5f
	call	*vFalsy(%rbp)			# equal: ()
	je	5f
RetT0:	lea	oTrue(%rbp),%eax
	ret
FUtf8p:	call	*vNext(%rbp)
	test	$1,%al
	jz	5f
	cmp	%ebp,%eax
	jae	5f
	call	*vChars(%rbp)
	mov	%edi,%edx
	call	Utf8
	jnc	RetT0
	jmp	5f
FNot:	call	*vNext(%rbp)
	call	*vFalsy(%rbp)
	jbe	RetT0
5:	mov	%ebp,%eax
	ret

// Comparisons.  The builtin's own name, which ax points at, says what is
// asked: its first letter is the wanted result, '<' '=' or '>', and a second
// letter '=' allows equal too, as '>' in <> allows greater.
Rel:	movzwl	(%rax),%eax
	push	%rax
	call	*vNext(%rbp)
1:	test	%esi,%esi
	jns	2f
	push	%rax
	call	*vNext(%rbp)
	xchg	%eax,%edx
	pop	%rax
	push	%rdx
	call	Compare
	pop	%rdx
	add	$'=',%al			# '<' '=' '>' for -1 0 1
	cmp	%al,(%rsp)
	je	3f
	.ifdef	PAGE2
	cmp	%al,1(%rsp)			# a second letter, <= or <>,
	je	3f				# allows that too
	cmp	$'?',%al			# no order: they differ,
	jne	4f				# which only <> asks
	cmpb	$'>',1(%rsp)
	jne	4f
	.else
	cmp	$'=',%al
	jne	4f
	cmp	%al,1(%rsp)
	jne	4f
	.endif
3:	xchg	%eax,%edx
	jmp	1b
4:	pop	%rax
	jmp	5b
2:	pop	%rax
	jmp	RetT0

FFirst:	call	*vNext(%rbp)			# the list or string
	cmp	%ebp,%eax
	jb	1f
	xchg	%eax,%esi
	jmp	*vTake(%rbp)
1:	test	$1,%al
	jz	5b
	call	*vChars(%rbp)
	call	CharEnd
	mov	%edx,%edi
	jmp	JMakeString

FRest:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jb	1f
	test	%eax,%eax
	js	2f
	call	*vFalsy(%rbp)
	jne	5b
	ret
2:	xchg	%eax,%esi
	call	*vNext(%rbp)
	xchg	%esi,%eax
	jmp	*vCopy(%rbp)
1:	test	$1,%al
	jz	5b
	call	*vChars(%rbp)
	call	CharEnd
	mov	%edx,%esi
JMakeString:
	jmp	MakeString

	.ifdef	PAGE3
// Entries for what lies past the 8K that the symbol table reaches.
FExplode:
	jmp	DoExplode
FDoString:
	push	$1
	jmp	DoList
FDoList:
	push	$0
	jmp	DoList
FCpuid:	jmp	DoCpuid
FCpymem:jmp	DoCpymem
FInb:	jmp	DoInb
FInw:	jmp	DoInw
FOutb:	jmp	DoOutb
	.endif

// CharEnd(si, di): dx = the end of the first character.
CharEnd:mov	%esi,%edx
	cmp	%edi,%edx
	je	2f
1:	inc	%edx
	cmp	%edi,%edx
	je	2f
	cmpb	$0xc0,(%rdx)			# signed: 80..BF are below
	jl	1b
2:	ret

FCons:	call	*vTake(%rbp)
	push	%rax
	lea	oEmpty(%rbp),%edx
	test	%esi,%esi
	jns	2f
	call	*vTake(%rbp)
	test	%eax,%eax
	js	1f
	cmp	%edx,%eax
	je	2f
	call	*vCons(%rbp)				# an atom: make it a list
1:	xchg	%eax,%edx
2:	pop	%rax
	jmp	*vCons(%rbp)

FList:	xchg	%esi,%eax
	jmp	*vCopy(%rbp)

// Compare(ax, dx): al = -1, 0 or 1, or 2 for things without an order.
Compare:cmp	%edx,%eax
	je	6f
	mov	%eax,%edi
	and	%edx,%edi			# both cells?
	jns	2f
	mov	4(%rax),%edi
	push	%rdi
	mov	4(%rdx),%edi
	push	%rdi
	mov	(%rax),%eax
	mov	(%rdx),%edx
	call	Compare
	pop	%rdx
	pop	%rdi
	test	%al,%al
	jnz	5f
	xchg	%edi,%eax
	jmp	Compare
2:	cmp	%ebp,%eax			# both boxed, and alike?
	jae	5f
	cmp	%ebp,%edx
	jae	5f
	.ifdef	PAGE3
	mov	%eax,%edi
	or	%edx,%edi
	and	$3,%edi
	cmp	$2,%edi				# a float and a number
	jne	9f
	call	ToDouble
	push	%rax
	mov	%edx,%eax
	call	ToDouble
	push	%rax
	fldl	(%rsp)				# the second
	fldl	8(%rsp)				# the first, on top
	fucomip	%st(1),%st
	fstp	%st(0)
	pop	%rax
	pop	%rax
	jp	5f				# not a number: unordered
	seta	%al
	setb	%dl
	jmp	8f
9:
	.endif
	mov	%eax,%edi
	xor	%edx,%edi
	shr	%edi				# carry: they differ in kind
	jc	5f
	test	$1,%al
	jnz	3f
	bts	$31,%edx
	bts	$31,%eax
	mov	(%rax),%rax
	cmp	(%rdx),%rax
	setg	%al
	setl	%dl
	jmp	8f
3:	push	%rsi				# two strings
	push	%rax
	xchg	%edx,%eax
	call	*vChars(%rbp)				# the second, into SCRATCH
	pop	%rax
	sub	%esi,%edi
	push	%rdi				# its length
	push	%rsi
	call	Unpack2				# the first, into SCRATCH2
	sub	%esi,%edi			# di = its length
	pop	%rdx
	pop	%rax				# ax = the other length
	push	%rcx
	mov	%edi,%ecx
	cmp	%eax,%ecx
	cmova	%eax,%ecx
	xchg	%edi,%edx			# di = the second's bytes
	repe	cmpsb
	jne	7f
	cmp	%eax,%edx			# alike: the lengths decide
7:	pop	%rcx
	pop	%rsi
	seta	%al
	setb	%dl
8:	sub	%dl,%al
	ret
5:	mov	$2,%al
	ret
6:	xor	%eax,%eax
	ret

// ------------------------------------------------------------- arithmetic
// Each operation is the code after a call to Arith, which leaves it as the
// return address: rax = the result so far op rdi.
FAdd:	call	Arith
	add	%rdi,%rax
	ret
FSub:	call	Arith
SubOp:	sub	%rdi,%rax
	ret
FMul:	call	Arith
	imul	%rdi,%rax
	ret
FMod:	call	Arith
	call	Divide
	xchg	%rdx,%rax
	ret
FDiv:	call	Arith
// Divide: rax = the quotient, rdx = the remainder of rax by rdi.
Divide:	test	%rdi,%rdi
	jz	DivZero
	cmp	$-1,%rdi			# idiv traps on the least
	jne	1f				# number by -1
	neg	%rax
	xor	%edx,%edx
	ret
1:	cqo
	idiv	%rdi
	ret

	.ifdef	PAGE2
// & | ^ << >>, as newLISP's.  The shifts come last: one argument is shifted by
// one, and Arith knows them by where they are.
FBitAnd:call	Arith
	and	%rdi,%rax
	ret
FBitOr:	call	Arith
	or	%rdi,%rax
	ret
FBitXor:call	Arith
	xor	%rdi,%rax
	ret
FShl:	call	Arith
ShlOp:	xchg	%edi,%ecx			# the count in cl; ecx is kept
	shl	%cl,%rax
	xchg	%edi,%ecx
	ret
FShr:	call	Arith
	xchg	%edi,%ecx
	sar	%cl,%rax
	xchg	%edi,%ecx
	ret
FBitNot:call	Num				# (~ x)
	not	%rax
	jmp	JBoxInt
	.endif

Arith:	call	Num
	test	%esi,%esi
	js	1f
	cmpl	$SubOp,(%rsp)			# (- x) negates
	jne	3f
	neg	%rax
3:
	.ifdef	PAGE2
	cmpl	$ShlOp,(%rsp)			# (<< x) shifts by one
	jb	1f
	push	$1
	pop	%rdi
	call	*(%rsp)
	.endif
1:	test	%esi,%esi
	jns	2f
	push	%rax
	call	Num
	xchg	%rax,%rdi
	pop	%rax
	call	*(%rsp)
	jmp	1b
2:	pop	%rdx
	jmp	JBoxInt

	.ifdef	PAGE2
// (*/ a b c): a times b in 128 bits, then divided by c, toward zero.
FMulDiv:call	Num
	push	%rax
	call	Num
	push	%rax
	call	Num
	mov	%rax,%rdi
	pop	%rax
	pop	%rdx
	test	%rdi,%rdi
	jz	DivZero
	imul	%rdx
	mov	%rdx,%r8			# r8: the quotient's sign
	xor	%rdi,%r8
	test	%rdx,%rdx			# then divide magnitudes
	jns	1f
	neg	%rax
	adc	$0,%rdx
	neg	%rdx
1:	test	%rdi,%rdi
	jns	2f
	neg	%rdi
2:	cmp	%rdi,%rdx			# div would trap
	jae	Overflow
	div	%rdi
	test	%r8,%r8
	jns	3f
	neg	%rax
	jz	4f
3:	xor	%rax,%r8			# does the sign fit?
	js	Overflow
4:	jmp	JBoxInt
Overflow:
	mov	$kOverflow,%eax
	jmp	Raise
	.endif

// Num(si): rax = the next argument, which must be an integer.
Num:	call	*vNext(%rbp)
IntOf:	cmp	%ebp,%eax
	jae	1f
	test	$1,%al
	jnz	1f
	.ifdef	PAGE3
	test	$2,%al
	jz	2f
	call	ToDouble			# truncate a float
	push	%rax
	fldl	(%rsp)
	pop	%rax
	jmp	Truncate
2:
	.endif
	bts	$31,%eax
	mov	(%rax),%rax
	ret
1:	mov	$kNotNumber,%eax
	jmp	Raise
DivZero:mov	$kDivZero,%eax
Raise:	cmpb	$0,oState(%rbp)
	jne	LX6
	mov	%eax,oThrown(%rbp)
	movb	$ERROR,oState(%rbp)
LX6:	mov	%ebp,%eax
	ret

	.ifdef	PAGE3
// ---------------------------------------------------------- floating point
// A float is a boxed double, its value the cell's address with the sign bit
// off and bit 1 on.  The work is done on the x87, whose 64-bit mantissa gives
// the 16 digits that are printed.

// BoxFloat(rax = the bits): eax.
PopFloat:					# BoxFloat(st0)
	push	%rax
	fstpl	(%rsp)
	pop	%rax
BoxFloat:
	call	BoxInt
	or	$2,%al
	ret

// ToDouble(eax = a number): rax = its bits as a double.  Else an error.
ToDouble:
	cmp	%ebp,%eax
	jae	2f
	test	$1,%al
	jnz	2f
	test	$2,%al
	jnz	1f
	call	IntOf
	push	%rax
	fildll	(%rsp)
	fstpl	(%rsp)
	pop	%rax
	ret
1:	and	$~2,%al
	bts	$31,%eax
	mov	(%rax),%rax
	ret
2:	mov	$kNotNumber,%eax
	jmp	Raise

// Truncate(st0): rax = it toward zero, held to the range of integers; pops.
Truncate:
	sub	$16,%rsp
	fnstcw	8(%rsp)
	mov	8(%rsp),%ax
	or	$0x0c00,%ax			# round toward zero
	mov	%ax,10(%rsp)
	fldcw	10(%rsp)
	fldz
	fucomip	%st(1),%st			# CF if 0 < st0
	fistpll	(%rsp)
	fldcw	8(%rsp)
	pop	%rax
	lea	8(%rsp),%rsp			# flags kept
	jnc	1f
	test	%rax,%rax			# too big: the greatest
	jns	1f
	dec	%rax
1:	ret

// Scale10(st0 = x, edx = n): st0 = x times ten to the n, in the x87's 64 bits
// of mantissa.  Clobbers ax dx.
Scale10:
	push	%rdx				# n, for its sign
	test	%edx,%edx
	jns	1f
	neg	%edx
1:	push	$10
	fildl	(%rsp)
	pop	%rax
	fld1					# st: power, its square, x
2:	shr	$1,%edx
	jnc	3f
	fmul	%st(1),%st
3:	test	%edx,%edx
	jz	4f
	fld	%st(1)
	fmul	%st(0),%st
	fstp	%st(2)
	jmp	2b
4:	fstp	%st(1)				# st: power, x
	pop	%rax
	test	%eax,%eax
	js	5f
	fmulp	%st,%st(1)
	ret
5:	fdivrp	%st,%st(1)
	ret

// ParseF(si = a string): st0 = the number it starts with, si past it, r11b set
// if that had a point or an exponent.  CF, and no st0, if none.  At least 18
// significant digits are kept, so the result is within one unit of the last
// place of a double.  rax = the digits, r10 = the power of ten, r13 = the
// digits seen.
ParseF:	push	%rsi				# for the sign
	xor	%eax,%eax
	xor	%r10d,%r10d
	xor	%r11d,%r11d			# after a point
	xor	%r13d,%r13d
	cmpb	$'+',(%rsi)
	je	1f
	cmpb	$'-',(%rsi)
	jne	2f
1:	inc	%rsi
2:	movzbl	(%rsi),%r8d
	sub	$'0',%r8d
	cmp	$9,%r8d
	ja	5f
	inc	%rsi
	inc	%r13d
	mov	%rax,%rdx
	shr	$59,%rdx
	jnz	7f				# full: the digit is dropped
	imul	$10,%rax,%rax
	add	%r8,%rax
4:	sub	%r11d,%r10d
	jmp	2b
7:	inc	%r10d
	jmp	4b
5:	cmpb	$'.',(%rsi)
	jne	6f
	test	%r11d,%r11d
	jnz	6f
	inc	%r11d
	jmp	1b
6:	test	%r13d,%r13d
	jz	9f
	push	%rax
	fildll	(%rsp)
	pop	%rax
	mov	(%rsi),%al
	or	$0x20,%al
	cmp	$'e',%al
	jne	8f
	lea	1(%rsi),%rdi
	xor	%edx,%edx			# the exponent
	mov	(%rdi),%r9b			# its sign
	cmp	$'+',%r9b
	je	1f
	cmp	$'-',%r9b
	jne	2f
1:	inc	%rdi
2:	movzbl	(%rdi),%eax
	sub	$'0',%eax
	cmp	$9,%eax
	ja	8f				# "1e": the e is not ours
3:	cmp	$100000,%edx
	jae	1f
	imul	$10,%edx,%edx
	add	%eax,%edx
1:	inc	%rdi
	movzbl	(%rdi),%eax
	sub	$'0',%eax
	cmp	$9,%eax
	jbe	3b
	cmp	$'-',%r9b
	jne	1f
	neg	%edx
1:	add	%edx,%r10d
	mov	%rdi,%rsi
	mov	$1,%r11b
8:	fldz					# nought times infinity
	fucomip	%st(1),%st			# is not a number
	je	1f
	mov	%r10d,%edx
	call	Scale10
1:	pop	%rdx				# the start
	cmpb	$'-',(%rdx)
	jne	1f
	fchs
1:	clc
	ret
9:	pop	%rdx
	stc
	ret

// PrintFloat(ax = the value): as C's "%.16g".
PrintFloat:
	call	ToDouble
	test	%rax,%rax
	jns	1f
	push	%rax
	mov	$'-',%al
	call	*vPutChar(%rbp)
	pop	%rax
1:	btr	$63,%rax
	mov	$0x7ff0000000000000,%rdx
	cmp	%rdx,%rax
	jb	3f
	mov	$0x666e69,%edx			# "inf"
	je	2f
	mov	$0x6e616e,%edx			# "nan"
2:	mov	%dl,%al
	push	%rdx
	call	*vPutChar(%rbp)
	pop	%rdx
	shr	$8,%edx
	jnz	2b
	ret
3:	test	%rax,%rax
	jnz	4f
	mov	$'0',%al
	jmp	*vPutChar(%rbp)
// x = m * 10^(e - 15), with m of 16 digits.  x, m, e, digits.
4:	sub	$48,%rsp
	mov	%rax,(%rsp)
	fldlg2
	fldl	(%rsp)
	fyl2x
	fistpl	16(%rsp)
5:	fldl	(%rsp)				# x times ten to the 15 - e
	mov	$15,%edx
	sub	16(%rsp),%edx
	call	Scale10
	fistpll	8(%rsp)				# rounded, halves to even
	mov	8(%rsp),%rax
	mov	$10000000000000000,%rdx
	cmp	%rdx,%rax
	jb	6f
	incl	16(%rsp)
	jmp	5b
6:	mov	$1000000000000000,%rdx
	cmp	%rdx,%rax
	jae	7f
	decl	16(%rsp)
	jmp	5b
7:	mov	$10,%edi			# the 16 digits, at 24
	mov	$16,%r9d
1:	xor	%edx,%edx
	div	%rdi
	add	$'0',%dl
	mov	%dl,23(%rsp,%r9)
	dec	%r9d
	jnz	1b
	mov	$16,%r8d			# without trailing zeros
1:	dec	%r8d
	cmpb	$'0',24(%rsp,%r8)
	je	1b
	inc	%r8d
	movslq	16(%rsp),%r10			# e
	xor	%r9d,%r9d			# place of the first digit
	cmp	$-4,%r10
	jl	1f
	cmp	$16,%r10
	jge	1f
	mov	%r10d,%r9d
1:	xor	%edi,%edi			# place printed, from
	test	%r9d,%r9d			# max(r9, 0) down to
	cmovns	%r9d,%edi			# min(r9 - n + 1, 0)
	mov	%r9d,%edx
	sub	%r8d,%edx
	inc	%edx
	mov	$0,%eax
	cmovns	%eax,%edx
2:	cmp	$-1,%edi
	jne	3f
	mov	$'.',%al
	call	*vPutChar(%rbp)
3:	mov	%r9d,%esi
	sub	%edi,%esi			# which digit that is
	mov	$'0',%al
	cmp	%r8d,%esi
	jae	4f				# none
	mov	24(%rsp,%rsi),%al
4:	call	*vPutChar(%rbp)
	dec	%edi
	cmp	%edx,%edi
	jge	2b
	cmp	%r10d,%r9d
	je	9f
	mov	$'e',%al			# d.ddde+XX
	call	*vPutChar(%rbp)
	mov	$'+',%al
	test	%r10,%r10
	jns	3f
	neg	%r10
	mov	$'-',%al
3:	call	*vPutChar(%rbp)
	cmp	$10,%r10
	jae	4f
	mov	$'0',%al
	call	*vPutChar(%rbp)
4:	mov	%r10,%rax
	call	PrintUInt
9:	add	$48,%rsp
	ret

// add sub mul div mod: as Arith, on doubles.  Each is the code after a call to
// ArithF: st0 = the result so far op the double at 8(%rsp).
FAddF:	call	ArithF
	addsd	8(%rsp),%xmm0
	ret
FSubF:	call	ArithF
SubF:	subsd	8(%rsp),%xmm0
	ret
FMulF:	call	ArithF
	mulsd	8(%rsp),%xmm0
	ret
FDivF:	call	ArithF
DivF:	divsd	8(%rsp),%xmm0
	ret
FModF:	call	ArithF
ModF:	fldl	8(%rsp)				# fprem is exact
	sub	$8,%rsp
	movsd	%xmm0,(%rsp)
	fldl	(%rsp)
1:	fprem
	fnstsw	%ax
	test	$4,%ah
	jnz	1b
	fstp	%st(1)
	fstpl	(%rsp)
	movsd	(%rsp),%xmm0
	add	$8,%rsp
	ret

// pow min max: as add, through ArithF.  x to the y is two to the y log2 x.
FMinF:	call	ArithF
	minsd	8(%rsp),%xmm0
	ret
FMaxF:	call	ArithF
	maxsd	8(%rsp),%xmm0
	ret
FPowF:	call	ArithF
PowF:	sub	$8,%rsp
	movsd	%xmm0,(%rsp)
	fldl	16(%rsp)			# st: y
	fldz
	fucomip	%st(1),%st
	jne	1f
	jp	1f
	fstp	%st(0)				# x to the nought is 1
	fld1
	jmp	6f
1:	xor	%edx,%edx			# dl: negate the result
	cmpq	$0,(%rsp)
	jns	3f
	fld	%st(0)				# x < 0: only for a whole y
	frndint
	fucomip	%st(1),%st
	jne	3f				# else fyl2x gives a nan
	fld	%st(0)
	fmuls	kHalf(%rip)
	fld	%st(0)
	frndint
	fucomip	%st(1),%st
	setne	%dl				# y is odd
	fstp	%st(0)
	btrq	$63,(%rsp)
3:	fldl	(%rsp)				# st: x, y
	fyl2x
	call	Exp2
	test	%dl,%dl
	jz	6f
	fchs
6:	fstpl	(%rsp)
	movsd	(%rsp),%xmm0
	add	$8,%rsp
	ret
kHalf:	.float	0.5

// Exp2: st0 = two to the st0.
Exp2:	fld	%st(0)
	frndint					# st: n, y
	fxch
	fsub	%st(1),%st			# st: y - n, n
	fucomi	%st(0),%st			# an infinite y: y - n is a nan
	jnp	1f
	fstp	%st(0)
	fldz
1:	f2xm1
	fld1
	faddp
	fscale
	fstp	%st(1)
	ret

// sqrt exp log sin cos tan floor ceil round: each is the code after a call to
// Float1: st0 = the argument, and what is left there is the result.  Nothing
// stays on the x87 while an argument is worked out.
Float1:	call	FloatArg
	pop	%rdx
	call	*%rdx
	jmp	PopFloat
FloatArg:					# st0 = the next argument
	call	*vNext(%rbp)
	call	ToDouble
	push	%rax
	fldl	(%rsp)
	pop	%rax
	ret

// (sqrt x): SSE2's is correctly rounded; the x87's would round twice.
FSqrt:	call	*vNext(%rbp)
	call	ToDouble
	movq	%rax,%xmm0
	sqrtsd	%xmm0,%xmm0
	movq	%xmm0,%rax
	jmp	BoxFloat
FSin:	call	Float1
	fsin
	ret
FCos:	call	Float1
	fcos
	ret
FTan:	call	Float1
	fptan
	fstp	%st(0)
	ret
FExp:	call	Float1
	fldl2e
	fmulp
	jmp	Exp2
// (log x [base])
FLog:	call	Float1
	call	Ln
	test	%esi,%esi
	jns	1f
	sub	$8,%rsp
	fstpl	(%rsp)
	call	FloatArg
	call	Ln
	fldl	(%rsp)
	fdivp	%st,%st(1)			# ln x / ln base
	add	$8,%rsp
1:	ret
Ln:	fldln2					# rounded to a double, so that
	fxch					# two of them divide as doubles
	fyl2x
	push	%rax
	fstpl	(%rsp)
	fldl	(%rsp)
	pop	%rax
	ret
FFloor:	call	Float1
Floor:	push	$0x077f				# the control word: down
	jmp	1f
FCeil:	call	Float1
	push	$0x0b7f				# up
1:	fldcw	(%rsp)
	frndint
	movw	$0x037f,(%rsp)
	fldcw	(%rsp)
	pop	%rax
	ret
// (round x [digits]): digits > 0 rounds left of the point, halves up; < 0
// keeps that many decimals.
FRound:	call	Float1
	xor	%eax,%eax
	test	%esi,%esi
	jns	1f
	sub	$8,%rsp
	fstpl	(%rsp)
	call	Num
	fldl	(%rsp)
	add	$8,%rsp
1:	push	$20				# held to -16 .. 20
	pop	%rdx
	cmp	%rdx,%rax
	cmovg	%rdx,%rax
	push	$-16
	pop	%rdx
	cmp	%rdx,%rax
	cmovl	%rdx,%rax
	push	%rax
	mov	%eax,%edx
	neg	%edx
	call	Scale10
	cmpq	$0,(%rsp)
	js	2f
	fadds	kHalf(%rip)
	call	Floor
	jmp	3f
2:	frndint					# halves to even
3:	pop	%rdx
	jmp	Scale10

// (abs x): of the type x is.
FAbs:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	1f
	test	$2,%al
	jz	1f
	call	ToDouble
	btr	$63,%rax
	jmp	BoxFloat
1:	call	IntOf
	test	%rax,%rax
	jns	2f
	neg	%rax
2:	jmp	JBoxInt

ArithF:	test	%esi,%esi			# none: 0
	js	1f
	xor	%eax,%eax
	jmp	7f
1:	call	*vNext(%rbp)
	call	ToDouble
	push	%rax				# the result so far
	test	%esi,%esi
	js	4f
	mov	(%rsp),%rax			# one argument x alone:
	cmpl	$ModF,8(%rsp)
	jne	2f
	fld1					# (mod x 1)
	push	%rax
	fstpl	(%rsp)
	jmp	8f
2:	cmpl	$PowF,8(%rsp)
	jne	5f
	movsd	(%rsp),%xmm0			# (pow x) is x squared
	mulsd	%xmm0,%xmm0
	movsd	%xmm0,(%rsp)
	jmp	6f
5:	cmpl	$DivF,8(%rsp)
	jne	3f
	fld1					# 1 / x
	fstpl	(%rsp)
	jmp	1f
3:	cmpl	$SubF,8(%rsp)
	jne	6f
	btcq	$63,(%rsp)			# -x
	jmp	6f
1:	push	%rax
	jmp	8f
4:	test	%esi,%esi
	jns	6f
	call	*vNext(%rbp)
	call	ToDouble
	push	%rax
8:	movsd	8(%rsp),%xmm0
	call	*16(%rsp)
	add	$8,%rsp
	movsd	%xmm0,(%rsp)
	jmp	4b
6:	pop	%rax
7:	pop	%rdx				# the operation
	jmp	BoxFloat

// (float x default): a number, or the one a string starts with.
FFloat:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	2f
	test	$1,%al
	jnz	1f
	call	ToDouble
	jmp	BoxFloat
1:	push	%rsi
	call	*vChars(%rbp)
	movb	$0,(%rdi)
	call	ParseF
	pop	%rsi
	jnc	PopFloat
2:	call	*vNext(%rbp)			# the default
	jmp	*vCopy(%rbp)

// (float? x), (integer? x), (number? x)
FFloatP:mov	$2,%dl
	jmp	1f
FIntegerP:
	mov	$0,%dl
1:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	3f
	and	$3,%al
	cmp	%dl,%al
	je	RetT0
	jmp	3f
3:	mov	%ebp,%eax
	ret
	.endif

// --------------------------------------------------------- more functions
FLength:call	*vNext(%rbp)
	test	%eax,%eax
	js	1f
	call	*vChars(%rbp)
	sub	%esi,%edi
	xchg	%eax,%edi
JBoxInt:jmp	BoxInt
1:	xor	%edx,%edx
2:	inc	%edx
	mov	4(%rax),%eax
	test	%eax,%eax
	js	2b
	xchg	%eax,%edx
	jmp	JBoxInt

FInt:	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jae	LX6
	test	$1,%al
	jnz	1f
	.ifdef	PAGE3
	call	IntOf
	jmp	BoxInt
	.else
	jmp	*vCopy(%rbp)
	.endif
1:	call	*vChars(%rbp)
	movb	$0,(%rdi)
	.ifdef	PAGE3
	push	%rsi
	call	ParseNum
	pop	%rsi
	jnc	JBoxInt
	call	ParseF
	jc	LX6
	cmpb	$0,(%rsi)
	jne	2f
	call	Truncate
	jmp	BoxInt
2:	fstp	%st(0)
	jmp	LX6
	.else
	call	ParseNum
	jnc	JBoxInt
	jmp	LX6
	.endif

FAppend:test	%esi,%esi
	jns	LX6
	mov	(%rsi),%eax
	cmp	%ebp,%eax
	jae	0f
	test	$1,%al
	jz	LX6
	jmp	FString
0:	lea	oEmpty(%rbp),%edi
	push	%rdi				# the result
	mov	%rsp,%rdi			# di = the link to fill
1:	test	%esi,%esi
	jns	3f
	call	*vTake(%rbp)			# its cells move
	test	%eax,%eax
	jns	1b
	mov	%eax,(%rdi)
2:	lea	4(%rax),%edi
	mov	(%rdi),%eax
	test	%eax,%eax
	js	2b
	jmp	1b
3:	pop	%rax
	ret
FString:lea	SCRATCH(%rcx),%edi
	push	%rdi
	mov	%edi,oOut(%rbp)
	call	ShowAll
	xor	%edi,%edi
	xchg	%edi,oOut(%rbp)
	pop	%rsi
	jmp	MakeString

// Utf8(si, dx): carry if the bytes from si to dx are not well-formed UTF-8;
// dx holds a zero, which stops a sequence cut short.  Zero bytes inside
// count as the characters they are.
Utf8:	andb	$0,(%rdx)
Utf8n:	lodsb
	test	%al,%al
	jg	Utf8n				# 01..7F
	jne	5f
	cmp	%edx,%esi
	jbe	Utf8n
	ret					# past the end: no carry
5:	mov	%al,%ah				# the first byte
	lodsb					# the second
	mov	$kUtf8,%edi
6:	scasw
	ja	6b
	shr	$2,%edi				# carry: an odd entry, bad
	jc	9f
	add	%ah,%ah
7:	cmp	$0xc0,%al			# signed: 80..BF are below
	jge	8f
	add	%ah,%ah
	jns	Utf8n				# the sequence is whole
	lodsb
	jmp	7b
8:	stc
9:	ret

FPrintln:
	call	FPrint
	push	%rax
	mov	$'\r',%al
	call	*vPutChar(%rbp)
	pop	%rax
	ret

FPrint:	call	ShowAll				# print each; the last is the value
	jmp	*vCopy(%rbp)

// ShowAll(si): Display each argument; ax = the last, or nil.
ShowAll:mov	%ebp,%eax
1:	test	%esi,%esi
	jns	2f
	call	*vNext(%rbp)
	push	%rax
	push	%rsi
	call	Display
	pop	%rsi
	pop	%rax
	jmp	1b
2:	ret

// ------------------------------------------------------------------- check
	.ifdef	CHECK
// Every cell ever taken is free or reachable from a symbol.  Else print "!".
Check:	push	%rcx
	xor	%r8d,%r8d			# count
	mov	oFree(%rbp),%eax
1:	test	%eax,%eax
	jz	2f
	inc	%r8d
	mov	(%rax),%eax
	jmp	1b
2:	mov	$kLiveEnd+1,%esi
3:	add	$4,%esi
	.ifdef	PAGE2
	cmp	$kTop,%esi			# past the table
	jae	5f
	.else
	cmpb	$0,(%rsi)
	je	5f
	.endif
	mov	-4(%rsi),%eax
	call	Count
4:	lodsb
	test	%al,%al
	jnz	4b
	jmp	3b
5:
	.ifdef	PAGE2
	mov	$kRoot+4,%esi			# the symbols made since
10:	cmp	kTop,%esi
	jae	12f
	add	$-sRED,%esi
	mov	-4(%rsi),%eax
	call	Count
11:	lodsb
	test	%al,%al
	jnz	11b
	jmp	10b
12:
	mov	kRoot,%eax			# every tree, its shape
	call	Shape
	mov	$kRoot+4,%esi
13:	cmp	kTop,%esi
	jae	15f
	add	$-sRED,%esi
	mov	sROOT(%rsi),%eax
	call	Shape
14:	lodsb
	test	%al,%al
	jnz	14b
	jmp	13b
15:
	.endif
	pop	%rcx
	mov	%ecx,%eax
	sub	Base(%rip),%eax
	shr	$3,%eax
	cmp	%r8d,%eax
	je	6f
	mov	$'!',%al
	call	PutChar
6:	ret
// Shape(ax = a tree): edx = its black height; prints "?" where it is no
// left-leaning red-black tree.
	.ifdef	PAGE2
Shape:	xor	%edx,%edx
	test	%eax,%eax
	jz	9f
	push	%rax
	mov	sRIGHT(%rax),%eax		# no red link to the right
	test	%eax,%eax
	jz	1f
	cmpb	$0,sRED(%rax)
	jne	7f
1:	call	Shape
	mov	(%rsp),%rax
	push	%rdx				# the right's height
	cmpb	$0,sRED(%rax)
	je	2f
	mov	sLEFT(%rax),%eax		# no two reds in a row
	test	%eax,%eax
	jz	2f
	cmpb	$0,sRED(%rax)
	jne	6f
2:	mov	8(%rsp),%rax
	mov	sLEFT(%rax),%eax
	call	Shape
	pop	%rax
	cmp	%eax,%edx
	je	3f
	mov	$'?',%al			# heights differ
	call	PutChar
3:	pop	%rax
	cmpb	$0,sRED(%rax)
	jne	9f
	inc	%edx
9:	ret
6:	add	$8,%rsp
7:	mov	$'?',%al			# a red link out of place
	call	PutChar
	add	$8,%rsp
	ret
	.endif
Count:	test	%eax,%eax
	js	8f
	cmp	%ebp,%eax
	jae	7f
	inc	%r8d
	test	$1,%al
	jz	7f
	bts	$31,%eax
	dec	%eax
9:	mov	(%rax),%eax
	test	%eax,%eax
	jns	7f
	inc	%r8d
	jmp	9b
8:	inc	%r8d
	mov	4(%rax),%edx
	push	%rdx
	mov	(%rax),%eax
	call	Count
	pop	%rax
	jmp	Count
7:	ret
Base:	.long	0
	.endif


// Below every builtin: the table can name only handlers in the first 8K.
// make checks that this label is there.
kHandlersEnd:
	.ifdef	PAGE2
// --------------------------------------------------------------- line editor
// The editor is Lisp: the function in $read-line, whose string is the line.
// While that is nil, or gives no string, the KERNAL takes a plain one.
//
// ReadLine: r14 = a line typed at the console, ended by a CR and a NUL.
	.set	LINE_MAX, 0x4000
ReadLine:
	push	%rax
	push	%rbx
	push	%rdx
	push	%rsi
	push	%rdi
	call	LineBegin			# rsi: where the line goes
	mov	%esi,%r14d
	cmp	%ebp,kRead-4
	je	2f
	movzbl	oState(%rbp),%eax		# evaluating keeps only ebx
	push	%rax				# ebp and ecx
	push	%rsi
	mov	%ebp,%eax
	cmpb	$0,oInString(%rbp)		# ($read-line instring)
	je	1f
	lea	oTrue(%rbp),%eax
1:	lea	oEmpty(%rbp),%edx
	call	*vCons(%rbp)
	xchg	%eax,%edx
	mov	$kRead,%eax
	call	*vCons(%rbp)
	push	%rax
	movb	$0,oState(%rbp)
	xchg	%eax,%esi
	call	*vEval(%rbp)
	pop	%rsi
	push	%rax
	xchg	%eax,%esi
	call	*vFree(%rbp)			# the call
	cmpb	$THROWN,oState(%rbp)
	jne	1f
	mov	oThrown(%rbp),%eax
	call	*vFree(%rbp)
1:	pop	%rax				# the answer
	pop	%rsi
	pop	%rdx
	mov	%dl,oState(%rbp)		# an error in it is dropped
	cmp	%ebp,%eax
	jae	2f
	test	$1,%al
	jz	2f
	push	%rax
	push	%rsi
	call	Unpack2				# rsi to rdi: its bytes
	mov	%edi,%edx
	sub	%esi,%edx
	pop	%rdi
	push	%rcx
	mov	%edx,%ecx
	cmp	$LINE_MAX,%ecx
	jbe	1f
	mov	$LINE_MAX,%ecx
	mov	%ecx,%edx
1:	rep	movsb
	pop	%rcx
	pop	%rax
	push	%rdx
	call	*vFree(%rbp)
	pop	%rdx
	mov	%r14d,%esi
	jmp	3f
2:	mov	%r14d,%esi
	call	LinePlain			# edx: its length
3:	mov	$'\r',%al
	call	LineEnd
	pop	%rdi
	pop	%rsi
	pop	%rdx
	pop	%rbx
	pop	%rax
	ret
	.endif

	.ifdef	PAGE3
// (explode string-or-list [n]): its pieces of n characters or elements, 1 if
// not said.
DoExplode:
	call	*vTake(%rbp)
	push	%rax				# the value, ours now
	push	$1
	pop	%rax
	test	%esi,%esi
	jns	1f
	call	Num
1:	test	%eax,%eax
	jg	2f
	push	$1
	pop	%rax
2:	xchg	%eax,%edx			# dx = n
	pop	%rax
	test	%eax,%eax
	js	ExplodeList
	cmp	%ebp,%eax
	jae	3f				# a symbol: () or nil
	test	$1,%al
	jnz	ExplodeString
	jmp	RetNil0				# a number
3:	lea	oEmpty(%rbp),%eax
	ret

// ExplodeString(ax = a string, dx = n): a list of its pieces; with n = 0, of
// its characters' code points.  The bytes go above all the cells this makes,
// and the pieces are taken from the end.
ExplodeString:
	push	%rax				# the string
	push	%rdx
	call	*vChars(%rbp)			# si to di
	pop	%rdx
	sub	%esi,%edi			# the length
	mov	%edi,%eax
	shl	$5,%eax
	add	%esi,%eax			# 32 bytes a byte further up
	push	%rcx
	mov	%edi,%ecx
	mov	%eax,%edi
	mov	%eax,%r8d			# where they start
	rep	movsb
	pop	%rcx
	push	%rdi				# [end]
	mov	%r8d,%esi
	xor	%eax,%eax			# characters
1:	cmp	%edi,%esi
	je	2f
	cmpb	$0xc0,(%rsi)			# signed: 80..BF are below
	jl	3f
	inc	%eax
3:	inc	%esi
	jmp	1b
2:	pop	%rdi
	lea	oEmpty(%rbp),%esi		# the list
	push	%rsi				# [list]
	push	%rdx				# [n]
	push	%r8				# [start]
	push	%rdi				# [end]
	test	%edx,%edx
	jnz	4f
	inc	%edx
4:	mov	%edx,%edi
	xor	%edx,%edx
	div	%edi				# the last piece's length
	test	%edx,%edx
	jnz	6f
5:	mov	16(%rsp),%edx			# a full one
	test	%edx,%edx
	jnz	6f
	inc	%edx
6:	mov	(%rsp),%edi			# end
	mov	%edi,%esi
7:	cmp	8(%rsp),%esi
	jbe	12f
8:	dec	%esi				# back one character
	cmp	8(%rsp),%esi
	je	9f
	cmpb	$0xc0,(%rsi)
	jl	8b
9:	dec	%edx
	jnz	7b
10:	mov	%esi,(%rsp)			# the next piece ends here
	cmpl	$0,16(%rsp)
	je	13f
	call	MakeString
11:	mov	24(%rsp),%edx
	call	*vCons(%rbp)
	mov	%eax,24(%rsp)
	jmp	5b
12:	cmp	(%rsp),%esi			# anything left?
	jne	10b
	add	$24,%rsp
	pop	%r9				# the list
	pop	%rax
	call	*vFree(%rbp)
	mov	%r9d,%eax
	ret
13:	movzbl	(%rsi),%eax			# UTF-8 to a number
	inc	%esi
	cmp	$0xc0,%al
	jb	15f
	and	$0x1f,%eax
	cmpb	$0xe0,-1(%rsi)
	jb	14f
	and	$0x0f,%eax
14:	cmp	%edi,%esi
	jae	15f
	movzbl	(%rsi),%edx
	inc	%esi
	and	$0x3f,%edx
	shl	$6,%eax
	or	%edx,%eax
	jmp	14b
15:	call	BoxInt
	jmp	11b

// ExplodeList(ax = a list, owned, dx = n)
ExplodeList:
	push	%rax				# the list, emptied as it goes
	push	%rdx				# n
	xchg	%eax,%esi
	lea	oEmpty(%rbp),%eax
	push	%rax				# the pieces, last first
1:	test	%esi,%esi
	jns	4f
	lea	oEmpty(%rbp),%edx		# a piece, last first
	mov	8(%rsp),%r9d
2:	push	%rdx
	call	*vTake(%rbp)
	pop	%rdx
	call	*vCons(%rbp)
	xchg	%eax,%edx
	dec	%r9d
	jz	3f
	test	%esi,%esi
	js	2b
3:	xchg	%eax,%edx
	call	Reverse
	pop	%rdx
	call	*vCons(%rbp)
	push	%rax
	jmp	1b
4:	pop	%rax
	call	Reverse
	xchg	%eax,%r9d
	pop	%rdx
	pop	%rax
	call	*vFree(%rbp)
	mov	%r9d,%eax
	ret

// Reverse(ax = a list): the same cells, the other way round.
Reverse:
	lea	oEmpty(%rbp),%edx
1:	test	%eax,%eax
	jns	2f
	mov	4(%rax),%edi
	mov	%edx,4(%rax)
	mov	%eax,%edx
	mov	%edi,%eax
	jmp	1b
2:	mov	%edx,%eax
	ret

// (dolist (x list [break]) body...) and (dostring (c string [break]) body...),
// as newLISP's: x is each element, c each code point; $idx counts; where break
// is true the loop ends with its value.
DoList:	call	*vNext(%rbp)			# (x list [break])
	push	$0				# $idx
	push	%rbp				# the result so far
	push	%rsi				# body
	xchg	%eax,%esi
	call	*vNext(%rbp)
	push	%rax				# x
	call	*vNext(%rbp)			# the list's expression
	push	%rsi				# break
	call	*vEvalAx(%rbp)
	cmpl	$0,40(%rsp)			# dostring: its code points
	je	2f
	cmp	%ebp,%eax
	jae	2f
	test	$1,%al
	jz	2f
	xor	%edx,%edx
	call	ExplodeString
2:	push	%rax				# the list, emptied as it goes
	push	%rax				# where we are in it
// 0 here, 8 list, 16 break, 24 x, 32 body, 40 result, 48 $idx, 56 which
	mov	24(%rsp),%eax
	cmp	vEnd(%rbp),%eax			# signed: not a user's symbol
	jl	7f
3:	cmpb	$0,oState(%rbp)
	jne	7f
	mov	(%rsp),%esi
	test	%esi,%esi
	jns	7f
	call	*vTake(%rbp)
	mov	%esi,(%rsp)
	mov	24(%rsp),%edi
	call	BindOne
	mov	48(%rsp),%rax
	incq	48(%rsp)
	call	BoxInt
	mov	$kIdx,%edi
	call	BindOne
	mov	16(%rsp),%esi
	test	%esi,%esi
	jns	4f
	mov	(%rsi),%eax
	call	*vEvalAx(%rbp)
	call	*vFalsy(%rbp)
	jbe	4f
	push	%rax				# true: it is the result
	mov	48(%rsp),%eax
	call	*vFree(%rbp)
	pop	%rax
	mov	%eax,40(%rsp)
	jmp	7f
4:	mov	40(%rsp),%eax
	mov	32(%rsp),%esi
5:	test	%esi,%esi
	jns	6f
	call	*vFree(%rbp)
	mov	(%rsi),%eax
	call	DropAx
	mov	4(%rsi),%esi
	jmp	5b
6:	mov	%eax,40(%rsp)
	mov	kLazy-4,%edi
	mov	%edi,44(%rsp)
	jmp	3b
7:	pop	%rax
	pop	%rax
	call	*vFree(%rbp)			# the emptied list
	add	$24,%rsp
	pop	%rax				# the result
	add	$16,%rsp
	cmp	$kLazy,%eax
	jne	8f
	shr	$32,%rax
	mov	-4(%rax),%eax
	jmp	*vCopy(%rbp)
8:	ret

// (cpuid leaf [subleaf]): (eax ebx ecx edx).
DoCpuid:
	call	Num
	push	%rax
	xor	%eax,%eax
	test	%esi,%esi
	jns	1f
	call	Num
1:	pop	%rdx
	push	%rbx				# the core's
	push	%rcx
	mov	%eax,%ecx
	mov	%edx,%eax
	cpuid
	sub	$16,%rsp
	mov	%eax,(%rsp)
	mov	%ebx,4(%rsp)
	mov	%ecx,8(%rsp)
	mov	%edx,12(%rsp)
	mov	16(%rsp),%rcx
	lea	oEmpty(%rbp),%eax
	push	$3
	pop	%rbx
2:	push	%rax				# the list
	mov	8(%rsp,%rbx,4),%eax
	call	BoxInt
	pop	%rdx
	call	*vCons(%rbp)
	dec	%ebx
	jns	2b
	add	$24,%rsp
	pop	%rbx
	ret

// (cpymem from to bytes), newLISP's.
DoCpymem:
	call	Num
	push	%rax
	call	Num
	push	%rax
	call	Num
	pop	%rdi
	pop	%rsi
	test	%rax,%rax
	jle	1f
	push	%rcx
	mov	%rax,%rcx
	rep	movsb
	pop	%rcx
1:	lea	oTrue(%rbp),%eax
	ret

// (inb port), (inw port), (outb port value): the processor's ports, which only
// the bare machine lets a program at.
DoInb:	call	Num
	xchg	%eax,%edx
	xor	%eax,%eax
	in	%dx,%al
	jmp	BoxInt
DoInw:	call	Num
	xchg	%eax,%edx
	xor	%eax,%eax
	in	%dx,%ax
	jmp	BoxInt
DoOutb:	call	Num
	push	%rax
	call	Num
	pop	%rdx
	out	%al,%dx
	jmp	BoxInt

	.endif

// An entry is the handler's distance from Lisp, high byte first, and the name.
// That byte is below 0x20, as no name's byte is, so it ends the name before
// it.  A symbol read later is its 4-byte value, the name and a NUL.
	.macro	ref handler
	.byte	(\handler-Lisp)>>8, (\handler-Lisp)&255
	.endm
	.macro	builtin handler, name
	ref	\handler
	.ascii	"\name"
	.endm

// ------------------------------------------------------------ symbol table
// It must end the image: symbols are appended to it.  Special forms come
// before kFunctions.


kEscapes:				# letter, byte
	.byte	'"','"', '\\','\\', 'n',10,'r',13,'t',9,'b',8,'f',12,0

kVTableInit:
	.word	Chars-Lisp
	.word	Falsy-Lisp
	.word	PutChar-Lisp
	.word	Eval-Lisp
	.word	Advance-Lisp
	.word	Take-Lisp
	.word	EvalAx-Lisp
	.word	EvalNext-Lisp
	.word	Copy-Lisp
	.word	Cons-Lisp
	.word	Free-Lisp
	.word	Next-Lisp
kTableInit:
	ref	RetNil
kNilInit:
	.ascii	"nil"
	ref	RetNil
kEmptyInit:
	.ascii	"()"
	ref	RetNil
kTrueInit:
	.ascii	"true"
	ref	FQuote
kQuoteInit:
	.ascii	"quote"
	ref	FLambda
kLambdaInit:
	.ascii	"lambda"
	builtin	FDefine, define
	ref	FSet
kSetInit:
	.ascii	"set"
	builtin	FIf, if
	builtin	FCond, cond
	builtin	FLet, let
	builtin	Body, begin
	builtin	FWhile, while
	builtin	FAnd, and
	builtin	FOr, or
	builtin	FPush, push
	ref	FPop
kPopInit:
	.ascii	"pop"
	builtin	FCatch, catch
	builtin	FEval, eval
	builtin	FApply, apply
	.ifdef	PAGE2
	ref	FLambda
kLambdaMacroInit:
	.ascii	"lambda-macro"
	builtin	FDefineMacro, define-macro
	builtin	FSetq, setq
	builtin	FContext, context
	.ifdef	PAGE3
	builtin	FDoList, dolist
	builtin	FDoString, dostring
	.endif
	.endif
	ref	FFirst
kFunctionsInit:
	.ascii	"first"
	.ifdef	PAGE2
	builtin	FArgs, args
	builtin	FContextP, "context?"
	builtin	FGlobal, global
	builtin	FSym, sym
	builtin	FSymbols, "$symbols"
	builtin	FDelete, delete
	builtin	FPeek, peek
	builtin	FPoke, poke
	builtin	FReadKey, "read-key"
	builtin	Rel, "<>"
	builtin	FLoad, load
	builtin	FReadFile, "read-file"
	builtin	FWriteFile, "write-file"
	builtin	FMulDiv, "*/"
	builtin	FExit, exit
	builtin	FExit, halt
	builtin	FReboot, reboot
	builtin	FBitAnd, "&"
	builtin	FBitOr, "|"
	builtin	FBitXor, "^"
	builtin	FBitNot, "~"
	builtin	FShl, "<<"
	builtin	FShr, ">>"
	.endif
	.ifdef	PAGE3
	builtin	FAddF, add
	builtin	FSubF, sub
	builtin	FMulF, mul
	builtin	FDivF, div
	builtin	FModF, mod
	builtin	FFloat, float
	builtin	FFloatP, "float?"
	builtin	FIntegerP, "integer?"
	builtin	FSqrt, sqrt
	builtin	FAbs, abs
	builtin	FFloor, floor
	builtin	FCeil, ceil
	builtin	FRound, round
	builtin	FPowF, pow
	builtin	FExp, exp
	builtin	FLog, log
	builtin	FSin, sin
	builtin	FCos, cos
	builtin	FTan, tan
	builtin	FMinF, min
	builtin	FMaxF, max
	builtin	FExplode, explode
	builtin	FCpuid, cpuid
	builtin	FCpymem, cpymem
	builtin	FInb, inb
	builtin	FInw, inw
	builtin	FOutb, outb
	.endif
	builtin	FRest, rest
	builtin	FCons, cons
	builtin	FList, list
	builtin	Rel, "="
	builtin	FAtom, "atom?"
	builtin	FNot, not
	builtin	Read, read
	builtin	FPrint, print
	builtin	FPrintln, println
	builtin	FAdd, "+"
	builtin	FSub, "-"
	builtin	FMul, "*"
	builtin	FDiv, "/"
	builtin	FMod, "%"
	builtin	Rel, "<"
	builtin	Rel, ">"
	builtin	Rel, "<="
	builtin	Rel, ">="
	builtin	FLength, length
	builtin	FAppend, append
	builtin	FString, string
	builtin	FInt, int
	builtin	FUtf8p, "utf8?"
	builtin	FThrow, throw
// Messages are entries too: above nil, so that each is a symbol.
	ref	RetNil
kPopRunningInit:
	.ascii	"ERR: pop of running code"
	.ifdef	PAGE2
	ref	RetNil
kInUseInit:
	.ascii	"ERR: in use"
	ref	RetNil
kOverflowInit:
	.ascii	"ERR: overflow"
	.endif
	ref	RetNil
kNoCatchInit:
	.ascii	"ERR: throw without catch"
	ref	RetNil
kDivZeroInit:
	.ascii	"ERR: division by zero"
	ref	RetNil
kNotNumberInit:
	.ascii	"ERR: number expected"
	ref	RetNil
kBadUtf8Init:
	.ascii	"ERR: invalid UTF-8"
	ref	RetNil
kTooLongInit:
	.ascii	"ERR: string too long"
	.ifdef	PAGE2
kSymEnd:
	.byte	0				# ends the last builtin
	.long	0				# its value, () at startup
lArgs:	.ascii	"$args"
	.byte	0
	.long	0				# nil at startup
lIt:	.ascii	"$it"
	.byte	0
	.long	0
lIdx:	.ascii	"$idx"
	.byte	0
	.long	0				# the current context
lCtx:	.ascii	"$ctx"
	.byte	0
	.long	0				# the names seen in every context
lGlobals:
	.ascii	"$global"
	.byte	0
	.long	0				# MAIN, a context: itself
lMain:	.ascii	"MAIN"
	.byte	0
	.long	0				# what calling a context runs
lDict:	.ascii	"$dict"
	.byte	0
	.long	0				# what Tab calls
lTab:	.ascii	"$tab-completion"
	.byte	0
	.long	0				# what reads a line
lRead:	.ascii	"$read-line"
	.byte	0
	.long	0				# the list of a discarded push
lLazy:	.ascii	" push"
	.endif
kTableEnd:
	.byte	0				# ends the last name

	.if	(kTableInit-kNilInit-oTable) | (kTrueInit-kNilInit-oTrue) | (kQuoteInit-kNilInit-oQuote) | (kEmptyInit-kNilInit-oEmpty)
	.error	"symbol offsets are wrong"
	.endif
	.if	(kLambdaInit-kNilInit-oLambda) | (kPopInit-kNilInit-oPop)
	.error	"symbol offsets are wrong"
	.endif
	.ifdef	PAGE2
	.if	kLambdaMacroInit-kNilInit-oLambdaMacro
	.error	"lambda-macro offset is wrong"
	.endif
	.endif
