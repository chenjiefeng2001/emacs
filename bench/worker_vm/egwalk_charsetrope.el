;;; egwalk_charsetrope.el --- find-charset-region via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 336 (M1 wiring).
;; Ffind_charset_region copies its span out of the
;; rope mirror (buffer_rope_substring_bytes) instead
;; of the two-chunk BYTE_POS_ADDR gap split.
;; Bench: charset lists probed pre-change (whole
;; region, subrange, empty, unibyte), gap-inside
;; region, and a 5000-char region.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "ab" #xE9 #x20AC #x3BB "z")
  (egr--check "charsetrope-all" '(ascii unicode)
              (find-charset-region (point-min) (point-max)))
  (egr--check "charsetrope-sub" '(ascii)
              (find-charset-region 1 3))
  (egr--check "charsetrope-empty" '(ascii)
              (find-charset-region 2 2))
  (goto-char 4)
  (egr--check "charsetrope-gapinside" '(ascii unicode)
              (find-charset-region (point-min) (point-max))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (string ?a #xE9 ?b)))
  (egr--check "charsetrope-unibyte" '(ascii eight-bit)
              (find-charset-region (point-min) (point-max))))

(with-temp-buffer
  (let ((i 0))
    (while (< i 1000)
      (insert (string ?a #xE9 ?b #x20AC ?c))
      (setq i (1+ i))))
  (egr--check "charsetrope-large" '(ascii unicode)
              (find-charset-region (point-min) (point-max))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
