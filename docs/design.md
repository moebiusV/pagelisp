# pagelisp design decisions

Decisions about pagelisp itself, beyond the brief in README.md.

## Tail calls

pagelisp has tail calls: a call in tail position does not grow the stack, so
a loop can be written as recursion.  Details tbd.

This goes beyond newLISP, whose semantics pagelisp otherwise follows and
which does not eliminate tail calls.
