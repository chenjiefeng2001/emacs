;;; egwalk_searchrope.el --- string search reads via rope iterator -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 327 (M1 wiring).
;; simple_search's multibyte forward/backward branches
;; decode buffer chars through crdt_rope_biter
;; (init per attempt, next/prev per character).
;; Bench: case-fold searches (the trt path) forward
;; and backward over multibyte text, exact searches,
;; a 5000-char buffer, and a unibyte buffer.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  ;; xx A \u00c9 yy A \u00e9 zz ; point-max = 11
  (insert "xxA" #xC9 "yyA" #xE9 "zz")
  (let ((case-fold-search t))
    (goto-char (point-min))
    (search-forward (string ?a #xE9) nil t)
    (egr--check "searchrope-fwd-fold" 5 (point))
    (goto-char (point-max))
    (search-backward (string ?a #xE9) nil t)
    (egr--check "searchrope-back-fold" 7 (point)))
  (let ((case-fold-search nil))
    (goto-char (point-min))
    (search-forward (string ?A #xC9) nil t)
    (egr--check "searchrope-fwd-exact" 5 (point))
    (goto-char (point-max))
    (search-backward (string #xE9) nil t)
    (egr--check "searchrope-back-exact" 8 (point))))

(with-temp-buffer
  (let ((i 0))
    (while (< i 2500)
      (insert (string ?a #xE9))
      (setq i (1+ i)))
    (let ((case-fold-search t))
      (goto-char (point-min))
      (search-forward (string ?A #xC9) nil t)
      (egr--check "searchrope-large-fwd" 3 (point))
      (goto-char (point-max))
      (search-backward (string ?A #xC9) nil t)
      (egr--check "searchrope-large-back" 4999 (point)))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "xxayy")
  (let ((case-fold-search t))
    (goto-char (point-min))
    (search-forward "A" nil t)
    (egr--check "searchrope-unibyte" 4 (point))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
