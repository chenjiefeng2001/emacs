;;; egwalk_skipcharsrope.el --- skip-chars walks via rope biter -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 361 (M1 wiring).
;; skip_chars (syntax.c, backing
;; skip-chars-forward/backward) now walks by
;; bytepos over the rope mirror (crdt_rope_biter
;; next/prev) instead of PT_ADDR pointers with gap
;; stops; fastmap/range/class checks unchanged.
;; Bench: (return point) pairs probed pre-change
;; (ranges, negation, ISO classes, multibyte spec
;; chars and stops, limits, at-end, unibyte).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--case (name setup thunk expected)
  (with-temp-buffer
    (funcall setup)
    (egr--check name expected (funcall thunk))))

(egr--case "skipcharsrope-range"
           (lambda () (insert "abc123def") (goto-char 1))
           (lambda () (list (skip-chars-forward "a-z") (point))) '(3 4))
(egr--case "skipcharsrope-range2"
           (lambda () (insert "abc123def") (goto-char 4))
           (lambda () (list (skip-chars-forward "0-9") (point))) '(3 7))
(egr--case "skipcharsrope-backrange"
           (lambda () (insert "abc123def") (goto-char (point-max)))
           (lambda () (list (skip-chars-backward "a-z") (point))) '(-3 7))
(egr--case "skipcharsrope-neg"
           (lambda () (insert "abc   ") (goto-char 4))
           (lambda () (list (skip-chars-forward "^a-z") (point))) '(3 7))
(egr--case "skipcharsrope-classdigit"
           (lambda () (insert "abc123") (goto-char 4))
           (lambda () (list (skip-chars-forward "[:digit:]") (point))) '(3 7))
(egr--case "skipcharsrope-classalpha"
           (lambda () (insert "abc123") (goto-char 1))
           (lambda () (list (skip-chars-forward "[:alpha:]") (point))) '(3 4))
(egr--case "skipcharsrope-classmixed"
           (lambda () (insert "ab12cd") (goto-char 1))
           (lambda () (list (skip-chars-forward "[a-z[:digit:]]") (point))) '(6 7))
(egr--case "skipcharsrope-mbspec"
           (lambda () (insert #xE9 #xE9 "x") (goto-char 1))
           (lambda () (list (skip-chars-forward (string #xE9)) (point))) '(2 3))
(egr--case "skipcharsrope-mbstop"
           (lambda () (insert "caf" #xE9 "x") (goto-char 1))
           (lambda () (list (skip-chars-forward "a-z") (point))) '(3 4))
(egr--case "skipcharsrope-mbback"
           (lambda () (insert "x" #xE9 #xE9) (goto-char (point-max)))
           (lambda () (list (skip-chars-backward (string #xE9)) (point))) '(-2 2))
(egr--case "skipcharsrope-limit"
           (lambda () (insert "abcdef") (goto-char 1))
           (lambda () (list (skip-chars-forward "a-z" 4) (point))) '(3 4))
(egr--case "skipcharsrope-atend"
           (lambda () (insert "abc") (goto-char (point-max)))
           (lambda () (list (skip-chars-forward "a-z") (point))) '(0 4))
(egr--case "skipcharsrope-eurospec"
           (lambda () (insert "a" #x20AC "b" #x20AC "c") (goto-char 1))
           (lambda () (list (skip-chars-forward (concat "a" (string #x20AC) "b"))
                            (point))) '(4 5))
(egr--case "skipcharsrope-backneg"
           (lambda () (insert "abc   ") (goto-char (point-max)))
           (lambda () (list (skip-chars-backward "^a-z") (point))) '(-3 4))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "ab12cd")
  (goto-char 1)
  (egr--check "skipcharsrope-unirange" '(2 3)
              (list (skip-chars-forward "a-z") (point)))
  (goto-char (point-max))
  (egr--check "skipcharsrope-uniback" '(-6 1)
              (list (skip-chars-backward "a-z0-9") (point))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
