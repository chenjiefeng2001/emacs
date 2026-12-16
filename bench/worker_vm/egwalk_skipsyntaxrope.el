;;; egwalk_skipsyntaxrope.el --- skip-syntax walks via rope biter -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 359 (M1 wiring).
;; skip_syntaxes (syntax.c, backing
;; skip-syntax-forward/backward) now walks by
;; bytepos over the rope mirror (crdt_rope_biter
;; next/prev) instead of BYTE_POS_ADDR pointers
;; with gap stops.  Bench: (return point) pairs
;; probed pre-change (word/whitespace chains,
;; negation, limits, digits, multibyte word char,
;; at-end, unibyte buffer, syntax-table text
;; property honored vs ignored).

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

(egr--case "skipsyntaxrope-word"
           (lambda () (insert "abc def  ghi") (goto-char 1))
           (lambda () (list (skip-syntax-forward "w") (point))) '(3 4))
(egr--case "skipsyntaxrope-ws"
           (lambda () (insert "abc def  ghi") (goto-char 4))
           (lambda () (list (skip-syntax-forward " ") (point))) '(1 5))
(egr--case "skipsyntaxrope-chain"
           (lambda () (insert "abc def") (goto-char 1))
           (lambda () (skip-syntax-forward "w") (skip-syntax-forward " ")
             (list (skip-syntax-forward "w") (point))) '(3 8))
(egr--case "skipsyntaxrope-backword"
           (lambda () (insert "abc def") (goto-char (point-max)))
           (lambda () (list (skip-syntax-backward "w") (point))) '(-3 5))
(egr--case "skipsyntaxrope-backws"
           (lambda () (insert "abc def") (goto-char 5))
           (lambda () (list (skip-syntax-backward " ") (point))) '(-1 4))
(egr--case "skipsyntaxrope-negword"
           (lambda () (insert "abc   def") (goto-char 1))
           (lambda () (list (skip-syntax-forward "^w") (point))) '(0 1))
(egr--case "skipsyntaxrope-negws"
           (lambda () (insert "abc   def") (goto-char 4))
           (lambda () (list (skip-syntax-forward "^w") (point))) '(3 7))
(egr--case "skipsyntaxrope-limit"
           (lambda () (insert "abcdef") (goto-char 1))
           (lambda () (list (skip-syntax-forward "w" 3) (point))) '(2 3))
(egr--case "skipsyntaxrope-digit"
           (lambda () (insert "a1b") (goto-char 1))
           (lambda () (list (skip-syntax-forward "w") (point))) '(3 4))
(egr--case "skipsyntaxrope-mbword"
           (lambda () (insert "caf" #xE9 " x") (goto-char 1))
           (lambda () (list (skip-syntax-forward "w") (point))) '(4 5))
(egr--case "skipsyntaxrope-atend"
           (lambda () (insert "abc") (goto-char (point-max)))
           (lambda () (list (skip-syntax-forward "w") (point))) '(0 4))
(egr--case "skipsyntaxrope-semicolon"
           (lambda () (insert ";foo") (goto-char 1))
           (lambda () (list (skip-syntax-forward "<") (point))) '(0 1))
(egr--case "skipsyntaxrope-backlimit"
           (lambda () (insert "abcdef") (goto-char 7))
           (lambda () (list (skip-syntax-backward "w" 3) (point))) '(-4 3))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "ab cd")
  (goto-char 1)
  (egr--check "skipsyntaxrope-unifwd" '(2 3)
              (list (skip-syntax-forward "w") (point)))
  (goto-char (point-max))
  (egr--check "skipsyntaxrope-uniback" '(-2 4)
              (list (skip-syntax-backward "w") (point))))

(with-temp-buffer
  (insert "ab cd")
  (let ((tab (copy-syntax-table)))
    (modify-syntax-entry ?a "." tab)
    (put-text-property 1 3 'syntax-table tab)
    (goto-char 1)
    (let ((parse-sexp-lookup-properties t))
      (egr--check "skipsyntaxrope-prop-t" '(0 1)
                  (list (skip-syntax-forward "w") (point))))
    (goto-char 1)
    (let ((parse-sexp-lookup-properties nil))
      (egr--check "skipsyntaxrope-prop-nil" '(2 3)
                  (list (skip-syntax-forward "w") (point))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
