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
	xor	%r15d,%r15d			# Intern creates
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
	mov	%ecx,%edi
1:	mov	%bl,%al
	cmp	$' ',%al
	jbe	2f
	stosb
	xchg	%eax,%esi
2:	call	*vAdvance(%rbp)			# al = the byte just used
	cmp	$' ',%al
	jbe	1b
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

// Advance: al = the lookahead byte, bl = the next one, echoed.  It comes
// from the source at r14 up to its NUL, then from the console.
Advance:mov	(%r14),%al
	test	%al,%al
	jz	5f
	inc	%r14d
	jmp	6f
5:	call	RawGet
6:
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
	call	*vPutChar(%rbp)			# echo; CR becomes LF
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
	.ifdef	PAGE2
	test	%r15b,%r15b			# only looking: none
	jz	7f
	xor	%eax,%eax
	jmp	4f
7:
	.endif
	mov	%ebp,-4(%rdi)			# a new symbol is nil
	rep	movsb
4:	pop	%rcx
	ret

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

// ($symbols context): its symbols, in no useful order.  MAIN's: details tbd.
FSymbols:
	call	*vNext(%rbp)
	cmp	%ebp,%eax
	jne	1f
	mov	kCtx-4,%eax
1:	lea	oEmpty(%rbp),%edx
	cmp	vEnd(%rbp),%eax
	jl	7f
	push	%rdx				# the result
	mov	%eax,%edx
	mov	$kLiveEnd+1,%esi
2:	add	$4,%esi
	cmpb	$0,(%rsi)
	je	6f
	mov	%esi,%edi
	push	%rdx
3:	mov	(%rdx),%al
	cmp	$0x20,%al
	jb	4f
	cmp	%al,(%rdi)
	jne	5f
	inc	%edx
	inc	%edi
	jmp	3b
4:	cmpb	$':',(%rdi)
	jne	5f
	mov	8(%rsp),%edx			# cons it on the result
	mov	%esi,%eax
	call	*vCons(%rbp)
	mov	%eax,8(%rsp)
5:	pop	%rdx
8:	lodsb
	test	%al,%al
	jnz	8b
	jmp	2b
6:	pop	%rax
	ret
7:	mov	%edx,%eax
	ret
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
	.ifdef	PAGE2
	jmp	Resolve
	.else
	jmp	Intern
	.endif

// {raw text}, in which braces nest.
ReadBraces:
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
	call	IntOf
	test	%rax,%rax
	jns	1f
	push	%rax
	mov	$'-',%al
	call	*vPutChar(%rbp)
	pop	%rax
	neg	%rax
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
	cmpb	$0,(%r14)			# nothing shows while the
	jnz	CharRet				# library is read
	cmp	$'\r',%al
	jne	1f
	call	RawPut
	mov	$'\n',%al
1:	jmp	RawPut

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
//	48 saves		(symbol old symbol old ...)
// A frame made while arguments are evaluated has only the first five.

RetNil0:mov	%ebp,%eax
	ret

Eval:	cmpb	$0,oState(%rbp)			# Eval(si): eax, owned
	jne	RetNil0
	test	%esi,%esi
	jns	Step				# a symbol needs no frame
	push	%rbp
	push	$0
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

CopyBox:cmp	%ebp,%eax
	jae	2f				# a symbol
	test	$1,%al
	jnz	1f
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
	call	*vEvalAx(%rbp)
	mov	4(%rsi),%esi			# the next one is read after
	test	%esi,%esi
	jns	LX2				# it became the last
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
	call	*vEval(%rbp)
	call	*vFalsy(%rbp)
	jbe	2f
	call	*vFree(%rbp)
	.ifdef	PAGE2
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
	call	*vEvalAx(%rbp)
	mov	4(%rsi),%esi			# the next one is read after
	jmp	3b
4:	mov	%eax,16(%rsp)
	pop	%rsi
	pop	%rax
	jmp	1b
2:	pop	%rsi
	pop	%rax
	pop	%rax
	.ifdef	PAGE2
	pop	%rdx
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
// letter '=' allows equal too.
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
	cmp	$'=',%al
	jne	4f
	cmp	%al,1(%rsp)
	jne	4f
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

Arith:	call	Num
	test	%esi,%esi
	js	1f
	cmpl	$SubOp,(%rsp)			# (- x) negates
	jne	1f
	neg	%rax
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

// Num(si): rax = the next argument, which must be an integer.
Num:	call	*vNext(%rbp)
IntOf:	cmp	%ebp,%eax
	jae	1f
	test	$1,%al
	jnz	1f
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
	jmp	*vCopy(%rbp)
1:	call	*vChars(%rbp)
	movb	$0,(%rdi)
	call	ParseNum
	jnc	JBoxInt
	jmp	LX6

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
	cmpb	$0,(%rsi)
	je	5f
	mov	-4(%rsi),%eax
	call	Count
4:	lodsb
	test	%al,%al
	jnz	4b
	jmp	3b
5:	pop	%rcx
	mov	%ecx,%eax
	sub	Base(%rip),%eax
	shr	$3,%eax
	cmp	%r8d,%eax
	je	6f
	mov	$'!',%al
	call	PutChar
6:	ret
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
