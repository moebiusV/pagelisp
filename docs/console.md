# Consoles and keyboards on the pagelisp targets

Research notes, 2026-12-31.  The question, for each machine: how does the console
work, how far can a program show text by writing ASCII bytes to memory, and can
it see keys go down and up?

Decided: in the Linux ELF build, standard input and output **are** the serial
port; the interpreter sees a byte stream.  Real keyboards (keycodes or
scancodes) and screen access on Linux are later work, step five in
`docs/design.md`; what is said about them below is preparation for that step.

Names in [brackets] are listed with their addresses under Sources at the end;
those beginning `tests/` are emulator tests that are not kept in this
repository.
Byte counts for code are **estimates** (marked "est."); nothing was assembled to
measure them.  "Not confirmed" marks a statement no source here establishes.

## Summary

"Poke" means: store a character byte at a memory address and it appears.

| Platform | Display | Poke ASCII? | Keyboard | Key down/up with codes? |
|---|---|---|---|---|
| x86 16-bit PC, BIOS | text buffer at B800:0000 | **yes** (code page 437) | INT 16h; or port 60h | port 60h: yes (PS/2, or firmware emulation). INT 16h: presses only |
| x86_64, legacy BIOS | same buffer at physical 0xB8000 | **yes** | own port 60h code (no INT 16h in long mode) | port 60h: PS/2 yes; USB only if the firmware emulates port 60h |
| x86_64, UEFI only | ConOut calls; GOP framebuffer | **no** (framebuffer needs a font) | ConIn calls | **no**: presses only; ConIn ends at ExitBootServices |
| PDP-11 | serial terminal (DL11) | **no** (no text memory) | DL11 receiver | **no**: characters only |
| C128, 40 columns | screen RAM at $0400 | **yes, screen codes**, not ASCII | KERNAL queue, or CIA matrix scan | **yes** (scan the matrix) |
| C128, 80 columns | VDC's own RAM, via $D600/$D601 | **no** (register-indirect), screen codes | same | **yes** |
| riscv64 virt | serial (NS16550 at 0x10000000); optional framebuffer | **no** | serial; virtio or USB keyboard with own driver | serial: no.  virtio/USB driver: yes |
| armv7, aarch64 virt | serial (PL011 at 0x09000000); optional framebuffer | **no** | same as riscv64 | same as riscv64 |
| Linux, first build | stdin/stdout as the serial port | **no** | byte stream | no |
| Linux VT (step five) | /dev/vcsa*; /dev/fb0; DRM | vcsa: **write() of glyph bytes**, root | tty; VT raw modes; evdev | **yes** (K_MEDIUMRAW or evdev) |
| Linux terminal emulator, ssh (step five) | ANSI escapes on a tty | **no** | stdin in raw mode | only with the kitty keyboard protocol |

Two results bear on decisions already made in `docs/design.md`:

1. **Serial first is portable.**  Every target has a serial path, though on the
   C128 it is the awkward one.
2. **"USB keyboards through the firmware's emulation" holds only in places.**
   It works on a PC with a legacy BIOS in real mode (tested here on QEMU).  A
   UEFI-only PC offers a USB keyboard through ConIn, not through port 60h
   (port 60h emulation there is not confirmed either way), and ConIn is gone
   after ExitBootServices.  The RISC-V SBI console is a byte stream with no
   keyboard in its definition.  See each section.

## Font cost, for every framebuffer target

A framebuffer shows pixels, so the program must supply glyphs or borrow them.
Sizes follow from width x height x glyph count, one bit per pixel:

| Font | Bytes | Share of 4096 |
|---|---|---|
| 8x16, 256 glyphs | 4096 | all of it |
| 8x8, 256 glyphs (Linux `font_8x8.c`, `FONTDATAMAX 2048` [linux-font8x8]) | 2048 | 50% |
| 8x8, 95 printable ASCII glyphs | 760 | 19% |
| 5 bytes per glyph (5x7 style), 95 glyphs | 475 | 12% |

Plus, est. 60-150 bytes to blit a glyph and as much again for newline and
scrolling.  A framebuffer console is therefore 600-1000 bytes (est.) with a
small font: it cannot sit inside the budget comfortably, while a serial console
costs a few tens of bytes.

### Scalable vector fonts and boot-time glyph cache (KERNAL)

On framebuffer targets, the font and rasterizer live outside the 1-2 page
interpreter budget in a separate KERNAL layer (mirroring the C64's split
between BASIC V2, KERNAL, and the 4 KB Character Generator ROM).  Minimal SVG
paths are a poor fit here: ASCII number parsing, Bézier subdivision, and
scanline polygon fill cost est. 2-6 KB of code plus 3-8 KB of path text, and
unhinted outlines soften at console sizes.  Four smaller alternatives:

| Format | 95 ASCII glyphs (data, est.) | Rasterizer (x86-64, est.) | Scaling | Visual style |
|---|---:|---:|---|---|
| Integer-scaled bitmap (`8x8` + procedural CP437 box/block) | 760 B (+ ~150 B code) | ~80 B | Integer `Sx x Sy` | Exact DOS / C64 |
| 1-byte/vertex stroke (1b pen-up, 3b X, 4b Y on `8x16`) | ~650-950 B | ~150-220 B | Continuous | Plotter / vector CRT |
| 2-byte nibble-packed Rect + Stroke hybrid (`8x16`) | ~700-1,000 B | ~150-200 B | Continuous | Filled DOS/VGA stems |
| Binary quad-Bézier outline (stripped `M L Q Z`) | ~1.5-3 KB | ~600-1,200 B | Continuous | Smooth outline |

Both the 2-byte Rect + Stroke hybrid and the 1-byte/vertex stroke format fit
with their rasterizer well inside **one 4,096-byte page** (matching the C64
Character ROM).

**Cache once, blit with RGBA.**  At boot (or mode change), the KERNAL queries
`(width, height, pitch, pixel_format)` from VBE or UEFI GOP, and physical DPI
from EDID (`INT 10h AX=4F15h` or `EFI_EDID_ACTIVE_PROTOCOL`) when present —
otherwise deriving cell dimensions from resolution (`cell_h = height / 25`,
`cell_w = cell_h / 2`).  The rasterizer scales every glyph once into a flat RAM
coverage array (1-bit or 8-bit alpha coverage from 2x2/4x4 supersampling).
Runtime character "poking" then takes `(col, row, ch, fg, bg, alpha)`:

- When `bg.a == 255`, blend `fg` over `bg` by `(cov * fg.a) >> 8` using
  integer SWAR multiplies and write directly to the framebuffer (no VRAM
  reads).
- When `bg.a < 255`, blend into a RAM shadow framebuffer and copy only the
  dirty cell rectangle to MMIO VRAM, avoiding slow PCIe VRAM read-modify-write
  stalls.

## x86 16-bit PC (BIOS)

**Display.**  In colour text mode the screen is memory at segment B800h: two
bytes per cell, character then attribute, 80 cells per row (tested: writing
0x1F41 to B800:0000 put `A` with attribute 1Fh there [tests/qemu_x86.py]).  The
character byte indexes the video font; the BIOS's font is code page 437, so
printable ASCII maps to itself.  Non-ASCII is limited to the 256 loaded glyphs;
there is no UTF-8.  A program may replace the font [seabios-vgabios,
seabios-stdvga].  The hardware cursor is moved through the CRT controller
registers, or by INT 10h.  Est. 40-70 bytes for putchar with newline and
scroll; `INT 10h AH=0Eh` teletype output is shorter still (est. under 10 bytes)
[seabios-vgabios].

**Keyboard through the BIOS.**  `INT 16h AH=00h` waits and returns AH = scan
code, AL = ASCII; AH=01h polls [seabios-kbd].  Tested: `a` gives AX=1E61h.
Presses only.  The BIOS data area holds the buffer (head 40:1Ah, tail 40:1Ch,
data 40:1Eh) and shift flags at 40:17h [seabios-bda].

**Keyboard through the hardware.**  The 8042 controller: status at port 64h
(bit 0 set when a byte waits), data at port 60h.  Make codes report presses;
the same code with bit 7 set reports release; E0h/E1h prefix the extended keys
[seabios-kbd, `__process_key`].  Tested with interrupts off: pressing and
releasing `a` delivered two bytes, the last 9Eh.  Est. 20-40 bytes to poll, plus
the size of any scancode-to-ASCII table (about 100 bytes, est.).  With
interrupts on, the BIOS's IRQ 1 handler takes the bytes, so a program must hook
INT 9, use `INT 15h AH=4Fh` interception where the BIOS has it
[seabios-kbd, `process_key`], or mask the IRQ.

**USB keyboards.**  The BIOS drives the keyboard in HID boot protocol and feeds
its own PS/2 scancode handler [seabios-usb-hid, `handle_key`, which also reports
releases].  Tested on QEMU with `-usb -device usb-kbd`: INT 16h returned
AX=1E61h, but **port 60h saw nothing**.  SeaBIOS emulates at the INT 16h level,
not the port level.  Many real BIOSes also trap ports 60h/64h using System
Management Mode ("USB legacy support"); Linux has to take USB controllers away
from the BIOS and turn its SMIs off [linux-pci-quirks].  How many boards
emulate the ports, and how faithfully, is not confirmed.

**Serial.**  `INT 14h` [seabios-serial], or the 16550 directly: the base
address is in the BIOS data area at 40:00h (COM1 is usually 3F8h), line status
at base+5, bit 0 data ready, bit 5 transmit holding register empty
[linux-serial_reg].  Est. 25-40 bytes.  A machine need not have a COM port at
all.  SeaBIOS can also mirror the screen to serial (`sercon`) [seabios-sercon].

**Testing.**  QEMU tests all of it: text buffer (monitor `xp /hx 0xb8000`),
keys (monitor `sendkey`), PS/2 and USB.

## x86_64 PC, legacy BIOS

The video hardware is as above; 0xB8000 is a physical address, reachable once
paging maps it.  The BIOS calls (INT 10h, 14h, 16h) are real-mode code and are
not callable from long mode without switching back.  So after entering long mode:

- output: poke 0xB8000, or drive the UART;
- input: the UART, or port 60h/64h polling.  A USB keyboard then works **only**
  if the firmware's port emulation exists on that board (see above; QEMU's
  SeaBIOS has none);
- the alternative for USB without port emulation is to read the keyboard with
  INT 16h before leaving real mode, or to return to real mode to call it
  (est. 50-100 bytes for the round trip), or to write a USB driver (not counted
  against the 4096 bytes, but large).

The mode switch itself is outside this note.  QEMU tests everything here.

## x86_64 PC, UEFI only

There is no BIOS, no INT services, and no promise of a VGA text mode.

**Output.**  Before `ExitBootServices`: `ConOut->OutputString` takes a
NUL-terminated UCS-2 string; `SetCursorPosition`, colours and the box-drawing
characters are provided [edk2-SimpleTextOut].  Which other non-ASCII
characters render depends on the firmware's font.  ASCII must be widened to 16
bits per character.  Est. 20-40 bytes per call site with the calling
convention's shadow space.

**Input.**  `ConIn->ReadKeyStroke` returns a 16-bit ScanCode (UEFI's own small
set: arrows, function keys, Esc) and a UnicodeChar; `WaitForKey` is an event
[edk2-SimpleTextIn].  These are **not** hardware scancodes and there are no
release events.  `SimpleTextInputEx` adds shift and toggle state
[edk2-SimpleTextInEx], still per keystroke.  USB keyboards work through this
because the firmware has the driver [edk2-UsbKbDxe-EfiKey.c].

**After ExitBootServices** the reference firmware sets `ConIn`, `ConOut` and
`BootServices` in the system table to NULL [edk2-DxeMain, lines 844-848].  What
remains:

- the GOP framebuffer: base address, pixels per scan line and pixel format,
  noted beforehand [edk2-GraphicsOutput]; Linux's `efifb` draws on exactly this
  [linux-efifb].  `PixelBltOnly` modes have no linear framebuffer.  Text needs
  a font (see above);
- a serial port, if the machine has one;
- no keyboard service.  Port 60h emulation on such a machine is not confirmed.

So a UEFI build that wants firmware keyboard and screen must stay a UEFI
application and never call ExitBootServices.  It is already in long mode, so
this costs little, but it is "bare metal under firmware services".

The firmware's console may itself be redirected to serial as ANSI/VT-UTF8
[edk2-TerminalDxe].

**Testing.**  QEMU with OVMF firmware; `-serial stdio`, `-device usb-kbd`.  Not
exercised here.

## PDP-11

**Display.**  None in memory.  The console is a terminal on a DL11 serial line
with four registers: receiver status 177560, receiver data 177562, transmitter
status 177564, transmitter data 177566; bit 7 of a status register means ready
[pdp11-simh-doc, pdp11-simh-io: `IOBA_TTI`, `IOBA_TTO`].  (DEC did make display
hardware, such as the VT11 vector processor SIMH also emulates, but it is not
a text buffer and not a standard console [pdp11-simh-dz].)  What characters
show depends on the terminal; assume 7-bit ASCII.

Output is `TSTB @#177564 / BPL .-4 / MOVB R0,@#177566`, 10 bytes; input the
same with 177560 and 177562.  These are counted from the instruction format,
and the sequence was run on SIMH, which echoed the typed character
[tests/pdp11_dl11.py].

**Keyboard.**  The line carries characters.  There are no scancodes or release
events, so "step five" (real keycodes) has nothing to attach to here.

**Testing.**  SIMH (`pdp11`), tested.  A real DL11 console needs no
initialisation for this; line speed is set in hardware (not confirmed for every
model).

## Commodore 128 (8502 mode)

The machine has two video chips with separate outputs.  The KERNAL's screen
editor serves whichever is active; location $D7 is 0 for 40 columns
[C128ram].

**40 columns (VIC-II).**  Screen memory is $0400-$07E7, one byte per cell
[C128_Mapping]; colour RAM is at $D800 [C128io].  The bytes are **screen
codes**, not ASCII or PETSCII.  In the default upper-case/graphics set, space,
digits and punctuation ($20-$3F) equal ASCII, and `@A-Z[` ($40-$5F) become
$00-$1F.  In the lower-case set a-z are $01-$1A and A-Z $41-$5A.  cc65's
`cputc` shows the conversion [cc65-cputc.s].  Est. 10-15 bytes to convert ASCII,
40-60 more for a cursor, newline and scroll.  No UTF-8; non-ASCII means
redefining characters in RAM.

**80 columns (VDC 8563).**  The VDC has its own RAM, not in the 8502's address
space.  To reach it: write a register number to $D600, wait for bit 7 of $D600,
then read or write $D601.  Registers 18/19 hold the VDC RAM address and
register 31 transfers a byte, advancing the address [C128_Mapping: WRITE80,
READ80; C128io].  Character codes are at VDC $0000, attributes at $0800
(colour, flash, underline, reverse, and bit 7 choosing the character set)
[C128_Mapping].  The chip has no character ROM: the KERNAL copies it to VDC
$2000-$3FFF at reset (16 bytes per character) [C128_Mapping, INIT80].  Est.
30-50 bytes over the 40-column code.

**Easier:** `CHROUT` ($FFD2) prints a PETSCII byte on the active screen,
whichever it is, with scrolling [C128rom].  Upper-case ASCII, digits and
punctuation coincide with PETSCII.  Est. under 10 bytes.

**Keyboard.**  `GETIN` ($FFE4) returns the next PETSCII character; the queue
count is at $D0 and the buffer at $034A [C128ram, C128rom].  For real keys:
location $D4 holds the matrix code of the key now down (0-87, 88 = none) and $D3
the shift, C=, Control, Alt and Caps Lock bits [C128ram, C128_Mapping: SFDX].
Both are filled by the KERNAL's interrupt-time scan.  To see several keys at
once, scan the matrix: drive columns through $DC00, plus the three extra C128
columns through $D02F, and read rows at $DC01 [C128io].  Press and release are
found by comparing scans (the hardware sends no events).  RESTORE is wired to
NMI and Caps Lock to the processor port, outside the matrix [C128_Mapping].
Est. 40-80 bytes for a full scan with change detection.  There is no USB.

**Serial.**  The KERNAL has bit-banged RS-232 on the user port (CIA #2)
[C128io, C128ram], opened as a device; the lines are logic level and need an
adapter.  Est. 40-60 bytes to open and use it.  For this machine the screen and
keyboard are simpler and more useful than the serial line.

**Testing.**  VICE `x128` is installed; it has `-keybuf` to type into the
machine and `-acia1` for an add-on serial chip (which is not the KERNAL's
user-port RS-232).  No C128 program was run for this note.

## riscv64 (QEMU `virt` and boards)

**Serial.**  `virt` has an NS16550-compatible UART at 0x10000000
[qemu-riscv-virt, qemu-riscv-virt-doc]; registers as on the PC but memory
mapped [linux-serial_reg].  Est. 30-50 bytes (RISC-V) for putchar and getchar.
Addresses on real boards differ and come from the board's device tree.

**Firmware.**  Under OpenSBI a supervisor-mode program can call the SBI.  The
legacy `console_putchar` (a7=1) and `console_getchar` (a7=2, returns -1 if none)
are tiny but deprecated [sbi-legacy]; the Debug Console extension "DBCN"
replaces them [sbi-dbcn].  Both are byte streams.  Est. 10-20 bytes.  The SBI
defines no keyboard.  A program loaded as the firmware itself (M-mode) has no
SBI and uses the UART.

**Screen.**  None by default.  QEMU offers `ramfb` (a framebuffer in ordinary
RAM, configured through fw_cfg at 0x10100000 with address, fourcc, width,
height and stride) [qemu-ramfb, qemu-riscv-virt], or virtio-gpu / PCI cards,
which need a driver.  All need a font.  On a board, a framebuffer exists only
if the firmware sets one up and describes it (not confirmed per board).

**Keyboard.**  No firmware emulation of PS/2.  A keyboard means a virtio-input
or USB driver of pagelisp's own (outside the 4096 bytes), or U-Boot's or UEFI's
console if the program runs as their application.  U-Boot has a USB keyboard
driver using the HID boot report [uboot-usb_kbd].

**Semihosting** (debugger or emulator services) can also write and read
characters; the Arm specification cited below covers Arm only.

## armv7 (Thumb-2) and aarch64 (QEMU `virt` and boards)

**Serial.**  `virt` has a PL011 at 0x09000000 [qemu-arm-virt].  Data register
at offset 0; flag register at offset 0x18, bit 5 = transmit FIFO full, bit 4 =
receive FIFO empty [qemu-pl011].  Est. 20-30 bytes (Thumb-2), 30-50 (AArch64).
Boards differ in UART type and address: read the board's documentation or
device tree.

**Semihosting.**  `SYS_WRITEC` (3), `SYS_WRITE0` (4) and `SYS_READC` (7), by
`HLT #0xF000` (A64) or `SVC #0xAB` (Thumb) [qemu-semihost].  Needs
`-semihosting` or an attached debugger; without one it faults.  Good for tests,
not for a product.

**Screen.**  No display device by default; QEMU's documentation recommends
virtio-gpu-pci [qemu-arm-virt-doc], and `virt` also supports `ramfb`
[qemu-arm-virt].  Raspberry Pi firmware allocates a framebuffer on request
through its mailbox (tag 0x00040001) [rpi-mailbox].  All need a font.

**Keyboard.**  As for riscv64: own driver, or the console of U-Boot or UEFI
(ConIn, as in the UEFI section) while running as their application.

**Testing.**  `qemu-system-arm` and `qemu-system-aarch64`
(`-M virt -nographic`), likewise `qemu-system-riscv64`.  None of the three was
installed on the machine used for this note, so nothing in the two sections
above was run.

## Linux (x86_64)

### First build: stdin and stdout are the serial port

`getc` is `read(0, ..., 1)` and `putc` is `write(1, ..., 1)`.  The interpreter
needs no termios calls, escape sequences or device files: the tty, pipe or file
behind the descriptors supplies line editing and display.  Est. 25-40 bytes of
machine code.  Everything below this heading is **later work (step five)**.

### Later: keyboard and screen

Three different situations, not one.  A program on a text console, one in a
terminal emulator and one over ssh all have a tty on standard input and output;
only the first can reach the screen or keyboard any other way.

#### Terminal (all three cases)

Raw mode: fetch the termios settings (`TCGETS`, 0x5401), clear `ECHO`,
`ICANON`, `ISIG`, `IEXTEN` and the other flags `cfmakeraw` lists, set them
(`TCSETS`, 0x5402), restore on exit [man-termios].  Est. 60-90 bytes of
machine code with the two ioctls and restore.  Output is `write()` with ANSI
escapes: cursor addressing and clearing [man-console_codes, xterm-ctlseqs]; the
alternate screen is `CSI ?1049h/l` (xterm; the Linux console's own list does
not include it) [xterm-ctlseqs, man-console_codes].  `TIOCGWINSZ` (0x5413)
gives the size.  UTF-8 works to the extent of the terminal and its font; the
Linux VT can show at most the 256 or 512 glyphs loaded [man-vcs].

Keys arrive as characters and escape sequences.  There are no releases, and a
lone Esc is ambiguous with the start of a sequence.

**Kitty keyboard protocol.**  In terminals that implement it: push flags with
`CSI > flags u`, pop with `CSI < u`, query with `CSI ? u`.  Flag 1
disambiguates, 2 adds repeat and release events, 8 reports every key (including
text keys, modifiers, Enter, Tab, Backspace) as escape codes.  For a release
event from every key use 1+2+8 = 11 [kitty-kbd].  It reports Unicode key codes
and functional-key numbers, not hardware scancodes.  Terminals without it
ignore the request, and the program must cope; the Linux VT does not implement
it (not found in its documentation or keyboard driver).

#### Text console only

**/dev/vcsaN.**  Four header bytes (lines, columns, cursor x, y), then one
16-bit cell per position: glyph number and attribute, host byte order
[man-vcs].  `/dev/vcsuN` gives 4-byte Unicode values without attributes
[linux-uaccess-vc_screen].  These are files to `lseek` and `write`, not memory:
the driver offers no `mmap` [linux-uaccess-vc_screen, `vcs_fops`].  The byte
written is a font position, ASCII for printable characters with the usual
fonts.  Writing normally needs root.  It has no effect in a terminal emulator
or over ssh.

**Framebuffer.**  `/dev/fb0` can be `mmap`ed; geometry comes from the
`FBIOGET_*SCREENINFO` ioctls [linux-fbdev].  Text needs a font; the console
also draws there unless the VT is put in graphics mode (`KDSETMODE`,
`KD_GRAPHICS`) [kernel-kbd-h, linux-fbcon].  DRM/KMS "dumb
buffers" are the current interface and take much more setup code, and the
program must be DRM master [linux-drm-kms].  Neither is worth bytes for a
terminal interpreter.

**Keycodes from the VT.**  `KDSKBMODE` (0x4B45) with `K_MEDIUMRAW` (2) makes
reads on the console return keycodes: for codes below 128, one byte with bit 7
set on release; larger codes as a three-byte form [linux-keyboard.c, around
line 1482].  `K_RAW` (0) gives AT-style scancodes [kernel-kbd-h].  Allowed for
the process's controlling VT or with `CAP_SYS_TTY_CONFIG` [linux-vt_ioctl].  A
program that dies in this mode leaves the console keyboard unusable until
another process resets it, so restore it on every exit path.  Est. 30-50 bytes
beyond raw termios.  This is the smallest route to real keys on Linux.

#### evdev

Read `struct input_event` (24 bytes on x86_64: time, type, code, value) from
`/dev/input/eventN`.  Type `EV_KEY`; code is a Linux keycode; value 1 press, 0
release, 2 autorepeat [linux-input-rst, linux-eventcodes]; `EV_MSC/MSC_SCAN`
may carry the hardware scancode [linux-eventcodes].  Needs permission on the
device (root or the `input` group on common distributions), and finding the
right event node takes code.  It sees the physical keyboard regardless of which
window has focus, so it is wrong for ssh and intrusive in a desktop session.
`EVIOCGRAB` takes the device exclusively.  Est. 100-200 bytes with device
discovery.

**Testing.**  Terminal behaviour: any pty.  vcsa, fbdev, VT keyboard modes and
evdev: a QEMU Linux guest with a VT (not exercised here; WSL-style kernels may
lack these devices, not confirmed).

## What this suggests

- One `putc`/`getc` pair per machine over serial (the PC BIOS teletype and the
  C128 `CHROUT`/`GETIN` are smaller than serial on those two).
- A screen by poking memory is cheap only on the PC with VGA text (ASCII) and
  the C128 40-column screen (screen codes).  Everywhere else a screen means a
  font and a driver.
- Real keycodes later are natural on the PC (port 60h), the C128 (matrix) and
  Linux (medium-raw or kitty).  The PDP-11 and any serial-only session have
  none, so "step five" needs a character-only fallback.
- For keyboards on riscv64 and Arm, and for USB on x86_64 once firmware
  services are gone, there is no firmware emulation to lean on.  The
  choice is to stay under UEFI/U-Boot or to write drivers.

## Gaps

- OSDev wiki pages were not used: the site answered with a bot challenge.
- The UEFI specification web page answered 403; UEFI statements rest on edk2
  headers and code.
- Not confirmed: port 60h emulation on real BIOS and UEFI boards; what firmware
  on particular RISC-V and Arm boards provides; C128 behaviour on VICE or
  hardware (nothing run); UEFI behaviour under OVMF (not run).
- The C128 screen-code mapping and PETSCII coincidence are stated from general
  knowledge of the character sets, supported by cc65's conversion code; check
  against a printed screen-code table.
- *Mapping the C128* was read through its PDF text layer (OCR), so digits in it
  deserve a check before code depends on them.

## Sources

- kernel-kbd-h: https://raw.githubusercontent.com/torvalds/linux/master/include/uapi/linux/kd.h
- kitty-kbd: https://sw.kovidgoyal.net/kitty/keyboard-protocol/
- xterm-ctlseqs: https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
- sbi-legacy: https://raw.githubusercontent.com/riscv-non-isa/riscv-sbi-doc/master/src/ext-legacy.adoc
- sbi-dbcn: https://raw.githubusercontent.com/riscv-non-isa/riscv-sbi-doc/master/src/ext-debug-console.adoc
- qemu-riscv-virt: https://raw.githubusercontent.com/qemu/qemu/master/hw/riscv/virt.c
- qemu-arm-virt: https://raw.githubusercontent.com/qemu/qemu/master/hw/arm/virt.c
- qemu-riscv-virt-doc: https://raw.githubusercontent.com/qemu/qemu/master/docs/system/riscv/virt.rst
- qemu-arm-virt-doc: https://raw.githubusercontent.com/qemu/qemu/master/docs/system/arm/virt.rst
- qemu-semihost: https://raw.githubusercontent.com/ARM-software/abi-aa/main/semihosting/semihosting.rst
- qemu-ramfb: https://raw.githubusercontent.com/qemu/qemu/master/hw/display/ramfb.c
- qemu-pl011: https://raw.githubusercontent.com/qemu/qemu/master/hw/char/pl011.c
- seabios-kbd.c: https://raw.githubusercontent.com/coreboot/seabios/master/src/kbd.c
- seabios-serial.c: https://raw.githubusercontent.com/coreboot/seabios/master/src/serial.c
- seabios-vgabios.c: https://raw.githubusercontent.com/coreboot/seabios/master/vgasrc/vgabios.c
- seabios-bda.h: https://raw.githubusercontent.com/coreboot/seabios/master/src/std/bda.h
- seabios-sercon.c: https://raw.githubusercontent.com/coreboot/seabios/master/src/sercon.c
- edk2-SimpleTextIn.h: https://raw.githubusercontent.com/tianocore/edk2/master/MdePkg/Include/Protocol/SimpleTextIn.h
- edk2-SimpleTextInEx.h: https://raw.githubusercontent.com/tianocore/edk2/master/MdePkg/Include/Protocol/SimpleTextInEx.h
- edk2-SimpleTextOut.h: https://raw.githubusercontent.com/tianocore/edk2/master/MdePkg/Include/Protocol/SimpleTextOut.h
- edk2-GraphicsOutput.h: https://raw.githubusercontent.com/tianocore/edk2/master/MdePkg/Include/Protocol/GraphicsOutput.h
- linux-input-rst: https://raw.githubusercontent.com/torvalds/linux/master/Documentation/input/input.rst
- linux-eventcodes: https://raw.githubusercontent.com/torvalds/linux/master/Documentation/input/event-codes.rst
- linux-fbdev: https://raw.githubusercontent.com/torvalds/linux/master/Documentation/fb/framebuffer.rst
- linux-drm-kms: https://raw.githubusercontent.com/torvalds/linux/master/Documentation/gpu/drm-kms.rst
- linux-fbcon: https://raw.githubusercontent.com/torvalds/linux/master/Documentation/fb/fbcon.rst
- linux-uaccess-vc_screen: https://raw.githubusercontent.com/torvalds/linux/master/drivers/tty/vt/vc_screen.c
- linux-font8x8: https://raw.githubusercontent.com/torvalds/linux/master/lib/fonts/font_8x8.c
- cc65-cputc.s: https://raw.githubusercontent.com/cc65/cc65/master/libsrc/c128/cputc.s
- pdp11-simh-doc: https://raw.githubusercontent.com/open-simh/simh/master/PDP11/pdp11_stddev.c
- pdp11-simh-dz: https://raw.githubusercontent.com/open-simh/simh/master/PDP11/pdp11_vt.c
- C128io.txt: https://www.zimmers.net/anonftp/pub/cbm/maps/C128io.txt
- C128ram.txt: https://www.zimmers.net/anonftp/pub/cbm/maps/C128ram.txt
- C128rom.txt: https://www.zimmers.net/anonftp/pub/cbm/maps/C128rom.txt
- C128_Mapping.pdf: https://www.zimmers.net/anonftp/pub/cbm/maps/C128_Mapping.pdf
- linux-pci-quirks.c: https://raw.githubusercontent.com/torvalds/linux/master/drivers/usb/host/pci-quirks.c
- linux-serial_reg.h: https://raw.githubusercontent.com/torvalds/linux/master/include/uapi/linux/serial_reg.h
- edk2-TerminalDxe: https://raw.githubusercontent.com/tianocore/edk2/master/MdeModulePkg/Universal/Console/TerminalDxe/Terminal.c
- uboot-usb_kbd.c: https://raw.githubusercontent.com/u-boot/u-boot/master/common/usb_kbd.c
- rpi-mailbox: https://raw.githubusercontent.com/wiki/raspberrypi/firmware/Mailbox-property-interface.md
- pdp11-simh-io: https://raw.githubusercontent.com/open-simh/simh/master/PDP11/pdp11_defs.h
- edk2-DxeMain.c: https://raw.githubusercontent.com/tianocore/edk2/master/MdeModulePkg/Core/Dxe/DxeMain/DxeMain.c
- linux-efifb.c: https://raw.githubusercontent.com/torvalds/linux/master/drivers/video/fbdev/efifb.c
- edk2-UsbKbDxe-EfiKey.c: https://raw.githubusercontent.com/tianocore/edk2/master/MdeModulePkg/Bus/Usb/UsbKbDxe/EfiKey.c
- linux-vt_ioctl.c: https://raw.githubusercontent.com/torvalds/linux/master/drivers/tty/vt/vt_ioctl.c
- man-vcs: manual page, section as installed
- man-console_codes: manual page, section as installed
- man-termios: manual page, section as installed
