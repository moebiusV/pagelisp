(define Foo:Foo)
(Foo "a" 1)
(Foo "b" "two")
(Foo 5 'five)
(Foo "a")
(Foo 5)
(Foo "zz")
(Foo)
(Foo "a" nil)
(Foo)
(Foo '(("x" 10) ("y" 20)))
(Foo)
Foo
Foo:Foo
Foo:_b
(set 'x 1)
(set 'gg 5)
(global 'gg)
(context 'Bar)
x
gg
'x
'MAIN:x
'Foo:q
(context)
(Foo "b")
(set 'y 2)
(define (f a) (list a y))
f
(list 'y 'gg 'print 'nil)
(context 'MAIN)
y
Bar:y
(Bar:f 9)
(context Bar)
y
(context MAIN)
(context)
(sym "z")
(sym "z" 'Foo)
(term 'Foo:bar)
(term 'x)
(sym "hello world")
(term (sym "n" 'Bar))
(context? Foo)
(context? 5)
(context? x)
(set 'Foo:w 3)
Foo:w
(context 'Baz)
(define (f) 1)
(context 'MAIN)
(Baz:f)
Baz
(Baz "k" 1)
(define Qux:Qux)
(Qux "k")
(define (Fn:Fn n) (* n 2))
(Fn 21)
(define Hash:Hash)
(Hash "n" '(1 2))
(Hash "n")
(map (lambda (l) (list l x f)) '(a b))
