(set 'x 5)
(set 'l (list 'x 'y x))
(define (f) (+ x 1))
(delete 'x)
x
l
f
(context 'D)
(set 'a 1 'b 2)
(context MAIN)
(set 'k D:a)
(set 'r (list 'D:a 'D:b))
(delete 'D:a)
(symbols D)
r
(delete 'D)
D
(context? D)
r
(delete 'D)
D
r
(delete 'print)
(delete 'nil)
(delete 'MAIN)
(delete 'nothing-here)
(set 'z 1)
(set 'q (list 'z))
(delete 'z true)
q
(set 'H:H nil)
(H "a" 1)
(H "b" 2)
(delete 'H:_a)
(H)
(set 'F:F nil)
(delete 'F)
F
(context 'T)
(set 'd 4 'b 2 'f 6 'a 1 'e 5 'c 3 'g 7)
(context MAIN)
(symbols T)
(delete 'T:d)
(delete 'T:a)
(symbols T)
(set 'T:aa 0)
(delete 'T:g)
(symbols T)
T:aa
(empty? "")
(empty? 'w)
(zero? 0)
