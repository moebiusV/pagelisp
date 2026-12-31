# pagelisp design decisions

Decisions about pagelisp itself, beyond the brief in README.md.

## Proper tail calls

pagelisp has proper tail calls: any call in tail position does not grow the stack,
whether it is to the same function, to another one or to one passed in as a
value.  This is more than tail recursion (a
function calling itself).  Details tbd.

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

After the four steps in README.md comes real keyboard support: keycodes or
scancodes rather than a terminal's characters, so that the interpreter
responds to keys as they are pressed.  Details tbd.
