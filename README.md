# pagelisp

A Lisp in one page of memory: a newLISP-like interpreter in 3737 bytes of
x86-64 code and constants, which boots a PC by itself or runs under Linux.

## Why

The aim is the most modern and functional Lisp interpreter that fits in one
page of RAM, 4096 bytes.  The starting point is
[sectorlisp](https://justine.lol/sectorlisp2/), a Lisp with a garbage
collector that fits in a boot sector.  The memory management, names and
behaviour to reach for are [newLISP](http://www.newlisp.org/)'s.

## An example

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

## What is in the page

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

## How it fits

- **newLISP's memory model is also the small one.**  Every value has one
  owner, so a value is freed as soon as its owner is done with it and freed
  cells go on a free list.  There is no collector, no mark bits and no search
  for roots.  The price is that reading a variable copies it.
- **The type is the sign bit.**  A value is a 32-bit address: negative for a
  cell of two words, otherwise a symbol.  This comes from sectorlisp.
- **The symbol table ends the image.**  A builtin is its name and a two-byte
  offset to its handler.
- **Frequent calls are indirect.**  A call through a table held near `nil`
  takes 3 bytes instead of 5.  The table is stored as two-byte offsets and
  unpacked at startup.
- **An error is a state, not a jump.**  While one is pending, every evaluation
  gives `nil` and changes nothing, so each call returns the ordinary way and
  frees what it owns.
- **Where newLISP's behaviour costs bytes, pagelisp differs.**  `nil` and `()`
  are one object, `'x` is the list `(quote x)`, and most mistakes give `nil`
  instead of an error.
- **What can be Lisp is Lisp.**  Such functions live in
  [lib/pagelisp.lsp](lib/pagelisp.lsp), outside the byte count.
- **Every feature is measured, then the whole is squeezed.**  The
  [design notes](docs/design.md) give the bytes each one cost as first
  written, and what each round of squeezing won back.

The behaviour is checked by running the same programs through pagelisp and
through newLISP and comparing what they print.  Where the two are meant to
differ, the expected output is written down in the tests.

## Versions

A version number is the size of the interpreter in 512-byte sectors.

| version | what | bytes |
|---|---|---|
| 0.1 | sectorlisp, one sector (the x86 build here) | 463 |
| 1.0 | pagelisp, one page | 3737 |

Each sector added after 1.0 is the next version: 1.1, 1.2 and so on.  The
bytes are code and constants.  The amd64 boot sector in front of the page
(boot code, disk header and partition table) is not counted.

## Build and run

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
