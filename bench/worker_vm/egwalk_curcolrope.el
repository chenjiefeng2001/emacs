;;; egwalk_curcolrope.el --- current-column unibyte fast path via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 348 (M1 wiring).
;; current_column's unibyte fast path (indent.c)
;; now walks backward by bytepos over the rope
;; mirror (crdt_rope_biter_prev) instead of a
;; BYTE_POS_ADDR pointer with gap stops.
;; Bench: current-column values probed pre-change
;; (ascii/tabs/control/high bytes, ctl-arrow off,
;; CR with/without selective-display, point at
;; BEGV, narrowed unibyte buffer, display-table
;; setup, multibyte control).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--unicase (name setup expected)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (funcall setup)
    (egr--check name expected (current-column))))

(egr--unicase "curcolrope-ascii" (lambda () (insert "hello")) 5)
(egr--unicase "curcolrope-tabs" (lambda () (insert "a\tb\tc")) 17)
(egr--unicase "curcolrope-aftertab"
              (lambda () (insert "a\tb\tc") (goto-char 3)) 8)
(egr--unicase "curcolrope-ctl" (lambda () (insert "a" (string 1) "b")) 4)
(egr--unicase "curcolrope-ctlnoarrow"
              (lambda () (setq ctl-arrow nil) (insert "a" (string 1) "b")) 6)
(egr--unicase "curcolrope-highbyte"
              (lambda () (insert (string-as-unibyte (string #xE9)) "x")) 9)
(egr--unicase "curcolrope-del" (lambda () (insert "a" (string 127) "b")) 4)
(egr--unicase "curcolrope-line2" (lambda () (insert "ab\ncde")) 3)
(egr--unicase "curcolrope-crnosel" (lambda () (insert "ab\rcd")) 6)
(egr--unicase "curcolrope-crsel"
              (lambda () (setq selective-display t) (insert "ab\rcd")) 2)
(egr--unicase "curcolrope-begv"
              (lambda () (insert "hello") (goto-char (point-min))) 0)
(egr--unicase "curcolrope-onlytabs" (lambda () (insert "\t\t")) 16)
(egr--unicase "curcolrope-tabmid"
              (lambda () (insert "x\t\ty") (goto-char 3)) 8)

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "zzabcdezz")
  (narrow-to-region 3 8)
  (goto-char (point-max))
  (egr--check "curcolrope-narrow" 5 (current-column)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (setq display-table (make-char-table 'display-table))
  (set-char-table-range display-table ?a [?x ?y])
  (insert "aab")
  (egr--check "curcolrope-disptable" 3 (current-column)))

(with-temp-buffer
  (insert "caf" #xE9)
  (egr--check "curcolrope-mbcontrol" 4 (current-column)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
