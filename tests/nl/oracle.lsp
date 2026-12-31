;; Print each line of the file named last, then the value newLISP gives it,
;; on one line however long.
(dolist (line (parse (read-file (main-args -1)) "\n"))
  (unless (= line "")
    (println line)
    (set 'out (string (eval-string line)))
    (replace {\n *} out "" 0)
    (println out)))
(exit)
