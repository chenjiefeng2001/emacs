;;; egwalk_indentrope.el --- indent width reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 325 (M1 wiring).
;; indent.c's MULTIBYTE_BYTES_WIDTH sites (relative-width
;; display property, compute_motion, scan_for_column)
;; now decode via MULTIBYTE_BYTES_WIDTH_ROPE
;; (rope_char_at_byte_and_len + rope_byte_at).
;; Bench: current-column/vertical-motion baselines
;; (probed pre-change) incl. tab, wide CJK, and a
;; custom display-table width for e-acute.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "a" #xE9 #x20AC "b")
  (egr--check "indentrope-col1" 4 (current-column)))

(with-temp-buffer
  (insert "a\t" #xE9 #x20AC)
  (egr--check "indentrope-col2" 10 (current-column)))

(with-temp-buffer
  (insert "x" #x4E2D "y")
  (egr--check "indentrope-col3" 4 (current-column)))

(with-temp-buffer
  (insert "ab" #xE9 "\ncd" #x20AC "ef\n")
  (goto-char (point-min))
  (vertical-motion 2)
  (egr--check "indentrope-vm" (point-max) (point))
  (egr--check "indentrope-vmcol" 0 (current-column)))

(with-temp-buffer
  (insert "a" #xE9 "b")
  (let ((dp (make-display-table)))
    (aset dp #xE9 [1 1 2 3 3 4 4])
    (setq buffer-display-table dp)
    (egr--check "indentrope-coldp" 9 (current-column))))

(with-temp-buffer
  (insert (make-string 3000 ?a) #x4E2D #xE9)
  (egr--check "indentrope-long" 3003 (current-column)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
