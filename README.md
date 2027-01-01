# pagelisp

**The Case of the 4096 Bytes.**  One page of memory.  One Lisp that must fit
inside it: newLISP's behaviour, integers, strings, UTF-8, tail calls.  And an
instruction set in which a single call costs five bytes.

The verdict, for the impatient: a newLISP-like interpreter in **3737 bytes** of
x86-64, which boots a PC by itself or runs under Linux.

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

The brief: the most modern and functional Lisp interpreter that fits in one
page of RAM.  Start from [sectorlisp](https://justine.lol/sectorlisp2/), a Lisp
with a garbage collector that fits in a boot sector.  Manage memory, name
things and behave like [newLISP](http://www.newlisp.org/).

What that had to buy:

- newLISP's names and behaviour: dynamic scope, a lambda is a list, `define`,
  `set`, `if`, `cond`, `let`, `while`, `push`, `pop`, `catch`, `throw`,
  `eval`, `apply`.
- newLISP's memory management, one reference only: every value has one owner,
  and there is no garbage collector.
- Proper tail calls.
- 64-bit integers with arithmetic and comparisons.
- Strings that carry their length, and UTF-8: source text is checked, `first`
  and `rest` take whole characters, and `utf8?` checks a string.
- Functions run in place, so a function can rewrite itself while it runs.

[pagelisp(7)](man/pagelisp.7) lists the language and where it differs from
newLISP.

## The timeline

Every figure is the size of the interpreter at a commit.  Follow it: the
number does not only go down.

| bytes | what had just happened |
|---|---|
| 1579 | newLISP's semantics work |
| 2755 | functions that rewrite themselves, `catch` and `throw`, tail calls |
| 2421 | first squeeze |
| 3961 | integers and strings arrive: **135 bytes left** |
| 3879 | second squeeze |
| 4078 | UTF-8 checking moves in: **18 bytes left** |
| 3820 | a run of squeezes, and `setq` is shown the door |
| 3951 | six bugs found and fixed; the fixes are not free |
| 3737 | the fourth squeeze |

Who took the bytes, and how were they got back?

## Chapter 1: the five-byte call

The first suspect is the architecture itself.  x86-64 was not designed for
this.  Pointers are eight bytes, a call is five, a constant is four.

The twelve busiest routines are called through pointers that sit below `nil`:

```
call   *vCons(%rbp)        ; ff 55 c9        3 bytes
call   Cons                ; e8 xx xx xx xx  5 bytes
```

155 call sites take the short form, worth up to 310 bytes.  The pointers do
not ship as pointers: the image holds twelve 2-byte offsets, and a loop of
`lodsw`, `add`, `stosq` inflates them into 96 bytes of RAM.

## Chapter 2: the informer in `%ebp`

`%ebp` permanently holds the address of `nil`.  Returning `nil` is
`mov %ebp,%eax`, two bytes where loading the constant takes five; testing for
it is `cmp %ebp,%eax`, also two.  Those two instructions appear 53 times.

Then everything else is put *near* `nil`.  The symbol table is copied into
zeroed RAM at startup with the interpreter's variables just below it, so every
global is one byte of displacement away.  `true`, `quote` and `lambda` are
`lea 5(%rbp),%eax`: three bytes.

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
first byte ends the name before it**.  Not one NUL among 48 entries.  The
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
loop with a 0 or 1 on the stack.

## Chapter 7: nine words against Unicode

The worst night of the case: checking UTF-8 left 18 bytes in the page.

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
- A routine's last act is `jmp`, not `call` then `ret`:
  The table of pointers makes that a 3-byte tail call, used 26 times.
- Routines fall into one another.  `Read` runs into `GetObject`, `Unpack2`
  into `Unpack`, `Num` into `IntOf`, `DivZero` into `Raise`.
- A branch to a `ret` goes to whichever `ret` is within 127 bytes.

### The double lives

- `\ddd`, `\xhh` and `\uhhhh` are one digit loop.  Count and base load
  together: `mov $0x020a,%ax` means two more digits, base 10.
- One escape table serves both directions.  The reader matches the letter and
  takes the byte; the printer matches the byte and takes the letter.
- Strings are chains of cells, so the allocator, `Free` and the free list
  handle them without knowing what they are.

### The small fry

`xchg` with `%eax` is one byte against `mov`'s two: 61 of them.  `push` and
`pop` move values in one byte.  `push $10` then `pop %rdi` is three bytes
against five.  `lodsb`, `stosb`, `scasw` and `repe cmpsb` each do in one or
two bytes what takes a load, an increment and a branch.

## Chapter 9: motive

Some bytes were never stolen, because the design refused to carry them.

- **newLISP's memory model is also the small one.**  Every value has one
  owner, so there is no collector, no mark bits and no search for roots.  The
  price is that reading a variable copies it.
- **An error is a state, not a jump.**  While one is pending, every evaluation
  gives `nil` and changes nothing, so each call returns the ordinary way.
  There is no unwinding code.
- **Where newLISP's behaviour costs bytes, pagelisp differs.**  `nil` and `()`
  are one object, `'x` is the list `(quote x)`, and most mistakes give `nil`.
- **What can be Lisp is Lisp:** [lib/pagelisp.lsp](lib/pagelisp.lsp).

## The evidence

A clever saving that changes behaviour is a forgery.  The same programs run
through pagelisp and through newLISP and the transcripts are compared.  A check
build accounts for every cell after every expression.  The images boot in QEMU
from a floppy, a hard disk and a USB stick.

## The reconstruction

Where all 3737 bytes were found at the scene:

| part | bytes |
|---|---|
| UTF-8 range table | 18 |
| startup and the read-eval-print loop | 103 |
| reader: tokens, lists, strings, escapes, numbers | 593 |
| printer and string unpacking | 272 |
| output, cells, free, copy | 207 |
| evaluator: calls, frames, bindings | 594 |
| special forms, `push`, `pop`, `catch` | 804 |
| list and string functions, comparisons | 352 |
| arithmetic | 163 |
| `length`, `append`, `int`, UTF-8 check, `print` | 232 |
| tables: escapes, call offsets, symbols, error messages | 399 |
| **total** | **3737** |

There is no data section and no runtime library.  That is the whole
interpreter: [amd64/pagelisp.S](amd64/pagelisp.S).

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
Now it asks for sectors by number where the BIOS allows, and refuses to
believe in a track with nothing on it.  The stick boots.

## Versions

A version number is the size of the interpreter in 512-byte sectors.

| version | what | bytes |
|---|---|---|
| 0.1 | sectorlisp, one sector (the x86 build here) | 463 |
| 1.0 | pagelisp, one page | 3737 |

Each sector added after 1.0 is the next version: 1.1, 1.2 and so on.  The
bytes are code and constants.  The amd64 boot sector in front of the page
(boot code, disk header and partition table) is not counted.

## Try it yourself

You need a C compiler, GNU as and ld, and QEMU to boot the images.

    ./configure
    make
    make check

Boot it in QEMU, with the console in your terminal (Ctrl-A then X leaves):

    qemu-system-x86_64 -nographic -drive format=raw,if=floppy,file=amd64/pagelisp.bin

Or run it under x86-64 Linux:

    make amd64/pagelisp
    amd64/pagelisp

`make size` prints the sizes.

## On a real PC

`amd64/pagelisp.bin` is a disk image for a floppy, a hard disk or a USB stick.
[INSTALL](INSTALL) says how to write it to a stick.  The PC needs a legacy
BIOS boot mode and a serial port: pagelisp does not yet drive the screen or
the keyboard.  It has been booted in QEMU, not yet on a PC.

## Where it is going

pagelisp itself runs on x86-64 so far.  The plan covers x86, PDP-11,
Commodore 128, riscv64, armv7 and aarch64, then line editing and real
keyboards.

## Documents

- [The brief](docs/brief.md): what the project set out to do.
- [Design decisions](docs/design.md), with the size of each feature.
- [sectorlisp evaluated](docs/sectorlisp-evaluation.md): its techniques and
  what each saves.
- [Code-size techniques](docs/techniques.md): 191 of them, and which apply
  where.
- [Consoles](docs/console.md): what each target machine offers for screen and
  keyboard.

## Licence

ISC, see [COPYING](COPYING).  `x86/sectorlisp.S` and the tests taken from
sectorlisp are by its authors, as COPYING says.
