# Code-size techniques for pagelisp

Every technique found so far for fitting a Lisp into 4096 bytes, one numbered
entry each, then a table of which apply to which machine.  A port works down
the list.  Compiled 2026-12-31.

Targets: **x16** (x86 16-bit), **x64** (x86_64), **P11** (PDP-11), **C128**
(8502), **RV** (riscv64), **T2** (armv7 Thumb-2), **A64** (aarch64).  "all"
means all seven.

Names in parentheses are sources, listed at the end; `eval` is
[sectorlisp-evaluation.md](sectorlisp-evaluation.md).  Byte figures are the
source's own, for the source's program.  **[inf]** marks an inference of ours,
including every transfer of a technique to a machine its source does not
discuss.

## A. Design and language level

1. Design before squeezing: most gain comes from algorithm, representation and register allocation, not peepholes. (abrash-notes; eval: 507 to 426 bytes.) all
2. Measure every change and revert "savings" that grow the image. (eval; arm-codesize-aykevl) all
3. Make only QUOTE and COND special forms; add the rest in Lisp or later. (eval) all
4. Do not check a keyword that position already determines (LAMBDA head unchecked): 2 bytes. (tiny-sectorlisp2) all
5. Leave undefined behaviour unchecked: no error paths or messages, where newLISP does not define an answer. (eval; tiny-sectorc; tiny-tinylisp) all
6. If errors must be reported, print a number or code address, not text. (tiny-pittman-tbek) all
7. A variant without COND shows what a special form costs: sectorlisp 436 bytes, COND-free variant 425. (tiny-sectorlisp2) x16
8. Print a single glyph for the dotted pair (bullet instead of " . "). (tiny-sectorlisp-friendly) x16; [inf] a plain "." on serial consoles.
9. Do not build in T or other symbols that Lisp code can define itself. (tiny-sectorlisp-friendly) all
10. Keep a small native core and define the rest in the language (about a dozen Forth primitives). (milliforth; sectorforth; eval) all
11. Write the evaluator in a compact bytecode or virtual machine and interpret it; pays only above a certain size. SWEET16 about 300 bytes, Integer BASIC 20% smaller, 1/10 speed. (abrash-notes; 6502-sweet16-porter; 6502-dwheeler; tiny-basic; tiny-pittman-tbek) all; [inf] most likely on C128, RV, A64, little on P11.
12. A bytecode of 1-byte opcodes with self-relative short jumps (±31) and shared stack. (tiny-pittman-tbek) all
13. Forth-style threading with 1-byte addresses (2-byte aligned gadgets) did not pay at 512 bytes: same size as straight code. (tiny-sectorc) x16; [inf] a warning for all.
14. Threading models differ in size: a measured 6502 DTC kernel 596 bytes, MTC 584. (6502-milliforth) C128
15. Threaded code is dense when definitions are shared, but has no free proper tail calls; design them in. (tiny-muforth-threaded) all
16. Subroutine threading: a call per word, TOS in a register; a 4-byte CALL may replace a 2-byte cell, but primitives lose their NEXT. (forth-moving1; thumb-armforthlite: 436-byte example, about 400 as Thumb-2, 72 bytes setup) all
17. Keep top of stack (or current value) in a register. (forth-moving1; thumb-armforthlite; tiny-miniforth-blog) all

## B. Data representation

18. Type tag in the sign bit: atoms positive, conses negative; `test`/`js` costs no cell space. (eval) all
19. NIL at address 0, so the NIL test is a zero test and nothing must be copied into place. (eval; tiny-sectorlisp-friendly) x16; [inf] elsewhere a base register that holds NIL.
20. The program's first bytes are the symbol table: builtin names are the start of the interned strings, and execute as harmless code. (eval) x16; [inf] all with a base register.
21. Intern strings as a list ended by a double NUL: no links, no lengths. (eval) all
22. Two-word cells without header; environments are association lists of the same cells. (eval) all
23. Cons indices as 16-bit cells off a base register keep code and heap small. (eval [inf there]; aarch64/riscv notes) RV, x64, T2, A64
24. Two regions growing from one point: strings up, conses down/other half. (eval) all
25. NaN boxing: one double holds every type; needs floating point, so of no use here. (tiny-tinylisp) [inf] none.
26. Tags in alignment bits; CDR coding; packed symbol names (three characters in 16 bits). (lisp-ulisp-impl; eval) all
27. Replace a name by a 32-bit hash in each dictionary entry (flags and length packed in), so headers are fixed-size: 12 bytes. (riscv-fiveforths-explain) RV; [inf] a printer then cannot print names, so it does not suit a Lisp.
28. Name lengths carry flags in their high bits; a high bit marks the last character of a literal. (milliforth; tiny-pittman-tbek) all
29. Keep interpreter state in one struct off a base register. (milliforth) all
30. Store variables inside the immediates of instructions that use them. (tiny-miniforth-blog) x16; [inf] not where code must be in ROM.
31. Initialise data statically in the image; rely on zeroed memory and do not zero it again. (abrash-notes; arm-codesize-aykevl) all
32. Make initial values zero or make one struct carry the few non-zero ones. (arm-codesize-aykevl) all
33. Stack/variable start values as data beat code that stores them (2 bytes per variable address). (tiny-miniforth-blog) x16
34. Split pointer tables into a low-byte and a high-byte table: 2 bytes and 4 cycles saved. (6502-nesdev-optim) C128
35. 16-bit (or 1-byte) offsets in tables, never full pointers. (abrash-notes; x86-agner-asm) all
36. Order struct fields and data by size; hand-pack to remove holes. (arm-codesize-aykevl; x86-jart-sizetricks) all
37. Pack a list of flags or small counts into one integer and unpack by shifting: Crinkler stores a whole rising weight list as one 32-bit word of "increment here" bits. (demo-crinkler-secrets) all

## C. Dispatch and control flow

38. Order builtin names so that address comparison is the dispatch (`ja`/`jb` ranges), with no table. (eval) all; weaker on C128.
39. Look the key up in a packed table (`repnz scasw`) with a parallel table of 2-byte offsets; wins from about five cases. (abrash-notes; eval) x16, x64; [inf] a short loop elsewhere.
40. A table of <16-bit token, 16-bit code> pairs adds an operator for 4 bytes; 14 operators = 56 bytes plus the scan. (tiny-sectorc) x16
41. Byte/halfword jump tables `tbb`/`tbh`. (thumb-chen-calls) T2
42. The RTS trick: push target-1 and return. Saves 6 bytes (4 if the temporary is in zero page) over an indirect jump. (6502-nesdev-optim; 6502-forum-tricks) C128
43. Proper tail calls: `jsr`+`rts` becomes `jmp` (1 byte on 6502). (6502-nesdev-optim; 6502-ctalkobt-guide; abrash-notes) all
44. Fall through into the next routine instead of jumping; order routines for it. (eval; 6502-vtl02; tiny-miniforth-blog) all
45. Entry stubs that set a parameter and fall into a common body; merge identical tails. (abrash-notes; tiny-miniforth-blog) all
46. Inline routines called once: 4 bytes on 6502. (6502-nesdev-optim) all
47. Factor repeated sequences into subroutines; reuse an existing return byte by jumping to it. (arm-codesize-aykevl; x86-sizecoding-general) all
48. Skip the next instruction by making it an operand: x86 `test/cmp imm` (A8/A9/3C/3D/B9), 6502 `BIT`, PDP-11 `CMP (PC)+`. (x86-golf-se; tiny-miniforth-blog; eval) x16, x64, C128, P11; [inf] not A64.
49. Overlapping functions: entry bytes (`.byte 0xF6/0x3C/0xAF`) give several functions one tail (13-byte shared Assoc/Cadr/Cdr/Car). (x86-jart-sizetricks; eval) x16, x64
50. Jump into the middle of an instruction to reuse its immediate as an opcode. (x86-sizecoding-general; x86-golf-se) x16, x64; [inf] also 6502.
51. A private calling convention per routine: arguments where callers already have them. (eval; x86-golf-se; abrash-notes) all
52. Return status in flags (ZF/CF) and values as leftovers. (abrash-notes; x86-golf-se; eval) all with flags; not RV.
53. Count down to zero and use the counter as index; let the loop instruction set the flag. (abrash-notes; arm-golf-se) all
54. Negative index from the end of a buffer so the index increment is also the loop test (3 instructions per loop). (thumb-m0-tips) T2, A64 [inf], C128 [inf]
55. Do-while loops; put the test at the bottom. (x86-golf-se) all
56. Compiler-style structure wastes `jmp`s: rearrange so conditional branches fall into place; 4 bytes in one case. (6502-nurpax-dirty) all
57. Use conditional branch (2 bytes) where the flag is known, instead of `JMP` (3 bytes). (6502-nesdev-optim) C128
58. Loop exactly twice with `cmc; jc` (3 bytes), thrice with `inc; jpo`. (x86-sizecoding-general) x16
59. Select a value then store once; preload the default before testing. (abrash-notes) all
60. Sink common instructions out of both arms of a condition; turn if/else stores into one select. (thumb-llvm-slides) all
61. Address arithmetic as control: let an index overflow into the opcode. A curiosity only. (story-of-mel) none [inf]
62. Coroutine swap in one word: `JSR PC,@(SP)+`. (pdp11-40-handbook) P11
63. Inline arguments after the call, read with `(R5)+` via `JSR R5`; 6502 equivalent reads through the return address. (pdp11-40-handbook; pdp11-joev-calling; pdp11-toronto-subr; pdp11-subprog-memo) P11; [inf] all.

## D. Instruction selection: x86 (16-bit and 64-bit)

64. Accumulator forms are 1 byte shorter; keep the hot value in AL/AX/EAX. (x86-agner-asm; x86-golf-se) x16, x64
65. `xchg ax,r` is 1 byte (mov is 2); use when the source may be lost. (abrash-notes; x86-golf-se) x16, x64
66. Zero with `xor`/`sub`, then store that register repeatedly; `mul` zeroes two registers; `aam 1` and others. (abrash-notes; x86-golf-se) x16, x64
67. Small constants: `push imm8; pop r` (3 bytes), `xor`+`inc`, `or r,-1` (3 bytes), `lea` from a register with a known value. (x86-golf-se; x86-so-size; x86-devto-bartosz; elf-tchajed) x16, x64
68. `cbw`/`cwd`/`cdq` to extend or to zero DX. (abrash-notes; x86-golf-se) x16, x64
69. Use the known start-up register values (.COM, boot sector, Linux static). (x86-golf-se; x86-sizecoding-start) x16, x64
70. `test r,r` not `cmp r,0`; `test al,imm` short; `inc`/`dec` preserve CF. (abrash-notes; x86-agner-asm) x16, x64
71. `lods/stos/movs/scas/cmps` with `rep`; count 0 needs no guard; `lodsw`/`scasw` to step a pointer by 2. (abrash-notes; x86-devto-bartosz; eval) x16, x64
72. `xlat` for byte lookup; `loop`, `loopz`, `jcxz`/`jrcxz`. (abrash-notes) x16, x64
73. Set CF/ZF once and use `adc`/`sbb`: `adc si,127` adds 128 one byte cheaper; `add r,-128` is `sub r,128`. (x86-sizecoding-general; x86-golf-se; x86-agner-asm) x16, x64
74. Use the whole register when the upper half is free (`inc cx`, 2 bytes, against `add cl,1`, 3). (x86-sizecoding-general) x16
75. Choose addressing modes for length: `(bx,si)` with a constant held in BX avoids displacements. (eval; x86-agner-asm) x16
76. Keep hot variables within a disp8 of one base register (`[bp-X+VAR]`). (tiny-miniforth-asm; x86-agner-asm; abrash-notes) x16, x64
77. RBP/R13 as base always need a displacement; `[ebx+ebx]` is shorter than `[ebx*2]`. (x86-agner-asm) x64
78. `lea` computes x*2,3,5,9 and three-operand sums. (x86-golf-se) x16 (32-bit prefix costs), x64
79. `imul r,imm8` for multiply by constant and hashing. (x86-golf-se) x16, x64
80. In 64-bit: use 32-bit operand size, avoid r8-r15 and sil/dil (REX prefix). (x86-golf-se; x86-agner-asm) x64
81. In 64-bit: copy a register with `push`/`pop` (2 bytes against 3). (x86-golf-se) x64
82. In 64-bit: keep data below 2 GB so 32-bit pointers work; note a 32-bit base register inside `[]` costs a 67 prefix. (x86-golf-se) x64
83. Keep branches in short-jump range; no alignment padding. (abrash-notes) x16, x64
84. `push` as store: build tables and literals on the stack; pop arguments with SP; return by `jmp r`. (x86-sizecoding-general; abrash-notes) x16, x64
85. `int3`/`into` as a 1-byte call through a vector; `int 29h` DOS putchar. (x86-golf-se) x16; [inf] only if we own the IVT on bare metal.
86. Code bytes as constants: find a needed value among the opcodes. (x86-sizecoding-general; demo-pouet-3112 / 8791) all
87. 64-bit mode loses `les`, segment push/pop, `aam/aad/aaa`, one-byte `inc`/`dec`. (abrash-notes) x64
88. Assembler choice changes size (short `xchg` form, etc.); read the disassembly. (x86-golf-se; arm-golf-se) all

## E. Instruction selection: PDP-11

89. PC-relative data next to indexed operand: `$xx,xx(reg)` as `(PC),xx(reg)`. (pdp11-vcfed-codegen) P11
90. `CLR r; BISB x,r` replaces load then `BIC` to take an unsigned byte. (pdp11-vcfed-codegen) P11
91. `BIT` to test bits without destroying; `MOV` already sets N and Z, so drop `TST`. (pdp11-vcfed-codegen) P11
92. `MOV PC,SP; CMP -(SP),-(SP)` sets the stack and drops it by 4 in one word. (pdp11-gunkies-boot; pdp11-absloader) P11
93. One-word calls through a register (`JSR PC,(R5)`, 004715) once R5 holds the routine. (pdp11-absloader) P11
94. `SOB` loop, `MARK`, `SXT`. (pdp11-insset; pdp11-40-handbook) P11
95. `(R)+`, `-(R)` for strings and stacks; threaded NEXT is two words, `MOV (IP)+,W; JMP @(W)+`. (pdp11-figforth; eval) P11
96. Save registers on the stack instead of fixed temporaries: 4 words fewer in the handbook example. (pdp11-40-handbook, fig. 5-4/5-5) P11
97. `ADD #n,SP` to drop several arguments instead of several pops; `MUL` into an odd register keeps only the low word. (pdp11-toronto-subr) P11
98. `ASR`/`ROR` to test the low bit in C, `ASL` to restore; `SWAB`+`BIS` to build a word; `TSTB`/`BPL` to poll a device. (pdp11-absloader; pdp11-gunkies-boot) P11

## F. Instruction selection: 6502 / 8502 / C128

99. Zero page for everything hot; zp addressing saves a byte per access. (c128-intoinside; 6502-sizecoding-6502; eval) C128
100. Peepholes: drop redundant load/store, use TAX/TXA for temporaries, track known constants. (6502-ctalkobt-guide) C128
101. Skip `CLC`/`SEC` when carry is known; adjust the constant by one. (6502-nesdev-optim) C128
102. `BIT` puts bits 7 and 6 into N and V without touching A; test bits from the top with `ASL`; 1 byte per comparison. (6502-nesdev-optim) C128
103. Drop `CMP` for 0, $80 and loop ends by using N/Z/C already set. (6502-nesdev-optim) C128
104. Illegal opcodes (e.g. `LAX #0` doing double duty). (6502-sizecoding-c64) C128 [inf: check on 8502]
105. Stack as temporary instead of a variable; read-modify-write on the variable itself. (6502-nesdev-optim) C128
106. Split 16-bit data stack into separate low/high zero-page arrays indexed by X. (6502-dwheeler) C128
107. Keep the high result byte in Y or A instead of memory in 16-bit add/shift loops. (math-nanochess-8bit) C128
108. Reuse zero-page values that ROM routines leave behind (screen pointer after scroll). (6502-nurpax-dirty: winners 33-34 bytes) C128 [inf: C128 addresses differ]
109. Call ROM routines for side effects and arithmetic, not only I/O (`jsr $abba` clears X and $13; $B5FF increments $23; BASIC FP). (6502-codebase-sizecoding; 6502-sizecoding-c64) C128 [inf: C64 addresses; C128 needs its own survey]
110. MMU: `$D507-$D50A` relocate zero page and stack to any page (second stack or fast window per context). (c128-c64wiki-memory; c128-intoinside: 30-byte copy routine) C128
111. MMU preconfiguration: any write to `$FF01-$FF04` loads a stored configuration, so a bank switch is one `STA`. (c128-bruchon-mmu) C128

## G. Instruction selection: RISC-V, Thumb-2, AArch64

112. Put hot values in x8-x15: RVC 16-bit forms only reach them; about half of static instructions compress, image about 25-30% smaller. (riscv-waterman-ms; riscv-compressed; riscv-sizecoding-wiki) RV
113. Offsets: small, positive, scaled; `sp`-relative forms reach further. 15-instruction example 42 bytes against 60. (riscv-compressed) RV
114. RV64 has no 16-bit direct call (`c.jal` is RV32); `c.jalr` through a register is 16-bit. (riscv-compressed) RV
115. Linker relaxation: `auipc+jalr` to `jal`; `gp`-relative globals within ±2 KiB in one instruction. (riscv-maskray-relax) RV
116. Zcb (`c.lbu/c.lhu/c.sb/c.sh/c.mul/c.not/c.zext/c.sext`): typically 0.5-2%. (riscv-codasip; riscv-zc-spec) RV, only if the chip has it
117. Zcmp `cm.push/popret` and Zcmt table jump: Zc total 12.5% on benchmarks. (riscv-codasip; riscv-zc-spec) RV, microcontroller cores only; [inf] not on RV64GC application hardware.
118. Without compressed push/pop, share one prologue/epilogue routine for register saves. [inf] RV
119. Use `s`-suffixed instructions and r0-r7 to get 16-bit encodings (`movs` 2 bytes, `mov.w` 4). (arm-golf-se) T2
120. `ldm/stm/push/pop` for blocks; `stm r1!,{r0}` is 2 bytes against 4 for post-indexed `str`. (arm-golf-se; thumb-m0-tips) T2
121. `cbz`/`cbnz` (forward only, up to 126, r0-r7); `b` 16-bit within ±2 KB; `bx` 16-bit; `pop {pc}` returns. (thumb-chen-calls) T2
122. IT block to stop narrow instructions setting flags, or for short conditionals. (arm-golf-se) T2
123. Keep literal pools 4-byte aligned so `adr`/`ldr=` stay narrow. (arm-golf-se) T2
124. Narrow load/store offsets are small (byte 0-31, halfword 0-62, word 0-124, SP 0-1020): choose the base constant so the most-used offsets fit. (thumb-llvm-slides) T2
125. `lsls r,r,#n` instead of `and`+`cmp` to test a low-bit mask: 4 bytes against 8. (thumb-llvm-slides) T2
126. Flags to mask without branching: `sbcs r,r,r`; zero test `cmp r,#1; sbcs`; equality `subs; subs #1; sbcs`. (thumb-m0-tips) T2
127. `uxtb`/`uxth`, `lsls/lsrs` for extraction; high registers only work with add/cmp/mov/bx/blx. (thumb-m0-tips) T2
128. Do not expand division by constant into multiply/shift; call or use `udiv`. (thumb-llvm-slides) T2 [inf: `udiv` needs ARMv7 idiv support]; A64
129. Use native-width variables; narrow types cost extension instructions. (arm-codesize-aykevl) RV, T2, A64
130. AArch64 has fixed 4-byte instructions: count instructions; `ldp/stp` and post-indexed load/store. (eval; aarch64-videolan-tips) A64
131. `cbz/cbnz/tbz/tbnz`, `csel/csinc/cset/cneg`, shifted and extended operands, `ubfx/bfi`, `madd/msub`, logical immediates, `wzr/xzr`. [inf; size-specific AArch64 sources were not found] A64

## H. Memory management

132. ABC collector: remember cons pointer, evaluate, copy the result below the garbage, slide it up. About 40 bytes. Needs immutable acyclic cells. (eval; tiny-sectorlisp2) all. Not valid once `set` mutates (eval).
133. ORO instead: one owner per value, copy and free; no collector roots or mark bits. [inf from design.md / eval] all
134. No free list when allocation is a bump pointer reset per evaluation. (eval) all
135. Use a segment register (or base register) itself as the allocator. (tiny-sectorlisp-friendly) x16
136. Allocate temporaries on the stack rather than in named globals (or the reverse: globals off a base register; measure). (arm-codesize-aykevl; x86-agner-asm) all

## I. Strings and UTF-8

137. `c <= ' '` for whitespace, `c <= ')'` for space and parentheses. (tiny-sectorlisp-friendly) all
138. `and al,~0x20` detects space/NUL and folds case at once. (tiny-miniforth-blog) x16, x64; [inf] all
139. Merge word reading with number parsing. (tiny-miniforth-blog; tiny-sectorc) all
140. Treat any unknown word as a number with no separate check. (thumb-armforthlite; tiny-sectorc) all
141. UTF-8 by table-driven DFA: Höhrmann's is 256 class bytes plus a small transition table. (math-hoehrmann-utf8) all; [inf] over 350 bytes, too big here.
142. Shift-DFA: one integer per input class, `state = row >> state`; tables are 1-2 KiB. (math-pervognsen-shiftdfa; math-orlp-utf8dfa) [inf] none as published; see 158 for a reduced form.

## J. I/O and boot

143. Use firmware/ROM console services (BIOS, KERNAL $FFD2/$FFE4, SBI, semihosting/UART). (eval; 6502-sizecoding-c64; aarch64-rrampage-gist) all
144. PL011 UART on QEMU virt: data at 0x09000000, flags +0x18: poll and store. (aarch64-rrampage-gist) A64
145. BASIC stub costs 14 bytes; autostart through a vector ($326: 6 bytes total overhead), stack $1F8 (4), or zero page. (6502-sizecoding-c64; 6502-nurpax-dirty; demo-pouet-8791) C64 figures; [inf] C128 has its own boot sector autostart and BASIC starts at $1C01.
146. Boot sector: loaded at 0000:7C00, drive in DL; set segments so the image is at offset 0. (x86-sizecoding-start; eval) x16
147. A self-modifying loader whose input overwrites its own code. (pdp11-absloader; pdp11-gunkies-boot) P11 [inf: loader only]

## K. Executable format (Linux shim, PRG; outside the bare-metal 4096 unless counted)

148. Flat hand-written ELF with program header overlapping the ELF header. (tiny-elf; elf-nathanotterness; elf-tmpout: 80-byte exit, 73-byte variants; pagelisp's Linux build has a 104-byte header, file 2952 to 833 bytes, measured) x64
149. 32-bit ELF can be 45 bytes, relying on padding the kernel no longer gives 64-bit. (tiny-elf, elf-teensy) x86-32
150. Put code or strings in header fields the loader ignores (offsets 4, 40 and others). (elf-pablotron; x86-pablotron-tiny: 456 to 114 bytes; riscv-tinyhello-asm) x64, RV, A64
151. Published hello-world floors: x86 73, ARM 83, x64 112, RV64 112, AArch64 124 bytes. (aarch64-tinyhello) x64, RV, T2, A64
152. Static link and strip: 14 K to 4.3 K for C; sstrip removes section headers; merge .text/.rodata. (elf-tchajed; demo-in4k-linux-static; demo-linux4k-twiren) x64 [inf: irrelevant to a flat binary]
153. Compiler flags if any C remains: -Os/-Oz, LTO, gc-sections, no unwind tables. (arm-codesize-aykevl; thumb-systemonchips; thumb-llvm-slides) all
154. Linux syscalls preserve registers; `syscall` clobbers only rcx and r11. (x86-golf-se) x64

## L. Mathematical squeezes (judgements of use to a Lisp are all [inf])

155. Range test with one compare: `(x - lo) <u n` (`sub; cmp; jb`, or `sbcs` mask). (thumb-m0-tips; math-bithacks) all. Use: reader digits and letters, UTF-8 lead and continuation bytes, printable keys in the line editor.
156. Set membership as bits in a constant: `mask >> (c - base) & 1`. [inf] all. Use: delimiters `space ( ) ' "` below 64; line-editor control keys ^A ^E ^W as a mask. Poor on C128 (no wide shift). Loses to 137 when a range already works.
157. UTF-8 continuation test is one signed compare (`(int8)b < -64`); length of a lead byte is the count of its leading ones, found by shifting left until the sign clears. [inf] all. Use: UTF-8 validation and cursor movement/delete in the line editor.
158. State machine in integers: keep "continuation bytes still needed" plus allowed range for the next byte, instead of a table. [inf] all. Use: full UTF-8 validation including overlongs, surrogates and > U+10FFFF (first continuation byte range depends on E0, ED, F0, F4). Shift-DFA constants (142) show the packed form; with 12 states it needs 32/64-bit words and solver-found constants.
159. Print integers by recursion: divide, recurse on quotient, emit remainder; no buffer. [inf] all. Use: printer. On C128 the stack is 256 bytes, so depth is bounded by digit count only, which is fine.
160. Parse integers by Horner: `n = n*10 + d`, `*10` as `lea`,`lea` or two shifts and an add. (demo-speccy-sizecoding, constant multiplication) all. Use: reader. Same loop can serve hex with base in a register.
161. Divide by 10 by reciprocal: `(x*205)>>11` exact to 1028; `(x*0xCCCD)>>19` to 262148; shift-add sequence without multiply. (math-so-div10) all. Use: printer only on C128 (no divide); with `div`/`udiv`/`divu` the instruction is smaller. P11 has `DIV`.
162. Base conversion by repeated subtraction of powers of ten, or shift-subtract division shared with Lisp `/` and `%`. [inf; 6502 routines listed in 6502-codebase64-base] C128. Use: one division routine for printer and arithmetic.
163. Shift-and-add multiply in about 10 bytes (Z80) rather than tables; squares table identity xy=(x²+y²-(x-y)²)/2 is for speed and costs 512 bytes. (demo-speccy-sizecoding; math-6502-mult; math-nanochess-8bit) C128; T2/RV/x86 have hardware multiply. Use: `*`; the table does not apply.
164. Two coordinates from one multiply by 0xCCCD (x/y without DIV). (x86-sizecoding-general) [inf] none: no 2-D screen.
165. Branch-free sign, abs, min/max, conditional negate. (math-bithacks; hakmem; thumb-m0-tips) all. Use: printer's minus sign and reader's negative numbers (negate under a mask); small gain only.
166. SWAR zero-byte / byte-in-range tests on words. (math-bithacks) [inf] none: constants are larger than a byte loop.
167. Small string hash (djb2, `imul imm8`) to replace string compare in symbol lookup. (riscv-fiveforths-explain; x86-golf-se) [inf] poor fit: interning with a linear byte compare is smaller and the printer needs the names.
168. Perfect hash or name-order trick so that builtin number = f(address). (eval; demo-crinkler-secrets import hashing) [inf] use name order (38); hashing builtins costs more than it saves at this count.
169. Generate tables at run time instead of storing them (sine by second differences: about 40 bytes for a 64-byte table; 6502 generator). (demo-speccy-sizecoding; 6502-sizecoding-6502) [inf] use: a 256-entry character-class table built by code, only if several routines share it; otherwise compares are smaller.
170. Run-length encode sparse tables: decompressor 14 bytes. (x86-jart-sizetricks) x16, x64. [inf] only worth it with a sparse table of a hundred bytes or more, which we should not have. Expands into RAM beside the image (data, so see M).
171. δzd encoding: store deltas, zig-zag and compress monotonic tables. (x86-jart-sizetricks) [inf] use: name-offset tables could be 1-byte deltas summed at lookup (no decompression).
172. Looping and parity tricks, `cdq`+AND/XOR/MUL piecewise functions. (x86-golf-se; x86-sizecoding-general) x16, x64. [inf] opportunistic only.

## M. Compression and self-decompression (the unpacked image would not fit in the 4096-byte page)

173. Context mixing plus arithmetic coding (Crinkler): best for 1k/4k Windows intros; decompressor about 220 bytes (432 with header), needs hundreds of MB. (demo-crinkler-secrets; demo-crinkler-manual; demo-in4k-crinkler) x86 only. [inf] not usable.
174. LZ depackers: ZX0 65-90 bytes on Z80; binary to 30-60%. (demo-speccy-sizecoding) [inf] C128 and others could, but the unpacked code is outside the page. Needs self-decompression.
175. Exomizer on 6502 adds about 267-288 bytes. (demo-exomizer-doc) C128. Needs self-decompression.
176. Shell dropper with xz/LZMA (42-byte stub) or a memory dropper (vondehi). (demo-in4k-linux-static) x64 Linux only; not bare metal. Needs self-decompression.
177. Expand a marker byte (0xFF) into the repeated NEXT+link fields at boot: saved 19 bytes. (tiny-miniforth-blog) x16. Needs self-decompression.
178. Code transforms that help a packer (absolute call targets, reordering) matter only with 173-176. (demo-crinkler-secrets) none here [inf].
179. "Self-compiling" distribution: ship compressed source. (demo-in4k-linux-static) none [inf].

## N. Process and measurement

180. Disassemble and check which encodings were chosen. (arm-golf-se; riscv-sizecoding-wiki) all
181. A size target in the build and a report after each link. (arm-codesize-aykevl; milliforth `sizecheck`) all
182. Work above the limit first, squeeze afterwards; try several variants of one routine. (demo-sizecoding-4k; arm-codesize-aykevl) all
183. Write in assembly on every target; compiler size tuning gains only percents (LLVM about 1%). (thumb-llvm-slides; eval) all

## O. From the books

184. Simplicity comes first: a simpler view of the problem shrinks both code and data. (bentley-pearls p99-101) all
185. Look for the simpler problem behind the given one: Brooks replaced a tax table of thousands of words with a calculation and a few dozen words. (bentley-pearls p99-100) all
186. Techniques for code space: define a function for each common pattern, write an interpreter for a regular sequence of calls, translate the key parts into machine language. (bentley-pearls p106-107) all
187. Recompute instead of storing; keep only what cannot be derived from a neighbour. (bentley-pearls p102-103) all
188. Measure where the bytes go by merging the linker's output with the source, as McIlroy did. (bentley-pearls p108) all
189. Packing fields can cost more code than the data it saves: unpacking Feldman's four-bit fields made a program several thousand bytes smaller. Measure before packing names or tags. (bentley-pearls p109) all
190. Choose a data representation that makes the program simple, and use data arrays to avoid repetitive control sequences. (kp p135) all
191. Tight code is hard to change; decide which of size and adaptability is the goal. (weinberg ch. 2) all

## Techniques by machine

`y`: applies, by the entry's source; `i`: applies by inference; `weak`: applies
poorly; blank: not listed for that machine.  Read the entry for the conditions.

| no. | x16 | x64 | P11 | C128 | RV | T2 | A64 |
|---|---|---|---|---|---|---|---|
| 1 | y | y | y | y | y | y | y |
| 2 | y | y | y | y | y | y | y |
| 3 | y | y | y | y | y | y | y |
| 4 | y | y | y | y | y | y | y |
| 5 | y | y | y | y | y | y | y |
| 6 | y | y | y | y | y | y | y |
| 7 | y |  |  |  |  |  |  |
| 8 | y |  |  |  |  |  |  |
| 9 | y | y | y | y | y | y | y |
| 10 | y | y | y | y | y | y | y |
| 11 | y | y | weak | y | y | y | y |
| 12 | y | y | y | y | y | y | y |
| 13 | y | i | i | i | i | i | i |
| 14 |  |  |  | y |  |  |  |
| 15 | y | y | y | y | y | y | y |
| 16 | y | y | y | y | y | y | y |
| 17 | y | y | y | y | y | y | y |
| 18 | y | y | y | y | y | y | y |
| 19 | y |  |  |  |  |  |  |
| 20 | y | i | i | i | i | i | i |
| 21 | y | y | y | y | y | y | y |
| 22 | y | y | y | y | y | y | y |
| 23 |  | y |  |  | y | y | y |
| 24 | y | y | y | y | y | y | y |
| 25 |  |  |  |  |  |  |  |
| 26 | y | y | y | y | y | y | y |
| 27 |  |  |  |  | y |  |  |
| 28 | y | y | y | y | y | y | y |
| 29 | y | y | y | y | y | y | y |
| 30 | y |  |  |  |  |  |  |
| 31 | y | y | y | y | y | y | y |
| 32 | y | y | y | y | y | y | y |
| 33 | y |  |  |  |  |  |  |
| 34 |  |  |  | y |  |  |  |
| 35 | y | y | y | y | y | y | y |
| 36 | y | y | y | y | y | y | y |
| 37 | y | y | y | y | y | y | y |
| 38 | y | y | y | weak | y | y | y |
| 39 | y | y |  |  |  |  |  |
| 40 | y |  |  |  |  |  |  |
| 41 |  |  |  |  |  | y |  |
| 42 |  |  |  | y |  |  |  |
| 43 | y | y | y | y | y | y | y |
| 44 | y | y | y | y | y | y | y |
| 45 | y | y | y | y | y | y | y |
| 46 | y | y | y | y | y | y | y |
| 47 | y | y | y | y | y | y | y |
| 48 | y | y | y | y |  |  | - |
| 49 | y | y |  |  |  |  |  |
| 50 | y | y |  |  |  |  |  |
| 51 | y | y | y | y | y | y | y |
| 52 | y | y | y | y | - | y | y |
| 53 | y | y | y | y | y | y | y |
| 54 |  |  |  | i |  | y | y |
| 55 | y | y | y | y | y | y | y |
| 56 | y | y | y | y | y | y | y |
| 57 |  |  |  | y |  |  |  |
| 58 | y |  |  |  |  |  |  |
| 59 | y | y | y | y | y | y | y |
| 60 | y | y | y | y | y | y | y |
| 61 |  |  |  |  |  |  |  |
| 62 |  |  | y |  |  |  |  |
| 63 | i | i | y | i | i | i | i |
| 64 | y | y |  |  |  |  |  |
| 65 | y | y |  |  |  |  |  |
| 66 | y | y |  |  |  |  |  |
| 67 | y | y |  |  |  |  |  |
| 68 | y | y |  |  |  |  |  |
| 69 | y | y |  |  |  |  |  |
| 70 | y | y |  |  |  |  |  |
| 71 | y | y |  |  |  |  |  |
| 72 | y | y |  |  |  |  |  |
| 73 | y | y |  |  |  |  |  |
| 74 | y |  |  |  |  |  |  |
| 75 | y |  |  |  |  |  |  |
| 76 | y | y |  |  |  |  |  |
| 77 |  | y |  |  |  |  |  |
| 78 |  | y |  |  |  |  |  |
| 79 | y | y |  |  |  |  |  |
| 80 |  | y |  |  |  |  |  |
| 81 |  | y |  |  |  |  |  |
| 82 |  | y |  |  |  |  |  |
| 83 | y | y |  |  |  |  |  |
| 84 | y | y |  |  |  |  |  |
| 85 | y |  |  |  |  |  |  |
| 86 | y | y | y | y | y | y | y |
| 87 |  | y |  |  |  |  |  |
| 88 | y | y | y | y | y | y | y |
| 89 |  |  | y |  |  |  |  |
| 90 |  |  | y |  |  |  |  |
| 91 |  |  | y |  |  |  |  |
| 92 |  |  | y |  |  |  |  |
| 93 |  |  | y |  |  |  |  |
| 94 |  |  | y |  |  |  |  |
| 95 |  |  | y |  |  |  |  |
| 96 |  |  | y |  |  |  |  |
| 97 |  |  | y |  |  |  |  |
| 98 |  |  | y |  |  |  |  |
| 99 |  |  |  | y |  |  |  |
| 100 |  |  |  | y |  |  |  |
| 101 |  |  |  | y |  |  |  |
| 102 |  |  |  | y |  |  |  |
| 103 |  |  |  | y |  |  |  |
| 104 |  |  |  | y |  |  |  |
| 105 |  |  |  | y |  |  |  |
| 106 |  |  |  | y |  |  |  |
| 107 |  |  |  | y |  |  |  |
| 108 |  |  |  | y |  |  |  |
| 109 |  |  |  | y |  |  |  |
| 110 |  |  |  | y |  |  |  |
| 111 |  |  |  | y |  |  |  |
| 112 |  |  |  |  | y |  |  |
| 113 |  |  |  |  | y |  |  |
| 114 |  |  |  |  | y |  |  |
| 115 |  |  |  |  | y |  |  |
| 116 |  |  |  |  | y |  |  |
| 117 |  |  |  |  | y |  |  |
| 118 |  |  |  |  | i |  |  |
| 119 |  |  |  |  |  | y |  |
| 120 |  |  |  |  |  | y |  |
| 121 |  |  |  |  |  | y |  |
| 122 |  |  |  |  |  | y |  |
| 123 |  |  |  |  |  | y |  |
| 124 |  |  |  |  |  | y |  |
| 125 |  |  |  |  |  | y |  |
| 126 |  |  |  |  |  | y |  |
| 127 |  |  |  |  |  | y |  |
| 128 |  |  |  |  |  | y | i |
| 129 |  |  |  |  | y | y | y |
| 130 |  |  |  |  |  |  | y |
| 131 |  |  |  |  |  |  | i |
| 132 | y | y | y | y | y | y | y |
| 133 | i | i | i | i | i | i | i |
| 134 | y | y | y | y | y | y | y |
| 135 | y |  |  |  |  |  |  |
| 136 | y | y | y | y | y | y | y |
| 137 | y | y | y | y | y | y | y |
| 138 | y | y | i | i | i | i | i |
| 139 | y | y | y | y | y | y | y |
| 140 | y | y | y | y | y | y | y |
| 141 |  |  |  |  |  |  |  |
| 142 |  |  |  |  |  |  |  |
| 143 | y | y | y | y | y | y | y |
| 144 |  |  |  |  |  |  | y |
| 145 |  |  |  | i |  |  |  |
| 146 | y |  |  |  |  |  |  |
| 147 |  |  | y |  |  |  |  |
| 148 |  | y |  |  |  |  |  |
| 149 | y | y |  |  |  |  |  |
| 150 |  | y |  |  | y |  | y |
| 151 |  | y |  |  | y | y | y |
| 152 |  | y |  |  |  |  |  |
| 153 | y | y | y | y | y | y | y |
| 154 |  | y |  |  |  |  |  |
| 155 | y | y | y | y | y | y | y |
| 156 | i | i | i | weak | i | i | i |
| 157 | i | i | i | i | i | i | i |
| 158 | i | i | i | i | i | i | i |
| 159 | i | i | i | i | i | i | i |
| 160 | y | y | y | y | y | y | y |
| 161 |  |  |  | i |  |  |  |
| 162 |  |  |  | i |  |  |  |
| 163 |  |  |  | i |  |  |  |
| 164 |  |  |  |  |  |  |  |
| 165 | y | y | y | y | y | y | y |
| 166 |  |  |  |  |  |  |  |
| 167 |  |  |  |  |  |  |  |
| 168 |  |  |  |  |  |  |  |
| 169 |  |  |  |  |  |  |  |
| 170 | y | y |  |  |  |  |  |
| 171 |  |  |  |  |  |  |  |
| 172 | y | y |  |  |  |  |  |
| 173 | y | y |  |  |  |  |  |
| 174 |  |  |  | i |  |  |  |
| 175 |  |  |  | y |  |  |  |
| 176 |  | y |  |  |  |  |  |
| 177 | y |  |  |  |  |  |  |
| 178 |  |  |  |  |  |  |  |
| 179 |  |  |  |  |  |  |  |
| 180 | y | y | y | y | y | y | y |
| 181 | y | y | y | y | y | y | y |
| 182 | y | y | y | y | y | y | y |
| 183 | y | y | y | y | y | y | y |
| 184 | y | y | y | y | y | y | y |
| 185 | y | y | y | y | y | y | y |
| 186 | y | y | y | y | y | y | y |
| 187 | y | y | y | y | y | y | y |
| 188 | y | y | y | y | y | y | y |
| 189 | y | y | y | y | y | y | y |
| 190 | y | y | y | y | y | y | y |
| 191 | y | y | y | y | y | y | y |

## Gaps that remain

- AArch64: no dedicated size-coding source found; 131 is from knowledge.
- C128: nothing specific on C128 KERNAL/BASIC ROM entry points useful for size;
  atariage threads refused curl (403).  The scanned MMU chapter was OCR'd and
  searched for the registers, not read through.
- PDP-11: no demoscene size-trick article; the sizecoding.org PDP-11 page has
  no tricks.
- riscv64 and Thumb demoscene write-ups: the sizecoding.org pages are
  introductions only.
- Not reached: main.lv AArch64 article (expired certificate),
  gaul.org PDF (403), memfault blog (403), marklarson x86 page (no
  connection), masm32 forum (no connection).
- Long references were searched or read in part, not end to end: Agner Fog
  (ch. 10 only), PDP-11/40 handbook (ch. 5), Zc specification, Waterman
  thesis, Crinkler manual, bithacks, Linux/Spectrum/Memories wiki pages,
  programmer209, fiveforths.asm (derzforth), jonesforth.
- Not followed: video talks (Řrřola, Lovebyte seminars), Hugi size-coding
  archive, Hacker's Delight (book, not fetched).
- No lending copy of Brooks, *The Mythical Man-Month*, was found.
- Plauger, *Programming on Purpose*: the essays on finite-state machines and
  input turned up nothing about size in a keyword search; volume II was not
  read past its contents.

## Sources

- abrash-notes: Michael Abrash, *Zen of Assembly Language* and *Graphics Programming Black Book* (github.com/jagregory/abrash-zen-of-asm and abrash-black-book)
- bentley-pearls: Jon Bentley, *Programming Pearls*, 2nd ed. (2000), column 10, "Squeezing Space"
- kp: Kernighan and Plauger, *The Elements of Programming Style* (1974)
- weinberg: Gerald M. Weinberg, *The Psychology of Computer Programming*, silver anniversary ed. (1998)
- x86-sizecoding-general: http://www.sizecoding.org/wiki/General_Coding_Tricks
- 6502-nesdev-optim: https://www.nesdev.org/wiki/6502_assembly_optimisations
- 6502-nurpax-dirty: https://nurpax.github.io/posts/2019-08-18-dirty-tricks-6502-programmers-use.html
- arm-codesize-aykevl: https://aykevl.nl/2018/04/codesize
- riscv-compressed: https://blog.jyotiprakash.org/riscv-compressed-instructions
- forth-moving1: https://www.bradrodriguez.com/papers/moving1.htm
- lisp-ulisp-impl: http://www.ulisp.com/show?1AWG
- 6502-sweet16-porter: https://en.wikipedia.org/wiki/SWEET16
- story-of-mel: http://www.catb.org/jargon/html/story-of-mel.html
- sectorforth: https://raw.githubusercontent.com/cesarblum/sectorforth/master/README.md
- milliforth: https://raw.githubusercontent.com/fuzzballcat/milliForth/master/README.md
- tiny-elf: https://www.muppetlabs.com/~breadbox/software/tiny/teensy.html
- hakmem: https://www.inwap.com/pdp10/hbaker/hakmem/hacks.html
- tiny-basic: https://en.wikipedia.org/wiki/Tiny_BASIC
- pdp11-vcfed-codegen: https://forum.vcfed.org/index.php?threads%2Fcode-generation-tricks-for-the-pdp-11-and-where-to-find-them.1259393%2F
- pdp11-gunkies-boot: https://gunkies.org/wiki/PDP-11_Bootstrap_Loader
- pdp11-figforth: https://www.forth.org/fig-forth/fig-forth_PDP-11.pdf
- pdp11-absloader: https://www.learningpdp11.com/post/loading-a-program-from-tape-part-4-the-absolute-loader
- pdp11-insset: https://mdfs.net/Docs/Comp/PDP11/InsSet.htm
- tiny-sectorc: https://xorvoid.com/sectorc.html
- tiny-pittman-tbek: http://www.ittybittycomputers.com/IttyBitty/TinyBasic/TBEK.txt
- tiny-sectorlisp2: https://justine.lol/sectorlisp2/
- pdp11-40-handbook: https://pdos.csail.mit.edu/6.828/2005/readings/pdp11-40.pdf
- pdp11-joev-calling: https://joev.org/2020-09-29-subroutines-and-calling-conventions.html
- pdp11-toronto-subr: https://www.teach.cs.toronto.edu/~ajr/258/notes/pdp11subr.html
- x86-jart-sizetricks: https://jart.dev/sizetricks/
- x86-devto-bartosz: https://dev.to/bartosz/assembly-code-size-optimization-tricks-2abd
- x86-so-size: https://api.stackexchange.com/2.3/questions/2031534/answers?site=stackoverflow&filter=withbody&pagesize=50
- x86-golf-se: https://api.stackexchange.com/2.3/questions/132981/answers?site=codegolf&filter=withbody&pagesize=100&sort=votes
- arm-golf-se: https://api.stackexchange.com/2.3/questions/230825/answers?site=codegolf&filter=withbody&pagesize=100
- x86-sizecoding-start: http://www.sizecoding.org/wiki/Getting_Started
- x86-pablotron-tiny: https://pablotron.org/2022/01/01/tiny-binaries-assembly-optimization/
- x86-agner-asm: https://www.agner.org/optimize/optimizing_assembly.pdf
- elf-nathanotterness: https://nathanotterness.com/2021/10/tiny_elf_modernized.html
- elf-tchajed: https://raw.githubusercontent.com/tchajed/minimal-elf/master/README.md
- elf-pablotron: https://pablotron.org/2021/12/31/tiny-binaries/
- elf-tmpout: https://tmpout.sh/3/22.html
- 6502-ctalkobt-guide: https://raw.githubusercontent.com/CTalkobt/opt6502/main/doc/6502_optimizations_guide.md
- 6502-dwheeler: https://dwheeler.com/6502/
- 6502-codebase-sizecoding: https://codebase.c64.org/doku.php?id=base:sizecoding
- 6502-milliforth: https://raw.githubusercontent.com/agsb/milliForth-6502/main/README.md
- 6502-vtl02: https://6502.org/source/interpreters/vtl02.htm
- c128-c64wiki-memory: https://www.c64-wiki.com/wiki/Commodore_128/Memory_Model
- c128-bruchon-mmu: http://jodybruchon.com/c128prg_mmu_programming.pdf
- c128-intoinside: https://intoinside.github.io/2023/12/26/memcopy-with-relocation/
- riscv-waterman-ms: https://people.eecs.berkeley.edu/~krste/papers/waterman-ms.pdf
- riscv-maskray-relax: https://maskray.me/blog/2021-03-14-the-dark-side-of-riscv-linker-relaxation
- thumb-m0-tips: https://developer.arm.com/community/arm-community-blogs/b/architectures-and-processors-blog/posts/arm-cortex-m0-assembly-programming-tips-and-tricks
- thumb-chen-calls: https://devblogs.microsoft.com/oldnewthing/20210615-00/?p=105311
- thumb-systemonchips: https://www.systemonchips.com/efficient-code-generation-with-gnu-arm-for-cortex-m0-m1/
- thumb-armforthlite: https://raw.githubusercontent.com/grz0zrg/ARM-ForthLite/master/README.md
- aarch64-videolan-tips: https://www.videolan.org/videolan/events/vdd26/slides/13-AArch64_Assembly_Tips_and_Tricks.pdf
- aarch64-rrampage-gist: https://gist.githubusercontent.com/rrampage/c666e4bbd3a94d53847808bdd28d140c/raw
- tiny-tinylisp: https://raw.githubusercontent.com/Robert-van-Engelen/tinylisp/main/README.md
- tiny-muforth-threaded: https://muforth.dev/threaded-code/
- tiny-miniforth-blog: https://niedzejkob.p4.team/bootstrap/miniforth/
- tiny-miniforth-asm: https://raw.githubusercontent.com/meithecatte/miniforth/master/boot.s
- tiny-sectorlisp-friendly: https://justine.lol/sectorlisp/
- riscv-fiveforths-explain: https://raw.githubusercontent.com/aw/fiveforths/master/docs/EXPLAIN.md
- 6502-sizecoding-c64: http://www.sizecoding.org/wiki/Commodore_64
- 6502-forum-tricks: https://6502.org/forum/viewtopic.php?p=27568
- aarch64-tinyhello: https://raw.githubusercontent.com/eirv/TinyHelloWorld/master/README.md
- riscv-tinyhello-asm: https://raw.githubusercontent.com/eirv/TinyHelloWorld/master/tiny_hello_riscv64.s
- pdp11-subprog-memo: https://ftpmirror.your.org/pub/misc/bitsavers/pdf/dec/pdp11/dec_pdp11_memos/PDP-11_Subprogram_Calling_Conventions_197011.pdf
- demo-sizecoding-4k: http://www.sizecoding.org/wiki/4K_Intro
- demo-pouet-3112: https://www.pouet.net/topic.php?which=3112
- demo-pouet-8791: https://m.pouet.net/topic.php?which=8791&page=4
- demo-crinkler-secrets: https://xoofx.github.io/blog/2010/12/28/crinkler-secrets-4k-intro-executable.html
- demo-crinkler-manual: https://raw.githubusercontent.com/runestubbe/Crinkler/master/doc/manual.txt
- demo-in4k-crinkler: https://in4k.github.io/wiki/crinkler
- demo-in4k-linux-static: https://in4k.github.io/wiki/linux-static
- demo-linux4k-twiren: https://twiren.kapsi.fi/linux4k.html
- demo-speccy-sizecoding: https://raw.githubusercontent.com/alfishe/speccy-bootcamp/main/07_demoscene/size_coding.md
- demo-exomizer-doc: https://raw.githubusercontent.com/bitshifters/exomizer/master/exomizer/exomizer115.txt
- math-hoehrmann-utf8: http://bjoern.hoehrmann.de/utf-8/decoder/dfa/
- math-orlp-utf8dfa: https://orlp.net/blog/utf8-dfa/
- math-pervognsen-shiftdfa: https://gist.githubusercontent.com/pervognsen/218ea17743e1442e59bb60d29b1aa725/raw
- math-bithacks: https://graphics.stanford.edu/~seander/bithacks.html
- math-nanochess-8bit: https://nanochess.org/article_8_bit_optimization.html
- math-so-div10: https://api.stackexchange.com/2.3/questions/5558492/answers?site=stackoverflow&filter=withbody&pagesize=20&sort=votes
- math-6502-mult: https://www.lysator.liu.se/~nisse/misc/6502-mul.html
- riscv-codasip: https://codasip.com/2024/09/16/3-steps-to-shrinking-your-code-size-your-costs-and-your-power-consumption/
- riscv-zc-spec: https://docs.riscv.org/reference/isa/v20240411/unpriv/zc.html
- thumb-llvm-slides: https://llvm.org/devmtg/2017-03/assets/slides/arm_code_size_optimisations.pdf
- 6502-sizecoding-6502: http://www.sizecoding.org/wiki/6502
- riscv-sizecoding-wiki: http://www.sizecoding.org/wiki/RISC-V
- 6502-codebase64-base: https://codebase64.net/doku.php?id=base:6502_6510_maths

## UTF-8 validation on amd64

Measured as code plus tables, hand-written, all passing the same correctness
tests (every string of up to 3 bytes, the boundary cases, random strings).

| Validator | Code | Table | Needs |
|---|---|---|---|
| scalar, NUL-terminated string | 39 | 18 | nothing |
| scalar, pointer and length | 54 | 18 | nothing |
| Hoehrmann's DFA | 35 | 400 | nothing |
| Keiser and Lemire's lookup | 244 to 260 | 48 | SSSE3 |

The vector method is several times faster on long input but at least four
times larger.  For a Lisp that reads lines from a console the 57-byte scalar
loop is the choice.  Switching SSE on in the boot sector costs no bytes: it is
a different constant written to CR4.

Sources: J. Keiser and D. Lemire, "Validating UTF-8 in less than one
instruction per byte", https://arxiv.org/abs/2010.03090 ; B. Hoehrmann,
https://bjoern.hoehrmann.de/utf-8/decoder/dfa/ .

## What pagelisp's squeezes saved, on amd64

Third squeeze, 4078 to 3828 bytes.

- Compare boxed values with the register that holds `nil` (`cmp %ebp,%eax`,
  2 bytes) instead of with an address (5), once every symbol is above `nil`;
  with it, a slot for the table's end and `and` to clear memory.
- One body for `set`/`setq`, `and`/`or`, the five comparisons (the builtin's
  own name says which), `atom?`/`not`, the two paths of `catch`, and the
  loops of `print` and `string`.
- A long jump to a `ret` or to "return nil" retargeted to the nearest copy.
- A built-in table entry without its NUL: the next entry's first byte, the
  high byte of a handler offset taken from the start of the code, is below
  0x20.
- Small ones: `xchg` with %eax where the source is dead; `push`/`pop` of a
  frame pointer across a call instead of loading it again; a helper with one
  caller written in line; `cmp $8,%dh` for "at least 0x800"; `shr`/`jc` to
  test a low bit.
- A table that needs alignment put first in the section, so that no padding
  precedes it (padding elsewhere had been hiding the last savings).
- Boot code, 291 to 266: the GDT's pointer in the unused first descriptor,
  one far jump into the high alias, page entries stored from registers.

Tried and dropped, as they saved nothing once their helpers were counted:
a loop for the `\u` encoder, and one pop-and-print loop for string escapes.
