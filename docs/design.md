# pagelisp design decisions

Decisions about pagelisp itself, beyond the brief in brief.md.

## Pages

One page is **4,096 bytes** of code and constants.  The project is a
historical what-if recreation — **what if the Commodore 64 had used Lisp
instead of BASIC as its built-in language?** — aiming for a pleasant-to-use,
boot-to-REPL Lisp in one page (version 1) or two pages (8,192 bytes,
version 2, matching C64 BASIC V2's 8 KB ROM).  Version 3, three pages, adds
floating point.

Page 1 holds everything the program needs to run, whatever file it is
written in: the boot code (`boot.S`) on bare metal, or the ELF header and
shim (`linux.S`) under Linux, as well as the interpreter core.  Only fonts
and USB/HID drivers are not counted against the one- or two-page budget: on
a real C64, those lived in separate ROMs — BASIC V2
(`$A000–$BFFF`, 8 KB, two pages) was only the language interpreter, the
KERNAL (`$E000–$FFFF`, 8 KB) held boot init, screen/keyboard/I/O drivers, and
a fixed jump table, and the Character Generator (`$D000–$DFFF`, 4 KB) held
the glyphs accessed directly by the VIC-II.  pagelisp mirrors that three-ROM
split: the interpreter core fits in one or two pages, drivers and console I/O
live in a separate KERNAL layer behind a fixed jump table, and the compact
scalable vector font plus its boot-time rasterizer fit inside one 4,096-byte
page.

pagelisp was **not grown from sectorlisp**; it was inspired by both
sectorlisp (minimal bare-metal size discipline) and newLISP (ORO memory
management, dynamic scope, integers, UTF-8 strings, and practical ergonomics),
with a very different goal from sectorlisp's minimalist metacircular
evaluator.  The repository also builds `x86/sectorlisp.bin` (463 bytes) and
`amd64/sectorlisp.bin` (558-byte core, 877 bytes with boot code) as reference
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
| `nil` and `()` apart, after a sixth squeeze         |   +40 |
| fix `FRest`/`FIf`; squeeze `FInt`, `FNot`, `xchg`   |    +1 |
| seventh squeeze (`vAdvance`, `CopyBox`/`Rel`, drop `Scratch`) |   -71 |
| the library embedded, read before the console       |   +21 |
| strings bounded at 96 KiB                           |   +52 |
| total                                               |  3771 |

The table is the core alone.  With the 319 bytes of boot code version 1 is
4,090 bytes, so **6 bytes are left**.  The Linux ELF file is 3,979 bytes
(117 left).  The build refuses either over 4,096.

Version 2, two pages: everything in version 1, and

- `(*/ a b c)` (built): `a*b/c` with a 128-bit product;
- newLISP's `&`, `|`, `^`, `~`, `<<` and `>>` (built);
- line editing, readline style (built): the page holds the changes to the
  line and the history, the KERNAL (`amd64/kernal.S`, outside the page
  budget) the keys and the drawing.  The line, what the screen shows of it
  and the cursor are at fixed addresses, where `peek` and `poke` can reach
  them when they come.  A line wider than the screen scrolls sideways, which
  is all the KERNAL's doing, as is the prompt `> `;
- `load`, `read-file` and `write-file`, as newLISP's (built); the KERNAL
  does the work.  The bare machine has only the files built into the image
  until it has a file system;
- `vi`, a small editor in Lisp (`lib/vi.lsp`, built), outside the page
  budget.  It is stored in the KERNAL, whose code is held under 8K without
  counting it (built);
- tab completion (built): Tab calls the function in `$tab-completion`, `nil`
  at the start, with the word before the cursor, the line and the cursor's
  place; it may read `$buffer` for more.  The page holds the call, the
  library `complete-symbol`.  A `$` name is global;
- `peek`, `poke` and `read-key`, and in the KERNAL a screen of four bytes a
  cell with a cursor, drawn when a key is waited for (built): enough to write
  a small `vi` in Lisp.  The console's 64 KiB is at `0x7fe80000` on every
  platform.  Loading with newLISP's `load`, Unicode cells and colours are
  built.  The text screen is at `$console`; a pixel screen, with
  its width, height, pitch and format, is to be at `$screen`: details tbd;
- namespaces (built): newLISP's contexts, as far as `context`, `context?`,
  `global`, `C:name`, the default functor `C:C`, `(C key value)` as a hash
  table, `sym`, `term` and `symbols`.  `sym` takes a string.  Contexts made
  with `new`, the `:` operator and listing `MAIN`'s symbols: details tbd;
- the red-black symbol trees (built), one for each context, and newLISP's
  `delete`;
- `define-macro`;
- `setq`, as newLISP's (built): a builtin, so that `(args)`, `$it` and
  `$idx` in a value are the caller's.  (It was to be written with
  `define-macro`; a macro hides the caller's `(args)`.)  `$it` is the old
  value while the new one is evaluated;
- `args`, as newLISP's: the arguments the parameters did not take;
- anaphoric variables, as newLISP's `$it` and `$idx` (built): `$it` is the
  value of an `if`'s first condition, and `$idx` counts the passes of a
  `while` (so of `map`, `filter`, `clean` and `fold`).  Both are `nil` again
  when the form finishes, and neither can be set.  They cost no stack in a
  tail loop;
- `map`, `filter` and `clean`, as newLISP's (built, in the library);
- `fold` (built): `(fold f init list)` is a left fold, calling `(f acc x)`
  from the head; with a true fourth argument it is a right fold, calling
  `(f x acc)` from the tail.  Neither grows the stack;
- `pick`, which is newLISP's `select` renamed (built);
- `dup`, `extend`, `++`, `--`, `inc`, `dec` and `mod`, as newLISP's (built).
  `extend` and the increments take a symbol; other places (`(++ (first l))`):
  details tbd.  `inc` and `dec` are `++` and `--`, on integers (on floats
  in version 3);
- more string and math functions (which ones: details tbd).

`append`, `cons` and `%` are builtins in both versions.

`define-macro` and `args` are built (with `$args` protected and negative
out-of-bounds indices returning `nil`): the version 2 core is 7,226 bytes
(7,545 with the boot code; 7,435 as a Linux ELF file).  The rest is not yet
measured.  Line editing is not in version 1.

Functions that can be written in Lisp are, and live in the library
`lib/pagelisp.lsp`, outside the byte count: `zero?` and `empty?`.  Version 2
also reads `lib/pagelisp2.lsp`, which holds the list, string and number
functions above.  A later page may build some in.  In version 2 the
library's own names are in the context `pagelisp`, so that a function passed
to it cannot be confused by them, though scope is dynamic.

Version 3, three pages (12,288 bytes): everything in version 2, and

- floating point (built): newLISP's `add`, `sub`, `mul`, `div`, `mod`,
  `float` and `float?`, on IEEE doubles.  Numbers are read and printed (as
  `%.16g`) through the x87's 80 bits, keeping at least 18 significant digits:
  within one unit of the last place of a double;
  `+ - * / %` truncate a float.  Arithmetic is SSE2, which the bare-metal
  start turns on.
  `inc`, `dec`, `integer?` and `number?` are newLISP's;
- newLISP's `sqrt`, `abs`, `floor`, `ceil`, `round`, `pow`, `exp`, `log`,
  `sin`, `cos`, `tan`, `min` and `max` (built), 575 bytes.  Apart from
  `sqrt`, on the x87.

The version 3 core is 9,292 bytes (9,611 with the boot code; 9,501 as a Linux
ELF file).

The library's text follows the interpreter in the image, and the reader reads
it from memory before it reads the console, much as newLISP runs the source
linked into its own executable.  Nothing is echoed or printed until it is
read.  An expression left open in the library goes on into the console.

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

**nil and ()** are two objects, as in newLISP, and both are false.  `()` is
the empty list that every list ends in: `(atom? '())` is `nil`,
`(cons 'a '())` is `(a)` and `(cons 'a nil)` is `(a nil)`.

**Values.**  A value is a 32-bit address.  With the sign bit set it is a cell
of two 32-bit words, otherwise a symbol.

**Symbols** have a value cell beside their name.  A symbol never given a value
is `nil`.  `nil`, `true` and the builtins are their own values and cannot be
reassigned.  Scope is dynamic: a call saves the parameters' old values and
restores them on return.  Names are case sensitive and newLISP's.

**Builtins.**  `quote` (and `'`), `lambda`, `define`, `set`,
`if`, `cond`, `let`, `begin`, `while`, `and`, `or`, `not`, `first`, `rest`,
`cons`, `list`, `=`, `atom?`, `eval`, `apply`, `read`, `print`.

Version 2 also has `define-macro`, `lambda-macro` and `args`, as newLISP's.
A macro gets its arguments unevaluated and its value is not evaluated again.
`(args)` is what the parameters did not take; `(args i)` counts from the end
when `i` is negative, and an index past the end gives `nil` where newLISP
raises an error.

`set` evaluates and assigns one pair at a time, as newLISP's does, so
`(set 'a 1 'b a)` gives `b` the value 1.  Version 2 also has `setq`, a
builtin; version 1 has none.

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

- values of different kinds have no order: `(< nil '())` is `nil`;
- `(if '() x)` is `nil`, not `()`;
- `rest` of a symbol is the symbol, so that `(rest '())` is `()` and
  `(rest nil)` is `nil`; newLISP raises an error for `(rest nil)`;
- a lambda list begins with the symbol `lambda`, so `(first f)` is
  that symbol and not the parameter list;
- there are few errors: `(first '())` is `nil`, and applying something that
  is not a function gives `nil`;
- an error message is a symbol, not a string;
- `'x` is the list `(quote x)`, and prints that way; newLISP has a separate
  quoted value;
- a builtin prints as its name.

## The screen is the buffer

All that is printed goes into the screen's memory, where `peek` and `poke`
reach any line that shows.  A line that scrolls off the top goes into the
terminal's scrollback, and nothing edits it after that.  Enter moves the line
typed up, and an empty line starts at the bottom.  The line editor, in Lisp
(`lib/edit.lsp`), works on that memory.  A program that takes the screen, as
`vi` does, scrolls its own text and puts the screen back when it leaves.
A cell is four bytes: the character's code point in three, and in the fourth
a colour byte of CGA's kind, 4 bits of foreground and 4 of background, from
CGA's 16 colours (Turbo Pascal's too), in CGA's order.  Colour byte 0 is the
default, DOS EDIT's light grey on blue, which a program may change.
It must be possible to draw DOS EDIT's screen in exactly its colours, so
the colours are sent as 24-bit values; Turbo Pascal's scheme comes second.  `peek`
and `poke` of text turn cells into UTF-8 and back.  Combining marks and
two-column characters: details tbd.

## KERNAL, cached vector font, and RGBA text screen

Mirroring the C64's three-ROM split:

- **Interpreter core (1–2 pages, 4,096 or 8,192 bytes):** pure Lisp engine,
  talking to hardware only through a small fixed KERNAL jump table (`RawGet`,
  `RawPut`, and later screen-poke and key-event calls).
- **KERNAL (loaded ahead of the core, outside the page budget):** boot and
  mode setup, USB/HID keyboard and mouse drivers, framebuffer setup, serial
  console, and the cell blitter.
- **Font and rasterizer (under one 4,096-byte page, analogous to the C64
  Character ROM):** compact DOS/C64-style vector glyphs plus a tiny integer
  rasterizer, scaled and cached once into RAM at boot.

**Query framebuffer and DPI once at boot.**  VBE (`INT 10h`) or UEFI GOP
supplies `(width, height, pitch, pixel_format)`.  Physical screen dimensions
for DPI come from EDID (`INT 10h AX=4F15h` before leaving real mode, or
`EFI_EDID_ACTIVE_PROTOCOL` under UEFI).  When EDID is absent (common in VMs),
derive cell size directly from the framebuffer resolution (for example
`cell_h = height / 25`, `cell_w = cell_h / 2` for classic 80×25 proportions).

**Compact scalable vector font (not SVG).**  An SVG path subset would need
ASCII number parsing, Bézier subdivision, and scanline polygon fill (est.
2–6 KB of code plus 3–8 KB of path text).  Two much smaller formats fit with
the rasterizer inside a single 4,096-byte page:

- **2-byte nibble-packed Rect + Stroke hybrid (preferred for DOS/C64 look):**
  each primitive packs `(x0, y0)` and `(x1, y1)` on an `8×16` grid; axis-
  aligned pairs draw filled rectangles (stems, crossbars, serifs, box-drawing)
  and diagonal pairs draw thick Bresenham strokes (~700–1,000 B for 95 ASCII
  glyphs, ~150–200 B rasterizer, est.).
- **1-byte/vertex Hershey-style stroke font:** 1-bit pen-up, 3-bit X, 4-bit Y
  (~650–950 B for 95 ASCII glyphs, ~150–220 B Bresenham + square-brush
  rasterizer, est.).

**Render once, blit fast.**  At boot (or mode change), the rasterizer scales
each glyph into a flat RAM coverage cache `(glyph_count × cell_w × cell_h)`
(1-bit mask, or 8-bit alpha coverage from 2×2/4×4 supersampling for smooth
edges at any DPI).  Runtime text output is an 80×25 (or resolution-sized)
cell grid that can be peeked and poked with **`fg`, `bg`, and `alpha`**
(the cursor, too, is to be a variable of the console that can be peeked and
poked: details tbd)
colours:

- **Opaque `bg` (`bg.a == 255`):** blend `fg` over `bg` by `(cov * fg.a) >> 8`
  using integer SWAR multiplies and write directly to the framebuffer (zero
  VRAM reads).
- **Translucent `bg` (`bg.a < 255`):** composite into a **RAM shadow
  framebuffer** and copy dirty cell rectangles out to MMIO VRAM, avoiding slow
  read-modify-write stalls over PCIe.

The KERNAL is also to boot under UEFI (details tbd).  The images made now
start from a BIOS boot sector, which a PC without the firmware's legacy
support cannot run.  Under UEFI the framebuffer comes from GOP, and memory
must be asked of the firmware, not taken at fixed addresses.

Big integers, as newLISP's, belong here too: details tbd.  The conversion
routines of floating point are a start on them, no more.

## Where drivers go

Hardware support — USB/HID keyboard and mouse drivers, framebuffer init,
serial I/O, font data, and the glyph cache/blitter — belongs in the KERNAL,
outside the one- or two-page language budget (4,096 or 8,192 bytes).  On the
PC, the boot code comes first, the KERNAL drivers and font follow it (past
the first sector, loaded by the boot code), and the interpreter core comes
after.

## Namespaces and the symbol tree

Version 2 has namespaces (newLISP's contexts).  Each context's symbols made
at run time are in a left-leaning red-black tree of their own (MAIN's in
one more); the builtin names stay a list, searched first.  A symbol does not
move, so deleting one links its successor into its place.  Its room is not
used again.  A symbol with the links before its name takes 17 bytes more than
the name.

`delete` is newLISP's.  Where newLISP 10.7.5 crashes (deleting a symbol a
call or `let` has bound, or a function that is running), pagelisp throws
"ERR: in use".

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
to `SCRATCH2` at `0x50000`) are 128 KiB each; a string is at most 98304
bytes.
