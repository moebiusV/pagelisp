// sectorlisp for x86-64: the evaluator, reader and printer.
//
// Derived from sectorlisp.S, ISC licence, see ../COPYING:
// Copyright 2020 Justine Alexandra Roberts Tunney
// Copyright 2021 Alain Greppin
// Some size optimisations by Peter Ferrie
// Copyright 2022 Hikaru Ikuta
// Copyright 2026 David Walther
//
// A value is a 32-bit address.  An atom is the address of its string, below
// 0x80000000; a cons is the address of two 32-bit words, at 0x80000000 or
// above, so the sign bit is the type tag.  NIL is the address of the string
// "NIL", the first entry of the symbol table, which ends this file; new
// symbols are appended after it.  Cells grow upward.
//
// ebp NIL    ecx next free cell    edx environment    bl lookahead
//
// The platform supplies RawGet (byte in %al) and RawPut (byte from %al), both
// preserving every other register, and enters at Lisp with %ecx at the
// bottom of the cell memory and a stack.

	.code64
	.text
	.globl	Lisp, kEnd

// Offsets of the builtin names from NIL.  They are numbers here, checked at
// the end of the file, because the assembler gives a forward difference of
// labels four bytes where one will do.
	.set	oDot, -6
	.set	oCr, -2
	.set	oT, 4
	.set	oRead, 17
	.set	oPrint, 22
	.set	oCar, 28
	.set	oCons, 36
	.set	oAtom, 44

Lisp:	mov	$kNil,%ebp
	xor	%ebx,%ebx
Main:	mov	$'\r',%al
	call	PutChar
	call	Read
	mov	%ebp,%edx			# empty environment
	call	Eval
	xchg	%eax,%esi
	call	PrintObject
	jmp	Main

GetToken:					# -> al, token at (cx)..(di)
	mov	%ecx,%edi
1:	mov	%bl,%al
	cmp	$' ',%al
	jbe	2f
	stosb
	mov	%eax,%esi
2:	call	RawGet
	call	PutChar				# echo; CR becomes LF
	xchg	%eax,%ebx			# al = the byte just used
	cmp	$' ',%al
	jbe	1b
	cmp	$')',%al
	jbe	3f
	cmp	$')',%bl
	ja	1b
3:	movb	$0,(%rdi)
	xchg	%esi,%eax
	ret

PutChar:call	RawPut
	cmp	$'\r',%al
	jne	1f
	mov	$'\n',%al
	call	RawPut
1:	ret

PrintList:
	mov	$'(',%al
1:	mov	4(%rsi),%edi
	push	%rdi
	mov	(%rsi),%esi
	call	PutObject
	mov	$' ',%al
	pop	%rsi
	test	%esi,%esi
	js	1b
	cmp	%ebp,%esi
	je	2f
	push	%rsi
	lea	oDot(%rbp),%esi		# U+2219, the dot of a pair
	call	PrintObject
	pop	%rsi
	call	PrintObject
2:	mov	$')',%al
	jmp	PutChar

PutObject:					# PutObject(al, si)
	call	PutChar
PrintObject:					# PrintObject(si)
	test	%esi,%esi
	js	PrintList
	lodsb
	test	%al,%al
	jnz	PutObject
	ret

Gc:	cmp	%edx,%edi			# Gc(di, A=dx, B=si): eax
	jb	RetDi				# older than the evaluation
	mov	4(%rdi),%eax
	push	%rax
	mov	(%rdi),%edi
	call	Gc
	pop	%rdi
	push	%rax
	call	Gc
	pop	%rdi
	call	Cons
	sub	%esi,%eax
	add	%edx,%eax
	ret

Evlis:	cmp	%ebp,%edi			# Evlis(di, env dx): eax
	je	RetDi
	mov	4(%rdi),%eax
	push	%rax
	mov	(%rdi),%eax
	call	Eval
	pop	%rdi
	push	%rax
	call	Evlis
xCons:	pop	%rdi
Cons:	xchg	%edi,%ecx			# Cons(di, ax): eax
	mov	%ecx,(%rdi)
	mov	%eax,4(%rdi)
	lea	8(%rdi),%ecx
RetDi:	xchg	%edi,%eax
	ret

GetList:call	GetToken
	cmp	$')',%al
	je	RetNil
	call	GetObject
	push	%rax
	call	GetList
	jmp	xCons

Read:	call	GetToken
GetObject:					# GetObject(al): eax
	cmp	$'(',%al
	je	GetList

Intern:	push	%rcx				# Intern(cx..di): eax
	sub	%ecx,%edi
	inc	%edi
	mov	%edi,%r8d			# length with the NUL
	mov	%ebp,%edi
1:	pop	%rsi
	push	%rsi
	mov	%r8d,%ecx
	mov	%edi,%eax
	cmpb	$0,(%rdi)
	je	2f
	repe	cmpsb
	je	3f
	dec	%edi
	xor	%eax,%eax
4:	scasb
	jne	4b
	jmp	1b
2:	rep	movsb
3:	pop	%rcx
	ret

Resolve:add	%ebp,%eax			# the atom again
	push	%rsi
	call	Assoc
	pop	%rsi
Apply:	test	%eax,%eax			# Apply(fn=ax, x=si, a=dx)
	js	Lambda
Builtin:sub	%ebp,%eax			# offset in the symbol table
	cmp	$oAtom,%eax		# ATOM is the last builtin
	ja	Resolve
	mov	(%rsi),%edi			# di = car(x)
	je	IfAtom
	cmp	$oPrint,%al
	je	IfPrint
	cmp	$oRead,%al
	je	Read
	cmp	$oCar,%al
	je	Car
	cmp	$oCons,%al
	jb	Cdr
	mov	4(%rsi),%esi			# flags still those of CONS
	lodsl					# ax = cadr(x)
	je	Cons
	cmp	%edi,%eax			# EQ
	jne	RetNil
RetT:	lea	oT(%rbp),%eax
	ret
IfAtom:	test	%edi,%edi
	jns	RetT
RetNil:	mov	%ebp,%eax
	ret

IfPrint:cmp	%ebp,%esi			# no argument: a new line
	jne	1f
	lea	oCr(%rbp),%edi
1:	mov	%edi,%esi
	call	PrintObject
	jmp	RetNil

Lambda:	xchg	%eax,%edi
	mov	4(%rdi),%edi			# cdr(fn)
	push	%rdi
	mov	(%rdi),%edi			# the parameters
Pairlis:cmp	%ebp,%edi
	je	EvCadr
	mov	4(%rdi),%eax
	push	%rax
	lodsl					# ax = car(y)
	mov	(%rdi),%edi
	mov	(%rsi),%esi			# cdr(y)
	call	Cons
	xchg	%eax,%edi
	xchg	%edx,%eax
	call	Cons
	xchg	%eax,%edx
	pop	%rdi
	jmp	Pairlis

Assoc:	mov	%edx,%esi			# Assoc(ax, env dx): eax
1:	mov	(%rsi),%edi
	mov	4(%rsi),%esi
	cmp	%eax,(%rdi)
	jne	1b
	.byte	0xa9				# test $imm32: skips Cadr
Cadr:	mov	4(%rdi),%edi
	.byte	0x3c				# cmp $imm8: skips Cdr
Cdr:	scasl
Car:	mov	(%rdi),%eax
	ret

1:	mov	4(%rdi),%edi
Evcon:	push	%rdi
	mov	(%rdi),%esi
	lodsl					# caar(c)
	call	Eval
	pop	%rdi
	cmp	%ebp,%eax
	je	1b
	mov	(%rdi),%edi
	push	%rdi
EvCadr:	pop	%rdi
	call	Cadr

Eval:	cmp	%ebp,%eax			# Eval(ax, env dx): eax
	je	1f
	test	%eax,%eax
	jns	Assoc
	xchg	%eax,%esi
	lodsl					# car(e)
	mov	(%rsi),%edi			# cdr(e)
	cmp	$kQuote,%eax
	je	Car
	cmp	$kCond,%eax
	je	Evcon
	push	%rdx				# environment
	push	%rcx				# A: cells before
	push	%rax
	call	Evlis
	xchg	%eax,%esi
	pop	%rax
	call	Apply
	pop	%rdx				# A
	mov	%ecx,%esi			# B: cells after
	xchg	%eax,%edi
	call	Gc				# copy the result above B
	mov	%edx,%edi
	sub	%esi,%ecx
	rep	movsb				# and slide it down to A
	mov	%edi,%ecx
	pop	%rdx
1:	ret

// The symbol table.  It must end the image: symbols are appended to it.
kDot:	.byte	0xe2,0x88,0x99,0
kCr:	.asciz	"\r"
kNil:	.asciz	"NIL"
kT:	.asciz	"T"
kQuote:	.asciz	"QUOTE"
kCond:	.asciz	"COND"
kRead:	.asciz	"READ"				# from here the order matters
kPrint:	.asciz	"PRINT"
kCar:	.asciz	"CAR"
kCdr:	.asciz	"CDR"
kCons:	.asciz	"CONS"
kEq:	.asciz	"EQ"
kAtom:	.asciz	"ATOM"
	.byte	0
kEnd:

	.if	(kDot-kNil-oDot) | (kCr-kNil-oCr) | (kT-kNil-oT) | (kRead-kNil-oRead) | (kPrint-kNil-oPrint)
	.error	"builtin offsets are wrong"
	.endif
	.if	(kCar-kNil-oCar) | (kCons-kNil-oCons) | (kAtom-kNil-oAtom)
	.error	"builtin offsets are wrong"
	.endif
