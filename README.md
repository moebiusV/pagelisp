# pagelisp

A historical what-if recreation: **what if the Commodore 64 had shipped with Lisp instead of BASIC as its built-in language?**  Commodore BASIC V2 fit in an 8 KB ROM (two **4,096-byte pages**); pagelisp builds a pleasant-to-use, boot-to-REPL Lisp in one 4,096-byte page or two.  On x86-64 it is **4,094 bytes** of code and constants — a **326-byte** BIOS boot loader and a **3,768-byte** interpreter core — so **2 bytes free** in one page.  It boots a PC by itself or runs under Linux.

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

## Origin and goals

pagelisp was **not grown from [sectorlisp](https://justine.lol/sectorlisp2/)**.  It was inspired by two very different projects:

- **sectorlisp**, for bare-metal size discipline and packing a real Lisp into minimal memory;
- **[newLISP](http://www.newlisp.org/)**, for practical ergonomics: one-reference-only (ORO) memory with no garbage collector, dynamic scope, 64-bit integers, length-counted UTF-8 strings, and readable names.

The aim is a historical what-if recreation — **what if the C64 had used Lisp instead of BASIC as its built-in language?** — delivering a **pleasant-to-use, boot-to-REPL Lisp system in one or two 4,096-byte pages** (matching C64 BASIC V2's 8 KB ROM ceiling), very different from sectorlisp's minimalist metacircular-evaluator goal.  The repository also builds `x86/sectorlisp.bin` (463 bytes) and `amd64/sectorlisp.bin` (558-byte core, 884 bytes with boot code) alongside pagelisp as reference baselines.

What fits in page 1 today:

- newLISP-style names and semantics: dynamic scope, lambda as a list, `define`, `set`, `if`, `cond`, `let`, `begin`, `while`, `and`, `or`, `push`, `pop`, `catch`, `throw`, `eval`, `apply`.
- ORO memory management: every value has one owner and freed cells go straight onto a free list, with no garbage collector.
- Proper tail calls across mutually recursive and dynamic calls.
- 64-bit wrapping integers with arithmetic and comparisons.
- Length-counted strings (may hold any byte) and UTF-8 support: source text is checked, `first` and `rest` slice whole UTF-8 characters, and `utf8?` validates a string.
- Functions execute in place, so a function can rewrite itself with `push` and `pop` while running.

See [pagelisp(7)](man/pagelisp.7) for the full language summary and the deliberate differences from newLISP, and [lib/pagelisp.lsp](lib/pagelisp.lsp) for helpers written in Lisp (`zero?`, `empty?`).

## Pages

One page is **4,096 bytes** of code and constants:

| Target | Budget | Current |
|---|---|---|
| **One page** (v1) | 4,096 bytes | **4,094 bytes**: boot 326 + core 3,768 (2 bytes free); Linux ELF file 3,996 (100 free) |
| **Two pages** (v2) | 8,192 bytes | planned: line editing, namespaces, symbol tree, floats, `define-macro`, `args`, anaphoric variables, more list/string/math functions |

The boot code, or under Linux the ELF header and shim, counts toward page one.  Only fonts and USB/HID drivers are excluded from the byte count, to match the C64's three-ROM split: BASIC V2 (`$A000–$BFFF`, 8 KB, two pages) was only the language interpreter, the KERNAL (`$E000–$FFFF`, 8 KB) held the screen/keyboard/I/O drivers, and a fixed jump table, and the Character Generator (`$D000–$DFFF`, 4 KB) held the glyphs accessed directly by hardware.  pagelisp mirrors that design — interpreter core in 1–2 pages, drivers and console I/O in a separate KERNAL layer behind a fixed jump table, and a compact scalable DOS-style vector font plus boot-time rasterizer fitting inside one 4,096-byte page (cached once at boot for fast `fg`/`bg`/`alpha` cell blits).

## Size timeline

Each figure is the x86-64 interpreter core (`pagelisp core` from `make size`):

| bytes | milestone |
|---:|---|
| 1,579 | newLISP semantics working |
| 2,755 | in-place execution, `catch`/`throw`, proper tail calls |
| 2,421 | first squeeze |
| 3,961 | 64-bit integers and strings |
| 3,879 | second squeeze |
| 4,078 | UTF-8 validation added |
| 3,820 | third squeeze; `setq` dropped |
| 3,951 | six bugs fixed |
| 3,737 | fourth squeeze |
| **3,728** | vtable swap (`vAdvance` for `vAssign`), folded nil returns, tighter `PutChar` |
| **3,768** | `nil` and `()` made two objects, and a sixth squeeze |

## How it fits in 3,768 bytes

x86-64 has 8-byte pointers, 5-byte relative calls, and 4-byte immediate constants.  The main size savings come from encoding and layout:

### Short calls through a RAM vtable

The twelve hottest routines are called through 8-byte pointers unpacked just below `nil` at startup:

```
call   *vCons(%rbp)        ; ff 55 c9        3 bytes
call   Cons                ; e8 xx xx xx xx  5 bytes
```

The image stores only twelve 2-byte offsets; startup expands them into 96 bytes of RAM.  **161** call/jump sites use the 3-byte form (including **25** tail-call `jmp`s).

### `%ebp` anchored at `nil`

`%ebp` always holds `nil`.  Returning `nil` (`mov %ebp,%eax`) and testing for it (`cmp %ebp,%eax`) are 2 bytes each instead of 5 (**31** occurrences).  Interpreter globals and the vtable sit in the `-127..0` window below `nil`, so every global reference uses a 1-byte displacement (`0` `disp32(%rbp)` references in code).  `true`, `quote`, and `lambda` load via 3-byte `lea disp8(%rbp),%eax`.

### Bit-and-order tagging

Values are 32-bit addresses with no tag word:

- Sign bit set (`test`/`js`): cons cell.
- Below `nil` with sign bit clear: boxed integer (even) or string chain (odd).
- In the symbol table: builtins before user symbols, special forms before functions, so a single signed or unsigned compare classifies them.

### NUL-free builtins and self-inspecting operators

- Each builtin entry is a 2-byte offset (high byte `< 0x20`) followed by ASCII name bytes (all `>= 0x20`).  The next entry's first byte terminates the previous name — zero NUL bytes across 49 entries.  Error messages are entries in the same table, so `catch`/`throw` and `print` handle them directly.
- `=`, `<`, `>`, `<=`, and `>=` share one routine (`Rel`) that reads the first two bytes of its own symbol name to decide the comparison (`<`, `=`, `>` are consecutive in ASCII).
- `+`, `-`, `*` use `Arith` as a higher-order loop: calling `Arith` leaves the operator's machine code address on the stack, which `Arith` calls for each argument.  Unary `-` checks whether the return address matches subtraction.
- `set` and `apply`'s `set` share one loop parameterized by the fetch routine on the stack; `and` and `or` share one loop with `0` or `1` on the stack.

### 18-byte UTF-8 validator

`kUtf8` holds nine 16-bit upper bounds for alternating invalid and valid `(lead << 8 | second)` byte pairs:

```
kUtf8:  .word 0xc27f,0xdfff,0xe09f,0xed9f,0xedff,0xefff,0xf08f,0xf48f,0xffff

6:      scasw
        ja     6b
        shr    $2,%edi         ; carry = odd entry (invalid)
        jc     9f
```

Because `kUtf8` is 4-byte aligned, bit 1 of the scan pointer tells whether the matching range was bad or good.  Overlong encodings, UTF-16 surrogates, and code points above U+10FFFF are all rejected.

### Register, stack, and string economy

- Integer printing recurses per digit with no buffer.
- `PutChar` saves a byte by loading `oOut(%rbp)` once and testing it in `%edi`.
- `\ddd`, `\xhh`, and `\uhhhh` share one digit loop; one escape table serves both reading and printing.
- Strings are chains of ordinary cells, so allocation, `Free`, and the free list need no string-specific code.
- **63** register-to-register `xchg` instructions with `%eax` save a byte each over `mov`.  String instructions (`lodsb`, `stosb`, `scasw`, `repe cmpsb`) and `push`/`pop` trim inner loops.

## Byte breakdown

| part | bytes |
|---|---:|
| UTF-8 range table | 18 |
| startup and read-eval-print loop | 103 |
| reader: tokens, lists, strings, escapes, numbers | 595 |
| printer and string unpacking | 272 |
| output, cells, free, copy | 204 |
| evaluator: calls, frames, bindings | 603 |
| special forms, `push`, `pop`, `catch` | 867 |
| list and string functions, comparisons | 305 |
| arithmetic | 163 |
| `length`, `append`, `int`, UTF-8 check, `print` | 235 |
| tables: escapes, call offsets, symbols, error messages | 403 |
| **total** | **3,768** |

There is no data section and no runtime library.  The entire interpreter is [amd64/pagelisp.S](amd64/pagelisp.S).

## Verification

Programs run through both pagelisp and newLISP and their transcripts are compared (with documented differences in `tests/nl/differ.expect`).  The `amd64/pagelisp-check` build verifies after every top-level expression that every allocated cell is either free or reachable from a symbol (printing `!` on any leak).  `make check` boots the bare-metal image in QEMU from floppy, hard disk, and USB stick (1 MB geometry-less stick and 64 MB stick).

## Booting from USB

An emulated 1 MB USB stick originally failed to boot because the BIOS returned zero sectors per track with no error.  [amd64/boot.S](amd64/boot.S) now reserves the FAT32 BPB area, uses LBA (`INT 13h AH=42h`) where supported — falling back to CHS on error or when extensions are absent — defaults to 1.44 MB floppy geometry if CHS reports zero sectors per track, and includes a partition table entry.  The boot code is **326 bytes** (excluding the zeroed BPB header and partition table).

## Build and run

Requires a C compiler, GNU `as` and `ld`, and QEMU for booting the images (`newlisp` optional for oracle comparisons).

```sh
./configure
make
make check
make size
```

Boot the bare-metal image in QEMU (Ctrl-A then X exits):

```sh
qemu-system-x86_64 -nographic -drive format=raw,if=floppy,file=amd64/pagelisp.bin
```

Run natively under x86-64 Linux:

```sh
./amd64/pagelisp
```

Install into a prefix (installs `pagelisp`, `amd64/pagelisp.bin`, `amd64/sectorlisp.bin`, `x86/sectorlisp.bin`, `lib/pagelisp.lsp`, and `man/pagelisp.7`):

```sh
./configure --prefix=/usr/local
make install
```

## On a real PC

`amd64/pagelisp.bin` is a raw disk image for a floppy, hard disk, or USB stick.  See [INSTALL](INSTALL) for writing it to a device.  Legacy BIOS boot mode and a COM1 serial console are required; screen and keyboard drivers are not yet built.  Tested in QEMU, not yet on real hardware.

## Roadmap

pagelisp currently runs on x86-64 (bare metal and Linux).  Planned work: embed `lib/pagelisp.lsp` into the image, build out page 2 (line editing, namespaces, symbol tree, floats, `define-macro`, `args`, anaphoric variables, more builtins), build the KERNAL layer (USB/HID drivers, fixed jump table, scalable vector font + one-time boot-time glyph cache, and RGBA cell-poke console outside the page budget), and port to x86, PDP-11, Commodore 128, riscv64, armv7, and aarch64.

## Documents

- [The brief](docs/brief.md): the original project brief.
- [Design decisions](docs/design.md): architecture, semantics, one-page/two-page split, and measured sizes.
- [sectorlisp evaluated](docs/sectorlisp-evaluation.md): techniques from sectorlisp and measured savings.
- [Code-size techniques](docs/techniques.md): 191 techniques and where they apply.
- [Consoles](docs/console.md): screen and keyboard hardware across targets.
- [pagelisp(7)](man/pagelisp.7): manual page.

## Licence

ISC; see [COPYING](COPYING).  `x86/sectorlisp.S` and the sectorlisp tests included as reference baselines remain under their authors' ISC copyright as listed in [COPYING](COPYING).
