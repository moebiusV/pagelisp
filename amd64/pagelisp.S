// pagelisp for x86-64: a small Lisp with newLISP semantics.
//
// Begun from sectorlisp, ISC licence, see ../COPYING:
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
// ebp nil    ecx top of the cells    bl lookahead
// Eval, Step, Copy, Cons and the printer keep ecx, ebp and ebx only.
//
// The platform supplies RawGet (byte in %al) and RawPut (byte from %al), both
// preserving every other register, and enters at Lisp with %ecx at the
// bottom of the cell memory, %bl zero and a stack.

	.code64
	.text
	.globl	Lisp, kEnd

// Variables before "nil" in the symbol table.
	.set	oFree, -6			# the free list
	.set	oState, -10			# 0, ERROR or THROWN
	.set	oThrown, -14			# the message, or what was thrown
	.set	ERROR, 1
	.set	THROWN, 2
// While oState is not 0, Eval gives nil and nothing is changed, so every call
// returns the ordinary way, until a catch or the top level takes it.

Lisp:	mov	$kNil,%ebp
	.ifdef	CHECK
	mov	%ecx,Base(%rip)
	.endif
Main:	mov	$'\r',%al
	call	PutChar
	call	Read
	push	%rax
	xchg	%eax,%esi
	call	Eval
	push	%rax
	xchg	%eax,%esi
	cmpb	$0,oState(%rbp)
	je	2f
	mov	oThrown(%rbp),%esi		# an error nobody caught
	cmpb	$ERROR,oState(%rbp)
	je	1f
	xchg	%esi,%eax
	call	Free				# what was thrown
	mov	$kNoCatch,%esi
1:	movb	$0,oState(%rbp)
2:	call	PrintObject
	pop	%rax
	call	Free
	pop	%rax
	call	Free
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

Read:	call	GetToken
GetObject:					# GetObject(al): eax
	cmp	$'(',%al
	je	GetList
	cmp	$'\'',%al
	jne	Intern
	call	Read
	mov	%ebp,%edx
	call	Cons
	xchg	%eax,%edx
	mov	$kQuote,%eax
	jmp	Cons

GetList:call	GetToken
	cmp	$')',%al
	je	RetNil
	call	GetObject
	push	%rax
	call	GetList
	xchg	%eax,%edx
	pop	%rax
	jmp	Cons

Intern:	push	%rcx				# Intern(cx..di): eax
	sub	%ecx,%edi
	inc	%edi
	mov	%edi,%edx			# length with the NUL
	mov	$kTable,%edi
1:	cmp	$kEnd,%edi			# builtins have 2 bytes before
	jb	2f				# the name, others 4
	add	$2,%edi
2:	add	$2,%edi
	pop	%rsi
	push	%rsi
	mov	%edx,%ecx
	mov	%edi,%eax
	cmpb	$0,(%rdi)
	je	3f
	repe	cmpsb
	je	4f
	dec	%edi
	xor	%eax,%eax
5:	scasb
	jne	5b
	jmp	1b
3:	mov	%ebp,-4(%rdi)			# a new symbol is nil,
	mov	(%rsi),%ax			# a number is itself
	cmp	$'-',%al
	jne	6f
	mov	%ah,%al
6:	sub	$'0',%al
	cmp	$9,%al
	ja	7f
	mov	%edi,-4(%rdi)
7:	mov	%edi,%eax
	rep	movsb
4:	pop	%rcx
	ret

// ---------------------------------------------------------------- printer

PrintList:
	mov	$'(',%al
1:	call	PutChar
	call	Next
	push	%rsi
	xchg	%eax,%esi
	call	PrintObject
	pop	%rsi
	mov	$' ',%al
	test	%esi,%esi
	js	1b
	mov	$')',%al
	jmp	PutChar

PrintObject:					# PrintObject(si)
	test	%esi,%esi
	js	PrintList
1:	lodsb
	test	%al,%al
	jz	2f
	call	PutChar
	jmp	1b
2:	ret

PutChar:cmp	$'\r',%al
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
	jns	1f
	xchg	%eax,%edi
	mov	4(%rdi),%eax
	push	%rax				# the cdr
	mov	oFree(%rbp),%eax
	xchg	%eax,(%rdi)			# link; ax = the car
	mov	%edi,oFree(%rbp)
	call	Free
	pop	%rax
	jmp	Free
1:	ret

Copy:	test	%eax,%eax			# Copy(ax): eax
	jns	1f
	mov	(%rax),%edx
	mov	4(%rax),%eax
	push	%rdx
	call	Copy				# the cdr
	pop	%rdx
	push	%rax
	xchg	%eax,%edx
	call	Copy				# the car
	pop	%rdx
	jmp	Cons
1:	ret

// Next(si): ax = the car or nil, si = the cdr.  The cell keeps its car.
Next:	mov	%ebp,%eax
	test	%esi,%esi
	jns	1f
	mov	(%rsi),%eax
	mov	4(%rsi),%esi
1:	ret

// Take(si): as Next, but the car moves to the caller and the cell gets nil.
Take:	mov	%ebp,%eax
	test	%esi,%esi
	jns	1f
	xchg	%eax,(%rsi)
	mov	4(%rsi),%esi
1:	ret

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

Eval:	cmpb	$0,oState(%rbp)			# Eval(si): eax, owned
	jne	RetNil
	test	%esi,%esi
	jns	Step				# a symbol needs no frame
	push	%rbp
	push	$0
	push	$0
	push	%rsi
	push	%rbp
	push	$0
	pushq	Frames(%rip)
	mov	%rsp,Frames(%rip)
	call	Step
1:	mov	Frames(%rip),%rdi
	mov	40(%rdi),%esi
	test	%esi,%esi
	jns	2f
	mov	4(%rsi),%esi			# was the body added to?
	test	%esi,%esi
	jns	2f
	call	Free
	call	Body
	jmp	1b
2:	push	%rax				# the value
	mov	48(%rdi),%esi
3:	test	%esi,%esi			# restore the bindings
	jns	4f
	call	Take
	mov	%eax,%edi			# symbol
	call	Take				# old value
	xchg	%eax,-4(%rdi)
	call	Free
	jmp	3b
4:	mov	Frames(%rip),%rdi
	mov	48(%rdi),%eax
	call	Free
	mov	Frames(%rip),%rdi
	mov	16(%rdi),%eax
	call	Free
	pop	%rax
	popq	Frames(%rip)
	add	$48,%rsp
	ret

Step:	mov	%esi,%eax			# Step(si): eax
	test	%esi,%esi
	js	1f
	cmp	$kEnd,%eax			# builtins are themselves
	jb	RetAx
	mov	-4(%rax),%eax
	jmp	Copy
1:	lodsl					# ax = the head
	mov	(%rsi),%esi			# si = the arguments
	cmp	$kEnd,%eax			# signed: a user's symbol,
	jl	2f
	cmpl	$0,-4(%rax)			# holding a list, is a function
	jns	2f				# that runs where it is
	mov	-4(%rax),%eax
	mov	%ebp,%edx			# nothing to free after
	jmp	Call
2:	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	cmp	$kFunctions,%eax		# unsigned: cells are above
	jb	Dispatch			# a special form
	mov	%eax,%edx			# ours to free after
// Call(function ax, arguments si, to free dx)
Call:	push	$0
	push	$0
	push	%rdx
	push	%rax
	pushq	Frames(%rip)
	mov	%rsp,Frames(%rip)
	call	Evlis
	xchg	%eax,%esi			# the argument values
	popq	Frames(%rip)
	pop	%rax				# the function
	pop	%rdx
	add	$16,%rsp
	cmpb	$0,oState(%rbp)
	jne	Drop
// Invoke(function ax, values si, to free dx)
Invoke:	test	%eax,%eax
	js	Lambda
	cmp	$kEnd,%eax
	jl	1f
	mov	-4(%rax),%eax			# a function's name
	test	%eax,%eax
	js	Lambda
	jmp	Drop				# not a function
1:	push	%rsi
	push	%rdx
	call	Dispatch
	pop	%rdx
	pop	%rsi
	push	%rax
	call	2f
	pop	%rax
	ret
Drop:	call	2f
	jmp	RetNil
2:	push	%rdx
	mov	%esi,%eax
	call	Free				# the values
	pop	%rax
	jmp	Free

// A call of a list.  The activation takes it over: what it held to free can
// no longer be run.
Lambda:	push	%rax				# the function
	push	%rsi				# the values
	mov	Frames(%rip),%rdi
	mov	16(%rdi),%eax
	movl	$0,40(%rdi)
	push	%rdx
	call	Free
	pop	%rdx
	mov	Frames(%rip),%rdi
	mov	%edx,16(%rdi)
	pop	%rdx				# the values
	pop	%rax
	mov	%eax,8(%rdi)
	xchg	%eax,%esi
	call	Next				# "lambda"
	call	Next				# ax = params, si = body
	push	%rsi
	push	%rdx
	xchg	%eax,%edi
	mov	%edx,%esi
	call	Bind
	pop	%rax
	call	Free				# the list of values
	pop	%rsi
// Body(si): run a list of expressions, the last in this activation.
Body:	mov	%ebp,%eax
	test	%esi,%esi
	jns	RetAx
1:	mov	4(%rsi),%eax
	test	%eax,%eax
	jns	2f
	push	%rsi				# the cell
	mov	(%rsi),%esi
	call	Eval
	pop	%rsi
	mov	4(%rsi),%esi			# the next one is read after
	test	%esi,%esi
	jns	RetAx				# it became the last
	call	Free
	jmp	1b
2:	mov	Frames(%rip),%rdi
	mov	%esi,40(%rdi)
	mov	(%rsi),%esi
	mov	%esi,32(%rdi)
	jmp	Step

// Bind(params di, values si): the values move into the symbols, and the old
// ones into the activation, once for each symbol.
Bind:	test	%edi,%edi
	jns	RetAx
	mov	(%rdi),%eax			# the parameter
	mov	4(%rdi),%edi
	push	%rdi
	push	%rax
	call	Take				# its value
	pop	%rdi
	cmp	$kEnd,%edi			# signed: not a builtin,
	jg	1f				# not a list
	call	Free
	jmp	4f
1:	mov	Frames(%rip),%r8
	mov	48(%r8),%edx
	mov	%edx,%r9d
2:	test	%r9d,%r9d			# saved here already?
	jns	3f
	cmp	%edi,(%r9)
	je	5f
	mov	4(%r9),%r9d
	mov	4(%r9),%r9d
	jmp	2b
3:	push	%rdi
	xchg	%eax,-4(%rdi)
	call	Cons				# (old . saves)
	xchg	%eax,%edx
	pop	%rax
	call	Cons				# (symbol old . saves)
	mov	Frames(%rip),%r8
	mov	%eax,48(%r8)
	jmp	4f
5:	xchg	%eax,-4(%rdi)
	call	Retire				# may be the running function
4:	pop	%rdi
	jmp	Bind

Evlis:	mov	%ebp,%eax			# Evlis(si): eax, owned
	test	%esi,%esi
	jns	RetAx
	mov	4(%rsi),%eax
	push	%rax
	mov	(%rsi),%esi
	call	Eval
	pop	%rsi
	push	%rax
	call	Evlis
	xchg	%eax,%edx
	pop	%rax
	jmp	Cons

// Retire(ax): free a value a symbol no longer holds, unless a frame is running
// it: then the outermost such frame frees it.
Retire:	xor	%r8d,%r8d
	mov	Frames(%rip),%rdi
1:	test	%rdi,%rdi
	jz	3f
	cmp	%eax,8(%rdi)
	jne	2f
	mov	%rdi,%r8
2:	mov	(%rdi),%rdi
	jmp	1b
3:	test	%r8,%r8
	jz	Free
	mov	16(%r8),%edx
	call	Cons
	mov	%eax,16(%r8)
	ret

Dispatch:
	movzwl	-2(%rax),%edi
	add	$Lisp,%edi
	jmp	*%rdi

// Assign(symbol di, value ax): eax = a copy of the value, which the symbol
// now owns.  Anything else than a user's symbol is left alone and gives nil.
Assign:	cmpb	$0,oState(%rbp)
	jne	1f
	cmp	$kEnd,%edi
	jl	1f
	mov	-4(%rdi),%edx
	mov	%eax,-4(%rdi)
	push	%rax
	xchg	%eax,%edx
	call	Retire				# the old value
	pop	%rax
	jmp	Copy
1:	call	Free
RetNil:	mov	%ebp,%eax
RetAx:	ret

// ----------------------------------------------------------- special forms
// si = the arguments, unevaluated; ax = the builtin.

FQuote:	call	Next
	jmp	Copy

FLambda:push	%rax				# (lambda . args), itself
	mov	%esi,%eax
	call	Copy
	xchg	%eax,%edx
	pop	%rax
	jmp	Cons

FDefine:call	Next				# (define name x)
	test	%eax,%eax			# (define (name . params) ...)
	js	1f
	push	%rax
	call	Next
	xchg	%eax,%esi
	call	Eval
	pop	%rdi
	jmp	Assign
1:	push	%rsi				# the body
	xchg	%eax,%esi
	call	Next
	push	%rax				# the name
	xchg	%eax,%esi			# ax = params
	call	Copy
	pop	%rdi
	pop	%rsi
	push	%rdi
	push	%rax
	mov	%esi,%eax
	call	Copy				# the body
	xchg	%eax,%edx
	pop	%rax
	call	Cons				# (params . body)
	xchg	%eax,%edx
	mov	$kLambda,%eax
	call	Cons
	pop	%rdi
	jmp	Assign

FSetq:	mov	%ebp,%eax			# (setq a x b y ...)
1:	test	%esi,%esi
	jns	2f
	call	Free				# the earlier result
	call	Next
	push	%rax				# the symbol
	call	Next
	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	pop	%rdi
	push	%rsi
	call	Assign
	pop	%rsi
	jmp	1b
2:	ret

FIf:	call	Next				# (if c a c2 b ... else)
	test	%esi,%esi
	jns	2f				# one left: the else, or none
	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	cmp	%ebp,%eax
	je	1f
	call	Free
	call	Next
	jmp	2f
1:	call	Next
	test	%esi,%esi
	js	FIf
	jmp	RetNil
2:	xchg	%eax,%esi
	jmp	Step

FCond:	call	Next				# (cond (c body...) ...)
	cmp	%ebp,%eax
	je	RetAx
	push	%rsi
	xchg	%eax,%esi
	call	Next
	push	%rsi				# the body
	xchg	%eax,%esi
	call	Eval
	pop	%rdx
	pop	%rsi
	cmp	%ebp,%eax
	je	FCond
	cmp	%ebp,%edx
	je	RetAx				# no body: the condition
	mov	%edx,%esi
	call	Free
	jmp	Body

// Progn(si): eax = the last value.
Progn:	mov	%ebp,%eax
1:	test	%esi,%esi
	jns	2f
	call	Free
	push	%rsi				# the cell
	mov	(%rsi),%esi
	call	Eval
	pop	%rsi
	mov	4(%rsi),%esi			# the next one is read after
	jmp	1b
2:	ret

FWhile:	call	Next				# (while c body...)
	push	%rbp				# the result so far
1:	push	%rax				# c
	push	%rsi				# body
	xchg	%eax,%esi
	call	Eval
	cmp	%ebp,%eax
	je	2f
	call	Free
	mov	16(%rsp),%eax
	call	Free
	mov	(%rsp),%esi
	call	Progn
	mov	%eax,16(%rsp)
	pop	%rsi
	pop	%rax
	jmp	1b
2:	pop	%rsi
	pop	%rax
	pop	%rax
	ret

FAnd:	mov	$kTrue,%eax
1:	test	%esi,%esi
	jns	2f
	call	Free
	call	Next
	test	%esi,%esi
	jns	3f				# the last is run in place
	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	cmp	%ebp,%eax
	jne	1b
2:	ret
3:	xchg	%eax,%esi
	jmp	Step

FOr:	mov	%ebp,%eax
1:	test	%esi,%esi
	jns	2f
	call	Next
	test	%esi,%esi
	jns	3f
	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	cmp	%ebp,%eax
	je	1b
2:	ret
3:	xchg	%eax,%esi
	jmp	Step

FLet:	call	Next				# (let ((a x) ...) body...)
	push	%rsi				# (let (a x ...) body...)
	xchg	%eax,%esi
	call	LetSplit			# ax = names, dx = values
	push	%rax
	push	%rdx
	xchg	%eax,%edi
	mov	%edx,%esi
	call	Bind
	pop	%rax
	call	Free
	pop	%rax
	call	Free
	pop	%rsi				# the body
	jmp	Body

// (eval x) and (apply f values) are forms so that they can end in a tail.
FEval:	call	Next
	xchg	%eax,%esi
	call	Eval
	mov	%eax,%esi
	mov	Frames(%rip),%rdi		# keep the code while it runs
	mov	16(%rdi),%edx
	call	Cons
	mov	Frames(%rip),%rdi
	mov	%eax,16(%rdi)
	jmp	Step

FApply:	call	Next
	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	push	%rax				# the function
	call	Next
	xchg	%eax,%esi
	call	Eval
	xchg	%eax,%esi			# its arguments
	pop	%rax
	mov	%eax,%edx
	jmp	Invoke

LetSplit:
	test	%esi,%esi
	js	1f
	mov	%ebp,%eax
	mov	%ebp,%edx
	ret
1:	call	Next
	test	%eax,%eax
	js	2f
	push	%rax				# name
	call	Next				# ax = expression
	jmp	3f
2:	push	%rsi
	xchg	%eax,%esi
	call	Next
	push	%rax				# name
	call	Next				# ax = expression
	pop	%rdi
	pop	%rsi
	push	%rdi
3:	push	%rsi
	xchg	%eax,%esi
	call	Eval
	pop	%rsi
	push	%rax				# value
	call	LetSplit
	xchg	%eax,%edi			# names
	pop	%rax
	push	%rdi
	call	Cons				# (value . values)
	xchg	%eax,%edx
	pop	%rdi
	pop	%rax
	push	%rdx
	mov	%edi,%edx
	call	Cons				# (name . names)
	pop	%rdx
	ret

// (push x name [index]) and (pop name [index]) change the list a symbol
// holds.  In a lambda list the leading symbol is not counted, so index 0 is
// the parameters, as in newLISP.

FPush:	call	Next				# x
	push	%rsi
	xchg	%eax,%esi
	test	%esi,%esi			# x written as (pop ...)
	jns	2f
	cmpl	$kPop,(%rsi)
	jne	2f
	mov	(%rsp),%edi			# moved to a user's symbol,
	test	%edi,%edi
	jns	2f
	cmpl	$kEnd,(%rdi)
	jle	2f
	mov	4(%rsi),%esi			# it is not discarded, so it
	push	$1				# may be popped while running
	call	PopIt
	jmp	3f
2:	call	Eval
3:	pop	%rsi
	push	%rax				# the value
	call	Next				# the name
	push	%rax
	call	Index
	pop	%rdi
	cmpb	$0,oState(%rbp)
	jne	1f
	cmp	$kEnd,%edi
	jl	1f
	push	%rdi
	mov	$1,%r9d				# -1 is after the last
	call	Place
	mov	(%rdi),%edx
	pop	%rsi				# the name
	pop	%rax				# the value
	push	%rdi
	call	Cons
	pop	%rdi
	mov	%eax,(%rdi)
	mov	-4(%rsi),%eax
	jmp	Copy				# the list
1:	pop	%rax
	call	Free
	jmp	RetNil

FPop:	push	$0				# 1 when push takes the value
	call	PopIt
	ret
// PopIt(si = name [index]), with that flag on the stack, which it removes.
PopIt:	call	Next				# the name
	push	%rax
	call	Index
	pop	%rdi
	cmpb	$0,oState(%rbp)
	jne	9f
	cmp	$kEnd,%edi
	jl	9f
	xor	%r9d,%r9d			# -1 is the last
	call	Place
	mov	(%rdi),%eax
	test	%eax,%eax
	jns	9f
	cmpb	$0,8(%rsp)
	jne	2f
	mov	(%rax),%esi			# is what it holds running?
	mov	Frames(%rip),%r8
1:	test	%r8,%r8
	jz	2f
	cmp	%esi,24(%r8)
	je	8f
	cmp	%esi,32(%r8)
	je	8f
	mov	(%r8),%r8
	jmp	1b
2:	mov	4(%rax),%edx			# unlink the cell
	mov	%edx,(%rdi)
	mov	%ebp,4(%rax)
	mov	(%rax),%edx			# take what it held
	mov	%ebp,(%rax)
	push	%rdx
	call	Free
	pop	%rax
	ret	$8
8:	call	Refuse
	ret	$8
9:	mov	%ebp,%eax
	ret	$8

Refuse:	movl	$kPopRunning,oThrown(%rbp)
	movb	$ERROR,oState(%rbp)
	jmp	RetNil

// (catch expression [symbol]) and (throw value), as in newLISP: without a
// symbol only a throw is caught and its value returned; with one, errors are
// caught too, the symbol gets the value, thrown value or message, and the
// result is true, or nil for an error.
FCatch:	call	Next				# the expression
	push	%rax
	call	Next
	xchg	%eax,%esi
	call	Eval				# the symbol, or nil
	pop	%rsi
	push	%rax
	call	Eval
	pop	%rdi
	cmpb	$ERROR,oState(%rbp)
	ja	2f
	je	3f
1:	cmp	%ebp,%edi
	je	RetAx
4:	call	Assign
	call	Free
	jmp	RetT
2:	push	%rdi				# thrown
	call	Free
	pop	%rdi
	mov	oThrown(%rbp),%eax
	movb	$0,oState(%rbp)
	jmp	1b
3:	cmp	%ebp,%edi			# an error
	je	RetAx
	push	%rdi
	call	Free
	pop	%rdi
	mov	oThrown(%rbp),%eax
	movb	$0,oState(%rbp)
	call	Assign
	call	Free
	jmp	RetNil

FThrow:	call	Take
	mov	%eax,oThrown(%rbp)
	movb	$THROWN,oState(%rbp)
	jmp	RetNil

// Index(si): edx = the value of the next argument read as a number, else 0.
Index:	xor	%edx,%edx
	test	%esi,%esi
	jns	4f
	mov	(%rsi),%esi
	call	Eval
	test	%eax,%eax
	js	3f				# not a number
	mov	%eax,%esi
	xor	%edx,%edx
	xor	%r8d,%r8d			# 0, or -1 to negate
	cmpb	$'-',(%rsi)
	jne	1f
	inc	%esi
	dec	%r8d
1:	lodsb
	sub	$'0',%al
	cmp	$9,%al
	ja	2f
	imul	$10,%edx,%edx
	movzbl	%al,%eax
	add	%eax,%edx
	jmp	1b
2:	xor	%r8d,%edx
	sub	%r8d,%edx
	ret
3:	call	Free
	xor	%edx,%edx
4:	ret

// Place(symbol di, index dx, end r9): di = the link holding element dx.
Place:	sub	$4,%edi				# the value cell
	mov	(%rdi),%eax
	test	%eax,%eax
	jns	2f
	mov	(%rax),%esi
	cmp	$kLambda,%esi
	je	1f
	cmp	$kFn,%esi
	jne	2f
1:	lea	4(%rax),%edi			# skip "lambda"
2:	test	%edx,%edx
	jns	4f
	mov	(%rdi),%eax			# from the end: count
3:	test	%eax,%eax
	jns	35f
	inc	%r9d
	mov	4(%rax),%eax
	jmp	3b
35:	add	%r9d,%edx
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

FSet:	mov	%ebp,%eax			# (set 'a x 'b y ...)
1:	test	%esi,%esi
	jns	2f
	call	Free
	call	Next
	push	%rax				# the symbol
	call	Take
	pop	%rdi
	push	%rsi
	call	Assign
	pop	%rsi
	jmp	1b
2:	ret

FFirst:	call	Next				# the list
	xchg	%eax,%esi
	jmp	Take

FRest:	call	Next
	xchg	%eax,%esi
	call	Next
	test	%esi,%esi
	jns	RetNil
	mov	%esi,%eax
	jmp	Copy

FCons:	call	Take
	push	%rax
	call	Take
	mov	%ebp,%edx
	test	%eax,%eax
	js	1f
	cmp	%ebp,%eax
	je	2f
	call	Cons				# an atom: make it a list
1:	xchg	%eax,%edx
2:	pop	%rax
	jmp	Cons

FList:	mov	%esi,%eax
	jmp	Copy

FEq:	call	Next
	xchg	%eax,%edx
	call	Next
	call	Equal
	jne	RetNil
RetT:	mov	$kTrue,%eax
	ret

Equal:	cmp	%edx,%eax			# Equal(ax, dx): ZF
	je	1f
	mov	%eax,%edi
	and	%edx,%edi			# both cells?
	jns	2f
	mov	4(%rax),%edi
	push	%rdi
	mov	4(%rdx),%edi
	push	%rdi
	mov	(%rax),%eax
	mov	(%rdx),%edx
	call	Equal
	pop	%rdx
	pop	%rax
	je	Equal
1:	ret
2:	cmp	%edx,%eax
	ret

FAtom:	call	Next
	test	%eax,%eax
	jns	RetT
	jmp	RetNil

FNot:	call	Next
	cmp	%ebp,%eax
	je	RetT
	jmp	RetNil

FPrint:	mov	%ebp,%eax			# print each; the last is the value
1:	test	%esi,%esi
	jns	2f
	call	Next
	push	%rax
	push	%rsi
	xchg	%eax,%esi
	call	PrintObject
	pop	%rsi
	pop	%rax
	jmp	1b
2:	jmp	Copy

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
2:	mov	$kEnd,%esi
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
	jns	7f
	inc	%r8d
	mov	4(%rax),%edx
	push	%rdx
	mov	(%rax),%eax
	call	Count
	pop	%rax
	jmp	Count
7:	ret
Base:	.long	0
	.endif

Frames:	.quad	0				# the innermost call's frame

// ------------------------------------------------------------ symbol table
// It must end the image: symbols are appended to it.  Special forms come
// before kFunctions.

	.macro	builtin handler, name
	.word	\handler-Lisp
	.asciz	"\name"
	.endm

	.word	RetNil-Lisp
kPopRunning:
	.asciz	"ERR: pop of running code"
	.word	RetNil-Lisp
kNoCatch:
	.asciz	"ERR: throw without catch"

	.long	0				# oThrown
	.long	0				# oState
	.long	0				# oFree
kTable:	.word	RetNil-Lisp
kNil:	.asciz	"nil"
	.word	RetNil-Lisp
kTrue:	.asciz	"true"
	.word	FQuote-Lisp
kQuote:	.asciz	"quote"
	.word	FLambda-Lisp
kLambda:.asciz	"lambda"
	.word	FLambda-Lisp
kFn:	.asciz	"fn"
	builtin	FDefine, define
	builtin	FSetq, setq
	builtin	FIf, if
	builtin	FCond, cond
	builtin	FLet, let
	builtin	Body, begin
	builtin	FWhile, while
	builtin	FAnd, and
	builtin	FOr, or
	builtin	FPush, push
	.word	FPop-Lisp
kPop:	.asciz	"pop"
	builtin	FCatch, catch
	builtin	FEval, eval
	builtin	FApply, apply
	.word	FSet-Lisp
kFunctions:
	.asciz	"set"
	builtin	FFirst, first
	builtin	FRest, rest
	builtin	FCons, cons
	builtin	FList, list
	builtin	FEq, "="
	builtin	FAtom, "atom?"
	builtin	FNot, not
	builtin	Read, read
	builtin	FPrint, print
	builtin	FThrow, throw
kEnd:
