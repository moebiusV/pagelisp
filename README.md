# pagelisp

**The Case of the 4096 Bytes.**  One 4,096-byte page of memory.  One Lisp that
must fit inside it — boot code included: newLISP's behaviour, integers,
strings, UTF-8, tail calls, and a separate `()` from `nil`.  And an
instruction set in which a single call costs five bytes.

The verdict, for the impatient: **4,090 bytes** of x86-64 code and constants
on bare metal (**319** bytes of BIOS boot code plus a **3,771-byte**
interpreter core — **6 bytes free** in one page), or **3,979 bytes** as a
Linux ELF executable (**117 free**).  It boots a PC by itself or runs under
Linux.

```lisp
(define (sq x) (* x x))
(sq 12)                                        ; 144
(set 'l '(1 2 3))
(push 0 l)                                     ; (0 1 2 3)
(define (count n) (if (= n 0) "done" (count (- n 1))))
(count 100000)                                 ; "done"
(utf8? "shalom")                               ; true
(first "élan")                                 ; "é"
(catch (throw 42))                             ; 42
```

## The client

A historical what-if recreation: **what if the Commodore 64 had shipped with
Lisp instead of BASIC as its built-in language?**  Commodore BASIC V2 fit in
an 8 KB ROM — two 4,096-byte pages.  pagelisp builds a pleasant-to-use,
boot-to-REPL Lisp in one 4,096-byte page or two.

pagelisp was **not grown from [sectorlisp](https://justine.lol/sectorlisp2/)**.
It had two very different inspirations:

- **sectorlisp**, for bare-metal size discipline and packing a real Lisp into
  minimal memory;
- **[newLISP](http://www.newlisp.org/)**, for practical ergonomics:
  one-reference-only (ORO) memory, dynamic scope, 64-bit integers,
  length-counted UTF-8 strings, and readable names.

The repository also builds `x86/sectorlisp.bin` (463 bytes) and
`amd64/sectorlisp.bin` (558-byte core, 877 bytes with boot code) alongside
pagelisp as reference baselines — a very different mission from sectorlisp's
minimalist metacircular evaluator.

What that had to buy in page 1:

- newLISP's names and behaviour: dynamic scope, a lambda is a list, `define`,
  `set`, `if`, `cond`, `let`, `begin`, `while`, `and`, `or`, `push`, `pop`,
  `catch`, `throw`, `eval`, `apply`, and `()` distinct from `nil`.
- newLISP's memory management, one reference only: every value has one owner,
  and there is no garbage collector.
- Proper tail calls across mutually recursive and dynamic calls.
- 64-bit wrapping integers with arithmetic and comparisons.
- Strings that carry their length, and UTF-8: source text is checked, `first`
  and `rest` take whole characters, and `utf8?` checks a string.
- Functions run in place, so a function can rewrite itself while it runs.

[pagelisp(7)](man/pagelisp.7) lists the language and where it differs from
newLISP; [lib/pagelisp.lsp](lib/pagelisp.lsp) holds helpers written in Lisp
(`zero?`, `empty?`), and [lib/pagelisp2.lsp](lib/pagelisp2.lsp) adds to version 2
`map`, `filter`, `clean`, `fold`, `pick`, `dup`, `extend`, `++`, `--`, `inc`,
`dec` and `mod`.  Both libraries are inside the image,
outside the byte count.  Version 2 also has newLISP's `$it`, `$idx`,
`setq` and contexts (`context`, `global`, `sym`, `term`, hash tables).
Version 3 adds [lib/pagelisp3.lsp](lib/pagelisp3.lsp) and floating point (`add`, `sub`, `mul`, `div`, `mod`, `float`), read and printed
with correct rounding.

## The timeline

Every figure is the size of the x86-64 interpreter core (`pagelisp core` from
`make size`).  Follow it: the number does not only go down.

| bytes | what had just happened |
|---:|---|
| 1,579 | newLISP's semantics work |
| 2,755 | functions that rewrite themselves, `catch` and `throw`, tail calls |
| 2,421 | first squeeze |
| 3,961 | integers and strings arrive |
| 3,879 | second squeeze |
| 4,078 | UTF-8 checking moves in |
| 3,820 | third squeeze, and `setq` is shown the door |
| 3,951 | six bugs found and fixed; the fixes are not free |
| 3,737 | the fourth squeeze |
| 3,728 | fifth squeeze: `vAdvance` for `vAssign`, folded nil returns, tighter `PutChar` |
| 3,768 | `nil` and `()` part company, and a sixth squeeze |
| 3,769 | `FRest`/`FIf` semantics fixed; `FInt`, `FNot`, `FMod`, `Arith` squeezed (`linux.S` −17 B) |
| 3,698 | seventh squeeze: `vAdvance` for `vStep`, drop `Scratch`, `CopyBox`/`Rel` layout, `boot.S` −7 B, `linux.S` −4 B linked |
| 3,719 | the library moves into the image and is read before the console |
| **3,771** | strings are bounded: 52 bytes against silent corruption |

Who took the bytes, and how were they got back?

## Chapter 1: the five-byte call

The first suspect is the architecture itself.  x86-64 was not designed for
this.  Pointers are eight bytes, a call is five, a constant is four.

The twelve busiest routines are called through pointers that sit below `nil`:

```
call   *vCons(%rbp)        ; ff 55 c9        3 bytes
call   Cons                ; e8 xx xx xx xx  5 bytes
```

**165** call/jump sites take the short form.  The pointers do not ship as
pointers: the image holds twelve 2-byte offsets, and a loop of `lodsw`,
`add`, `stosq` inflates them into 96 bytes of RAM.

## Chapter 2: the informer in `%ebp`

`%ebp` permanently holds the address of `nil`.  Returning `nil` is
`mov %ebp,%eax`, two bytes where loading the constant takes five; testing for
it is `cmp %ebp,%eax`, also two.  Those two instructions appear **29** times.

Then everything else is put *near* `nil`.  The symbol table is copied into
zeroed RAM at startup with the interpreter's variables just below it, so every
global is one byte of displacement away (**0** `disp32(%rbp)` references in
code).  `()`, `true`, `quote`, and `lambda` are `lea disp8(%rbp),%eax`:
three bytes.

## Chapter 3: identity papers

A Lisp asks "what is this thing?" constantly.  Type fields cost memory and
tests cost code.  Where is the type kept?

Values are 32 bits.  Cells have the sign bit set, so `test`/`js` asks "is it
a list?".  Integers and strings are cells with the bit cleared, which drops
them far below `nil`, so one `cmp %ebp` tells a number or string from a
symbol.  Bit 0 tells the two apart.

Order does the rest.  Builtins sit in the table before user symbols, special
forms before functions:

```
cmp    vEnd(%rbp),%eax     ; signed: cells are negative, builtins are low,
jl     2f                  ; so only a user's symbol falls through
...
cmp    $kFunctions,%eax    ; unsigned: below this is a special form,
jb     Dispatch            ; which gets its arguments unevaluated
```

There is no flag, type field or second table.

## Chapter 4: the missing NULs

A builtin is a 2-byte handler offset followed by its name.  The high byte of
the offset is always below `0x20`, and no name byte is, so **the next entry's
first byte ends the name before it**.  Not one NUL among **49** entries.  The
error messages are entries too: each is a symbol that `throw` and `catch`
already know how to carry and print.

## Chapter 5: the routine that reads its own name

`=`, `<`, `>`, `<=` and `>=` all point at the same code, which asks **its own
name** what it is supposed to do:

```
Rel:    movzwl (%rax),%eax     ; the first two letters of the name
        ...
        call   Compare         ; al = -1, 0 or 1
        add    $'=',%al        ; ...which is now '<', '=' or '>'
        cmp    %al,(%rsp)      ; the letter the name asked for?
```

`<`, `=` and `>` are consecutive in ASCII.  If the first letter does not
match, a second letter `=` lets equality through.

## Chapter 6: the return address did it

```
FAdd:   call   Arith
        add    %rdi,%rax
        ret
```

`Arith` never returns there in the ordinary way.  The return address left on
the stack *is* the operator, and `Arith` folds over the arguments with
`call *(%rsp)`.  `+`, `-` and `*` are each one instruction plus six bytes.
Unary minus needs no routine: `Arith` checks whether the address on the stack
is subtraction's.

The same move appears elsewhere.  `set` and `apply`'s `set` are one loop,
told apart by which fetch routine was pushed first.  `and` and `or` are one
loop with a `0` or `1` on the stack.

## Chapter 7: nine words against Unicode

The worst night of the case: checking UTF-8 nearly burst the page.

Well-formed UTF-8 is a set of ranges over the first two bytes of a sequence.
pagelisp stores only the upper limit of each range, alternately bad and good,
and scans for the first limit not below the pair:

```
kUtf8:  .word 0xc27f,0xdfff,0xe09f,0xed9f,0xedff,0xefff,0xf08f,0xf48f,0xffff

6:      scasw                  ; next limit
        ja     6b
        shr    $2,%edi         ; carry = was it a "bad" entry?
        jc     9f
```

Which entry matched is never counted.  The table is 4-byte aligned, so **bit 1
of the scan pointer is the answer**, and a shift drops it into the carry flag,
which is also how the routine returns failure.  The same shifting then counts
the continuation bytes: `add %ah,%ah` pushes the lead byte's 1 bits out until
the sign bit clears.  Overlong forms, surrogates and code points past
U+10FFFF are all rejected.

## Chapter 8: accomplices

### The stack

- Printing a number recurses once per digit: each call pushes a remainder and
  prints it on the way back.  No digit buffer.
- A routine's last act is `jmp`, not `call` then `ret`: the table of pointers
  makes that a 3-byte tail call, used **22** times.
- Routines fall into one another.  `Read` runs into `GetObject`, `Unpack2`
  into `Unpack`, `Num` into `IntOf`, `DivZero` into `Raise`, `FNot` into
  `mov %ebp,%eax; ret`.
- A branch to a `ret` goes to whichever `ret` is within 127 bytes.  Moving
  `FInt` beside `FLength` turned its 6-byte and 5-byte jumps into 2-byte short
  ones.

### The double lives

- `\ddd`, `\xhh` and `\uhhhh` are one digit loop.  Count and base load
  together: `mov $0x020a,%ax` means two more digits, base 10.
- One escape table serves both directions.  The reader matches the letter and
  takes the byte; the printer matches the byte and takes the letter.
- Strings are chains of cells, so the allocator, `Free` and the free list
  handle them without knowing what they are.

### The small fry

`xchg` with `%eax` is one byte against `mov`'s two: **70** of them.  `push`
and `pop` move values in one byte; `push $10` then `pop %rdi` is three bytes
against five (and saved **17 bytes** in [amd64/linux.S](amd64/linux.S), with
`dec`/`jnz` in `RawGet` saving another byte and 3 bytes of `.balign 4`
padding).
`lodsb`, `stosb`, `scasw` and `repe cmpsb` each do in one or two bytes what
takes a load, an increment and a branch.  `PutChar` loads `oOut(%rbp)` once
and tests it in `%edi`.

## Chapter 9: motive

Some bytes were never stolen, because the design refused to carry them.

- **newLISP's memory model is also the small one.**  Every value has one
  owner, so there is no collector, no mark bits and no search for roots.  The
  price is that reading a variable copies it.
- **An error is a state, not a jump.**  While one is pending, every evaluation
  gives `nil` and changes nothing, so each call returns the ordinary way.
  There is no unwinding code.
- **Where newLISP's behaviour costs bytes, pagelisp differs.**  Values of
  different kinds have no order, `'x` is the list `(quote x)`, and most
  mistakes give `nil`.
- **What can be Lisp is Lisp:** [lib/pagelisp.lsp](lib/pagelisp.lsp).

## The evidence

A clever saving that changes behaviour is a forgery.  The same programs run
through pagelisp and through newLISP and the transcripts are compared.  A check
build accounts for every cell after every expression (printing `!` on any
leak).  The images boot in QEMU from a floppy, a hard disk and a USB stick
(1 MB geometry-less stick and 64 MB stick).

## The reconstruction

Where all **3,771** bytes of the interpreter core were found at the scene:

| part | bytes |
|---|---:|
| UTF-8 range table | 18 |
| startup and read-eval-print loop | 105 |
| reader: tokens, lists, strings, escapes, numbers | 604 |
| printer and string unpacking | 260 |
| output, cells, free, copy | 186 |
| evaluator: calls, frames, bindings (incl. `CopyBox`) | 625 |
| special forms, `push`, `pop`, `catch` | 809 |
| list and string functions, comparisons | 356 |
| arithmetic | 158 |
| `length`, `append`, `int`, UTF-8 check, `print` | 225 |
| tables: escapes, call offsets, symbols, error messages | 425 |
| **total** | **3,771** |

There is no data section and no runtime library.  The entire interpreter is
[amd64/pagelisp.S](amd64/pagelisp.S).

## Epilogue: the stick that would not boot

The page was closed when a second case opened, in the boot sector in front of
it.  From an emulated 64 MB USB stick, pagelisp booted.  From a 1 MB stick the
machine reset, and reset, and reset.

A dump of memory showed the stack had marched all the way down over the code:
runaway recursion.  But why, on one stick and not the other?  Stopping the
machine before the interpreter's first instruction gave the answer.  Of the
whole image, **only the first sector was there**.

The culprit was the BIOS.  Asked for the small stick's geometry, it answered
"zero sectors per track", and reported no error.  The loader believed it.
Now [amd64/boot.S](amd64/boot.S) reserves the FAT32 BPB area, reads sectors
by number (`INT 13h AH=42h`) where the BIOS allows — falling back to CHS on
error or when extensions are absent — refuses to believe in a track with
nothing on it, and carries a partition table entry.  The stick boots.  The
boot code is **319 bytes** (`shr`/`jnc`, tight `Chs`, `mov %al,PD+10`).

## Pages

One page is **4,096 bytes** of code and constants — boot code (or the Linux
ELF header and shim) **included**.

| Target | Budget | Current |
|---|---|---|
| **One page** (v1) | 4,096 bytes | **4,090 bytes**: boot 319 + core 3,771 (6 bytes free); Linux ELF 3,979 (117 free) |
| **Two pages** (v2) | 8,192 bytes | **7,545 bytes**: boot 319 + core 7,226 (647 free); Linux ELF 7,435 (757 free) — `define-macro`, `lambda-macro`, `args`, the version 2 library, `$it`, `$idx`, contexts, red-black symbol trees, `delete`, line editing, `peek`, `poke`, `read-key`, `load`, files, a small `vi` and Tab completion built; rest planned |
| **Three pages** (v3) | 12,288 bytes | **9,462 bytes**: boot 319 + core 9,143 (2,826 free); Linux ELF 9,352 (2,936 free) — version 2 and floating point |

Only fonts and USB/HID drivers are excluded from the byte count, matching the
C64's three-ROM split: BASIC V2 (`$A000–$BFFF`, 8 KB, two pages) was only the
language interpreter, the KERNAL (`$E000–$FFFF`, 8 KB) held boot init,
screen/keyboard/I/O drivers, and a fixed jump table, and the Character
Generator (`$D000–$DFFF`, 4 KB) held the glyphs accessed directly by hardware.
pagelisp mirrors that design — interpreter core in 1–2 pages, drivers and
console I/O in a separate KERNAL layer behind a fixed jump table, and a
compact scalable DOS-style vector font plus boot-time rasterizer fitting inside
one 4,096-byte page (cached once at boot for fast `fg`/`bg`/`alpha` cell
blits).

## Try it yourself

You need a C compiler, GNU `as` and `ld`, and QEMU to boot the images
(`newlisp` optional for oracle comparisons).

```sh
./configure
make
make quickcheck   # one boot, a few seconds
make check        # every file on every machine, minutes: for a release
make size
```

Boot it in QEMU, with the console in your terminal (Ctrl-A then X leaves):

```sh
qemu-system-x86_64 -nographic -drive format=raw,if=floppy,file=amd64/pagelisp.bin
```

Or run it under x86-64 Linux:

```sh
./amd64/pagelisp
```

Install into a prefix:

```sh
./configure --prefix=/usr/local
make install
```

## On a real PC

`amd64/pagelisp.bin` is a raw disk image for a floppy, a hard disk, or a USB
stick.  [INSTALL](INSTALL) says how to write it to a device.  The PC needs
legacy BIOS boot mode and a COM1 serial console; screen and keyboard drivers
are not yet built.  Tested in QEMU, not yet on real hardware.

## Where it is going

pagelisp currently runs on x86-64 (bare metal and Linux).  Planned work: build out page 2, build out the KERNAL layer (USB/HID drivers, fixed jump table,
scalable vector font + one-time boot-time glyph cache, and RGBA cell-poke
console outside the page budget), boot under UEFI (details tbd) with big integers (details tbd), and port to x86, PDP-11, Commodore 128,
riscv64, armv7, and aarch64.

## Documents

- [The brief](docs/brief.md): the original project brief.
- [Design decisions](docs/design.md): architecture, semantics, one-page/two-page split, KERNAL console, and measured sizes.
- [sectorlisp evaluated](docs/sectorlisp-evaluation.md): techniques from sectorlisp and measured savings.
- [Code-size techniques](docs/techniques.md): 191 techniques and where they apply.
- [Consoles](docs/console.md): screen, keyboard, and scalable vector-font hardware across targets.
- [pagelisp(7)](man/pagelisp.7): manual page.

## Licence

ISC; see [COPYING](COPYING).  `x86/sectorlisp.S` and the sectorlisp tests
included as reference baselines remain under their authors' ISC copyright as
listed in [COPYING](COPYING).
