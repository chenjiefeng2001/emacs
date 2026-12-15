;;; egwalk_replmatchrope.el --- replace-match backrefs via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 342 (M1 wiring).
;; Freplace_match copies matched spans (idx>=0:
;; \& and \N) into SUBSTED via the rope mirror
;; (buffer_rope_copy_bytes) instead of
;; BYTE_POS_ADDR over the gap.  Bench: results
;; probed pre-change (swap, whole-match, empty
;; group, repeated backref, SUBEXP arg, gap-inside
;; match, multibyte span, case-fixed off, literal
;; backslash, large buffer; string mode as control).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--case (name setup repl expected &rest args)
  (with-temp-buffer
    (funcall setup)
    (apply #'replace-match repl args)
    (egr--check name expected (buffer-string))))

(egr--case "replmatchrope-swap"
           (lambda () (insert "hello world") (goto-char (point-min))
             (re-search-forward "\\(hello\\) \\(world\\)"))
           "\\2-\\1" "world-hello" t)

(egr--case "replmatchrope-whole"
           (lambda () (insert "abc123def") (goto-char (point-min))
             (re-search-forward "[0-9]+"))
           "[\\&]" "abc[123]def" t)

(egr--case "replmatchrope-emptygrp"
           (lambda () (insert "xa") (goto-char (point-min))
             (re-search-forward "\\(a\\)\\(b\\)?"))
           "<\\1|\\2>" "x<a|>" t)

(egr--case "replmatchrope-repeat"
           (lambda () (insert "ab cd") (goto-char (point-min))
             (re-search-forward "\\([a-z]+\\) \\([a-z]+\\)"))
           "\\2/\\1/\\2" "cd/ab/cd" t)

(egr--case "replmatchrope-subexp2"
           (lambda () (insert "hello world") (goto-char (point-min))
             (re-search-forward "\\(hello\\) \\(world\\)"))
           "XX" "hello XX" t nil nil 2)

(egr--case "replmatchrope-gapinside"
           (lambda () (insert "0123456789ABCDEFGHIJ") (goto-char (point-min))
             (re-search-forward "\\(0123\\)\\(4567\\)\\(89AB\\)")
             (goto-char 5))
           "\\3\\2\\1" "89AB45670123CDEFGHIJ" t)

(egr--case "replmatchrope-multibyte"
           (lambda () (insert "x" #xE9 #x20AC "y") (goto-char (point-min))
             (re-search-forward (concat "\\(" (string #xE9 #x20AC) "\\)")))
           "[\\1]" (string ?x ?\[ #xE9 #x20AC ?\] ?y) t)

(egr--case "replmatchrope-caseoff"
           (lambda () (insert "hello") (goto-char (point-min))
             (re-search-forward "\\(ell\\)"))
           "X\\1Y" "hXellYo")

(egr--case "replmatchrope-litbs"
           (lambda () (insert "hello") (goto-char (point-min))
             (re-search-forward "\\(ell\\)"))
           "\\\\\\1" "h\\ello" t)

(with-temp-buffer
  (insert (make-string 2000 ?a) "MID" (make-string 2000 ?b))
  (goto-char (point-min))
  (re-search-forward "\\(MID\\)")
  (replace-match "[\\1][\\&]" t)
  (egr--check "replmatchrope-large-len" 4010 (length (buffer-string)))
  (egr--check "replmatchrope-large-sub" "aa[MID][MID]bbbb"
              (substring (buffer-string) 1998 2014)))

(string-match "\\(ell\\)" "hello")
(egr--check "replmatchrope-strcontrol" "hXellYo"
            (replace-match "X\\1Y" nil nil "hello"))
(string-match "\\([a-z]+\\) \\([a-z]+\\)" "ab cd")
(egr--check "replmatchrope-strswap" "cd/ab"
            (replace-match "\\2/\\1" nil nil "ab cd"))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
