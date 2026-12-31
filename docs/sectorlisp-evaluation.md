# How sectorlisp got small, and what carries over

Step zero and zero-b of README.md.  Source: `x86/sectorlisp.S` (upstream
c425dee), every upstream revision of it, and Tunney's write-ups.  Byte counts
are of code and constants, measured by building each
revision with GNU as and ld.

## 1. The size history

| revision | bytes | what happened |
|---|---|---|
| 3b26982 | 507 | evaluator following the LISP 1.5 manual |
| 05d2bcb to 522f0a1 | 455 | two dozen small shavings, mostly Peter Ferrie |
| 1e9c7fc | 438 | registers reassigned around the 8086's addressing modes |
| 814c61a | 426 | -16, the smallest without a collector |
| 5a33a6b | 470 | +44: garbage collection added |
| d587ce1 to 540034f | 434 | the collector and evaluator tightened by 36 |
| 28062ac | 465 | +31: READ and PRINT |
| 8812d70 | 463 | HEAD |

So a collector cost about 40 bytes, two I/O builtins about 30, and most of
the gain over the first working version (507 to 426, 81 bytes) came from
register allocation, layout and control flow, not from cleverer Lisp.

## 2. The techniques in sectorlisp

### Data representation

- **The type tag is the sign bit.**  Atoms are addresses of interned strings
  (positive); conses are negative.  `test`/`js` decides, at no cost in cells.
- **NIL is address 0.**  Loading every segment register with 0x7c00 puts the
  program's own first bytes, the string `NIL`, at address 0.  Testing for NIL
  is testing for zero, and nothing has to copy a symbol table into place.
- **The program is the symbol table.**  Builtin names are the start of the
  interned-string list.  Their bytes are also harmless instructions, so the
  BIOS can execute them.
- **The list of strings ends at a double NUL**: no links, no lengths.
- **Cells are two words with no header**, and environments are association
  lists built of the same cells.
- **Two stacks grow from NIL**: strings up, conses in the other half.

### Dispatch

- **Name order is the dispatch table.**  A builtin is recognised by comparing
  its address: `ja` sends everything above `ATOM` to variable lookup, `jb`
  splits `CDR` from `CONS`.  There is no table of pointers.
- **Only `QUOTE` and `COND` are special forms.**
- **Undefined behaviour is free**: no error checks or messages.

### Instruction selection and layout

- **Overlapping instructions.**  `.byte 0xA9` and `.byte 0x3C` swallow the
  next instruction as an immediate, so Assoc, Cadr, Cdr and Car share one
  tail (13 bytes at HEAD).
- **Fall through** instead of `jmp` or `call`; tail jumps instead of
  `call`/`ret`.
- **One-byte instructions**: `xchg %ax,r`, `lodsw`, `scasw`, `stosb`,
  `push`/`pop`; `rep movsb`/`cmpsb` for block copy and compare.
- **Addressing modes chosen for length**: `(%bx,%si)` with `bx=2` held
  permanently gives the cdr without a displacement byte.
- **A custom calling convention**: each routine takes its arguments in the
  registers the caller already has them in.
- **Flags and leftover values as results**: `%bh` is known zero after a
  character is printed and is used as the zero byte.

### Memory management

- **The "ABC" collector** (40 bytes): remember the cons pointer before an
  evaluation, copy the result below the garbage, slide the copy up.  It relies
  on cells being immutable and acyclic, and needs no mark bits, free list or
  roots.

## 3. Wider catalogue

From Abrash (*Zen of Assembly Language* and the *Graphics Programming Black Book*, the
size chapters), Nather, milliForth, sizecoding.org, the NESdev 6502
page, Wozniak's SWEET16, Rodriguez' *Moving Forth*, Ertl on threaded code,
uLisp and articles on ARM, AArch64 and RISC-V code size.

- **Encodings have favourites.**  x86: accumulator forms, short jumps, `inc`
  on a 16-bit register, operating on the half register.  ARM Thumb: registers
  r0-r7 and small immediates get 16 bits.  RISC-V C: registers x8-x15.  6502:
  zero page.  Allocate the hot values to the favoured places first.
- **Skip by swallowing**: an opcode that takes the next instruction as its
  operand (x86 `test $imm`, 6502 `BIT`, PDP-11 `CMP (PC)+`).
- **Data that is code and code that is data**: constants found among the
  opcodes; the RTS trick for jump tables on the 6502.
- **Tail calls, fall-through, inlining of routines called once** work on
  every machine.
- **Use what the ROM already does**: KERNAL or BIOS console routines.
- **A virtual machine.**  Write the evaluator in a denser instruction set and
  interpret that: SWEET16 (about 300 bytes, Integer BASIC 20% smaller, a
  tenth of the speed), token threading (one byte per operation), Forth's
  direct and indirect threading (one address per operation).  It costs a
  fixed interpreter and repays it only when there is enough code.
- **Denser data**: packed symbol names (uLisp once put three characters in a
  16-bit word), tags in alignment bits, CDR coding.
- **Look the key up in a packed table** (x86 `repnz scas`) with a parallel
  table of 2-byte offsets; from about five cases this beats compare-and-jump.
- **Return results in the flags**, count down to zero, keep hot variables
  within a short displacement of one base register.
- **Shared entry stubs and merged tails**: set a parameter, fall into the
  common body.
- **The address arithmetic as control.**  In "The Story of Mel" (Nather,
  1983) Mel Kaye ends a loop with no test: the data sits at the top of memory,
  so stepping past it carries into the opcode and makes a jump; instructions
  double as numeric constants.
- **Measure every change.**  Upstream reverted two "savings".

### A smaller interpreter than sectorlisp: threaded Forth

milliForth is a Forth in 336 bytes of x86 (sectorFORTH: under 512), against
sectorlisp's 436-byte version that it compares itself with.  It uses threaded
code (`lodsw`/`jmp ax` is the whole inner interpreter), about a dozen
primitives with the rest defined in the language, a dictionary whose length
byte carries the flags, its state in one struct off a base register, the
input buffer at address 0, and `db 0x3d` to swallow instructions.  A Forth is
not a Lisp, but it shows what a threaded core costs.  The author says newLISP
itself started as a Forth (the public history read so far does not mention
it).  A candidate design for pagelisp, to be measured against the direct
assembly evaluator: a few threaded primitives, with the evaluator written as
a thread.

## 4. What carries over to each machine

"yes" is the same technique; anything else names the substitute.

| technique | PDP-11 | C128 (8502) | riscv64 | amd64 | armv7 Thumb-2 | aarch64 |
|---|---|---|---|---|---|---|
| sign bit as tag | yes (`MOV`/`TST` set N) | `BIT`/`BMI` on the high byte | `bltz` | yes | `bmi` | `tbnz` on the top bit: one instruction |
| NIL at address 0 | load at 0, below the vectors' needs | no: compare a 16-bit NIL, or place atoms so that the high byte is 0 | base register holds NIL | paging or a base register | base register | base register |
| program as symbol table | yes, if the first words can be skipped | yes (PRG, no execution of the header) | with the base register | yes | with the base register | with the base register |
| address order as dispatch | yes | two-byte compares: weaker | yes | yes | yes, or `tbb` | yes, or a table of byte offsets |
| overlapping code | at word granularity only | yes (`BIT`) | at 2-byte granularity, fragile | yes | at 2-byte granularity, fragile | hardly (fixed 4 bytes) |
| one-byte/short forms | 16-bit instructions, `(R)+`, `SOB` | 1-byte implied instructions | RVC, Zcb | fewer: REX, `inc r32` is 2 bytes | 16-bit forms for r0-r7 | none |
| `lods`/`stos` | `(R)+`, `-(R)` | `(zp),Y` plus `INY` | load, then `c.addi` | yes (`lodsw` is 2 bytes) | `ldmia`/`stmia` | post-indexed `ldrh`/`ldp` |
| cheap push/pop of state | `MOV R,-(SP)` | `PHA`/`PLA`, 8 bits only; software stack for cells | `c.sdsp`; Zcmp `push`/`popret` | yes | `push {..,lr}` / `pop {..,pc}`: 2 bytes each | `stp`/`ldp`: 4 bytes |
| ABC collector | yes | yes, but recursion needs a software stack | yes | yes | yes | yes |
| virtual machine (not in sectorlisp) | little to gain: already dense | likely to pay (16-bit operations) | to be measured | to be measured | little to gain | likely to pay |

The "to be measured" and "likely" entries are expectations, not results.

Notes per machine:

- **PDP-11.**  Cells must be word aligned; atoms are read as bytes.  The I/O
  page takes the top 8 KB, so the cons region sits between 0100000 and
  0157777.
- **C128.**  A 16-bit cell pointer must live in zero page, so every car and
  cdr is several instructions: the largest port is expected here.  The MMU
  can relocate zero page and the stack.  Console through the KERNAL
  (`CHRIN` $FFCF, `CHROUT` $FFD2, `GETIN` $FFE4).
- **riscv64.**  No flags: compare-and-branch.  16-bit cells (`lh`) off a base
  register keep the image and the heap small.
- **amd64.**  String instructions survive; 16-bit operations pay a prefix, so
  work in 32-bit registers and load 16-bit cells with sign extension.  The
  bare-machine build also pays for the switch to long mode.
- **armv7.**  Build as Thumb-2 throughout.  `cbz`/`cbnz` for NIL tests.
- **aarch64.**  Every instruction is 4 bytes, so count instructions: pair
  loads and stores, shifted operands, conditional selects.

## 5. What does not survive newLISP semantics

The ABC collector assumes immutable cells.  ORO gives every value one owner
and frees what is not kept, and `set` rebinds symbols, so the collector goes
and copying and freeing replace it.  Likewise "undefined behaviour is free"
ends where newLISP defines an answer (an unbound symbol is `nil`), and UTF-8
validation is pure added code.  Whether the whole fits in 4096 bytes is
settled by building it.
