;; Print each line of the file named last, then the value newLISP gives it,
;; on one line however long.
(dolist (line (parse (read-file (main-args -1)) "\n"))
  (unless (= line "")
    (println line)
;; (string (list v)) quotes strings as the REPL shows them; drop its parens.
    (set 'out (slice (string (list (eval-string line))) 1 -1))
    (replace {\n *} out "" 0)
    (println out)))
(exit)
