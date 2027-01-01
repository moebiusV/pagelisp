// The library, embedded after the interpreter and read before the console.
// Not counted toward a page.
// Copyright (c) 2026 David Walther.  ISC licence, see ../COPYING.
//
// Linked last: the zeroed RAM begins at kEnd.  The text ends in a carriage
// return, which is the first byte to be echoed, and a NUL.

	.text
	.globl	kEnd
	.incbin	"lib/pagelisp.lsp"
	.byte	'\r', 0
kEnd:
