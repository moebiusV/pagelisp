// The library, embedded after the interpreter and read before the console.
// Not counted toward a page.  Version 2 has more of it.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.
//
// Linked last: the zeroed RAM begins at kEnd.  The text ends in a carriage
// return, which is the first byte to be echoed, and a NUL.

	.text
	.globl	kEnd
	.incbin	"lib/pagelisp.lsp"
	.ifdef	PAGE2
	.incbin	"lib/pagelisp2.lsp"
	.endif
	.byte	'\r', 0
kEnd:
