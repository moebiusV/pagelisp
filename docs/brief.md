this project is to fit the most modern and functional lisp interpreter into one page of ram that is possible.  One page is 4096 bytes.

The starting point will be sectorlisp.  gc and the api and semantics will be those of newlisp

zero, do a complete evaluation of sectorlisp, of all code compression techniques that were used, all design decisions that were used to minimize code size
zero-b see how many of those would work on the pdp-11, c64, riscv64, amd64.  i want optimized versions of sectorlisp for each of those, see how small we can make them. the prebsd project already has whaat is needed for testing.  if it doesn't have c64 yet, updated prebsd to support c64 and c128.
first, ORO gc
second, add strings and ints with basic arithmetic operators
third, implement utf8 validation
fourth, very basic line editing as per readline style, command buffer, ^A ^W arrow keys etc, assume you're in a simulator where you get raw keycodes/scancodes
