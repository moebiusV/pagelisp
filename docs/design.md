# pagelisp design decisions

Decisions about pagelisp itself, beyond the brief in brief.md.

## Pages

One page is **4,096 bytes** of code and constants.  The project is a
historical what-if recreation — **what if the Commodore 64 had used Lisp
instead of BASIC as its built-in language?** — aiming for a pleasant-to-use,
boot-to-REPL Lisp in one page (version 1) or two pages (8,192 bytes,
version 2, matching C64 BASIC V2's 8 KB ROM).

Fonts and USB/HID drivers (and boot code) are not counted against the one-
or two-page budget: on a real C64, the 8 KB BASIC ROM accessed the
character-generator ROM, screen memory, and keyboard matrix directly in
hardware, so on modern machines we do not count what must be emulated to
provide that hardware.

pagelisp was **not grown from sectorlisp**; it was inspired by both
sectorlisp (minimal bare-metal size discipline) and newLISP (ORO memory
management, dynamic scope, integers, UTF-8 strings, and practical ergonomics),
with a very different goal from sectorlisp's minimalist metacircular
evaluator.  The repository also builds `x86/sectorlisp.bin` (463 bytes) and
`amd64/sectorlisp.bin` (558-byte core, 884 bytes with boot code) as reference
baselines.

Version 1, one page (4,096 bytes).  Measured on amd64, each step's size as
first written:

| feature                                             | bytes |
|-----------------------------------------------------|------:|
| newLISP semantics: one-reference-only memory,       |       |
| lambda lists, dynamic scope, special forms          |  1579 |
| functions run in place, push and pop                |  +407 |
| catch and throw, errors                             |  +407 |
| proper tail calls                                   |  +362 |
| squeeze                                             |  -334 |
| 64-bit integers and strings, after a second squeeze | +1458 |
| UTF-8 validation: utf8?                             |  +102 |
| source text checked as UTF-8                        |   +97 |
| third squeeze                                       |  -250 |
| `setq` removed, `set` in order                      |    -8 |
| `set` under `apply`, no `fn`, a shorter `Drop`      |    +7 |
| six bug fixes (push, catch, scratch, errors, lex)   |  +124 |
| fourth squeeze (vtable unpack, layout, peepholes)   |  -214 |
| fifth squeeze (`vAdvance`, folded nil, `PutChar`)   |    -9 |
| total                                               |  3728 |

368 bytes are left.  The 326 bytes of boot code are not counted, and with
them version 1 still fits: 4054 bytes.

Version 2, two pages: everything in version 1, and

- line editing, readline style;
- namespaces;
- the red-black symbol tree; if its code is small enough it replaces the
  linear list of names;
- floating point;
- `define-macro`, and `setq` written with it;
- more list, string and math functions, map and fold among them (which
  ones: details tbd).

Their sizes are not yet measured.  Line editing is not in version 1.

Functions that can be written in Lisp are, and live in the library
`lib/pagelisp.lsp`, outside the byte count: `zero?` and `empty?` so far.  A
later page may build some in.

The library's text will be appended to the end of the binary, and the reader
will read it from memory before it reads the console, much as newLISP runs
the source linked into its own executable.  Not yet built (details tbd).

Drivers and fonts count toward neither.

## Proper tail calls

pagelisp has proper tail calls: any call in tail position does not grow the stack,
whether it is to the same function, to another one or to one passed in as a
value.  This is more than tail recursion (a
function calling itself).

A tail expression (a branch of `if` or `cond`, the last of `begin`, `and`,
`or` or a body, and what `eval` or `apply` runs) is run in the caller's
activation.  Scope stays dynamic: the caller's names remain bound for the
callee, and a name already bound there is overwritten rather than saved again,
so a loop written as calls uses constant stack and memory.  One edge differs
from newLISP: code added to the caller after it has made its tail call is not
run.

This goes beyond newLISP, whose semantics pagelisp otherwise follows and
which does not eliminate tail calls.

## Supported machines

Every machine gets a bare-metal build, which is what the 4096-byte budget is
measured on.  The only build that runs under an operating system is Linux on
x86_64, through a thin shim.

| Machine | Bare metal | Linux |
|---|---|---|
| x86 (16-bit, the reference; sectorlisp's own) | yes | no |
| x86_64 | yes | yes |
| PDP-11 | yes | no |
| Commodore 128 (8502) | yes | no |
| riscv64 | yes | no |
| armv7 (Thumb-2) | yes | no |
| aarch64 | yes | no |

## Console and keyboards

The console of every bare-metal build is a serial line first (COM1 or the
machine's equivalent).  In the Linux ELF build, standard input and output are
the serial line.  Keyboard input and a screen come later.

The bare-metal builds work with USB keyboards, on the machines that have USB,
through the firmware's keyboard emulation.  Any device driver of pagelisp's
own does not count toward the 4096 bytes.

## Step five: real keyboards

After the four steps in brief.md comes real keyboard support: keycodes or
scancodes rather than a terminal's characters, so that the interpreter
responds to keys as they are pressed.  Details tbd.

## newLISP semantics (x86_64 first)

**Values.**  A value is a 32-bit address.  With the sign bit set it is a cell
of two 32-bit words, otherwise a symbol.

**Symbols** have a value cell beside their name.  A symbol never given a value
is `nil`.  `nil`, `true` and the builtins are their own values and cannot be
reassigned.  Scope is dynamic: a call saves the parameters' old values and
restores them on return.  Names are case sensitive and newLISP's.

**Builtins.**  `quote` (and `'`), `lambda`, `define`, `set`,
`if`, `cond`, `let`, `begin`, `while`, `and`, `or`, `not`, `first`, `rest`,
`cons`, `list`, `=`, `atom?`, `eval`, `apply`, `read`, `print`.

There is no `setq`: `set` evaluates and assigns one pair at a time, as
newLISP's does, so `(set 'a 1 'b a)` gives `b` the value 1.  Later `setq`
comes back as a `define-macro` over `set` and `quote`, outside the byte
count (version 2).

`'x` is only a way of typing `(quote x)`: the reader builds that list, and
there is no separate quoted object (newLISP has one and prints it as `'x`).

**Lambda is a list.**  `(lambda (x) body...)` evaluates to itself, can be
built and taken apart as a list, and applied.

**Memory is ORO** (one reference only): every cell has one owner.  Evaluating
yields a value owned by the caller, who frees it or hands it on; evaluating a
symbol copies its value.  Freed cells go
on a free list.  A check build verifies after every top-level expression that
no cell is lost.

**Functions run in place.**  A function called by name is not copied: the
evaluator walks the list the symbol holds, as newLISP does, and `begin` and
function bodies read each next expression after the one before it has run.  A
function can therefore rewrite itself with `push` and `pop` while running (the
"crawler tractor").  A definition replaced during its own call is kept until
that call returns.  Popping an expression that
is being executed is an error, except as the value of a `push`, which moves it
and discards nothing.

**Errors.**  `throw` and `catch` are newLISP's.  An error makes every
evaluation give `nil` and change nothing until a `catch` with a symbol, or the
top level, takes it, so calls return the ordinary way, restoring their
bindings and freeing their cells.  Errors are popping running code, division
or remainder by zero, arithmetic on a non-number, and invalid UTF-8 in source
text; other mistakes still give `nil`.

`push` and `pop` take a list held by a symbol and an optional index; in a
lambda list the leading symbol is not counted, so index 0 is the parameters.

**Differences from newLISP**, chosen for size:

- `nil` and `()` are one object, so `(atom? '())` is `true`, `()` prints as
  `nil` and `(cons 'a nil)` is `(a)`;
- a lambda list begins with the symbol `lambda`, so `(first f)` is
  that symbol and not the parameter list;
- there are few errors: `(first '())` is `nil`, and applying something that
  is not a function gives `nil`;
- an error message is a symbol, not a string;
- `'x` is the list `(quote x)`, and prints that way; newLISP has a separate
  quoted value;
- a builtin prints as its name.

## Later: a text screen

A phase after USB support: an 80 by 25 grid of characters that can be peeked
and poked, and that acts on tab, newline and line feed.  On machines with only
a pixel framebuffer it is emulated.  Its fonts do not count toward the 4096
bytes, any more than the built-in character generator of a machine with a text
console does.

## Where drivers go

Hardware support, fonts and USB/HID keyboard and mouse drivers included, does
not count toward the one- or two-page budget (4,096 or 8,192 bytes).  On a
real C64, the two-page BASIC ROM accessed the character-generator ROM, screen
memory, and keyboard matrix directly in hardware; on modern machines, those
drivers and fonts only emulate what the C64 had in silicon.  On the PC they
belong with the boot code: the boot code comes first, the drivers follow it
(past the first sector, which has no room for them, so the boot code loads
them), and the interpreter comes after.

## Namespaces and the symbol tree

pagelisp will have namespaces (newLISP's contexts), and will keep symbols in a
red-black tree, as newLISP does.  Details tbd.

## Text and bytes

Strings are raw bytes in memory.  The program text that is read and
evaluated is UTF-8.  `(utf8? s)` tells whether a string's bytes are
well-formed UTF-8; zero bytes count as characters.  The reader checks each
run of bytes above 127 as it reads: a bad one raises an error and the
expression is not evaluated.  Escapes in a string literal may still put any
byte in the string.

## Integers and strings

Integers are 64-bit and wrap.  Division or remainder by zero, and
arithmetic on something that is not a number, throw an error.  An integer is
one cell and a string a chain of cells, owned like any other object.  Every
string carries its length in bytes, so it may hold any byte.  `first` and
`rest` take a whole UTF-8 character.  A count of characters beside the
length is deferred: it only means something for UTF-8 text, and when it
comes it covers the whole recorded length, zero bytes included (newLISP's
`utf8len` stops at the first).  The scratch buffers (`SCRATCH` at `0x30000`
to `SCRATCH2` at `0x50000`) are 128 KiB each; string length bounds are not
yet checked.
