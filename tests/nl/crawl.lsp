(set 'l '(a b c))
(push 'x l)
(push 'y l -1)
(pop l)
(pop l -1)
l
(push 'z l 2)
(begin (define (f u) a b) (pop f 1))
f
(push 'c f -1)
(set 'todo '(a b c d))
(begin (set 'f (lambda (u) (if todo (print (pop todo))) (if todo (push (pop f 1) f -1)) (if todo (push (pop f 1) f -1)))) (quote ok))
(f)
f
todo
(set 'todo '(a b c d e f g h i j))
(f)
todo
