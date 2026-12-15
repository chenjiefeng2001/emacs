;;; egwalk_dosrope.el --- DOS EOL decode reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 313 (M1 wiring).  decode_eol's
;; Qdos loop (coding.c) now reads characters from the
;; rope mirror (rope_char_at_byte_and_len) while CR
;; deletions still go through del_range_2.  Bench:
;; utf-8-dos decode of CRLF text (multibyte buffer,
;; stray CR kept, unibyte buffer), a 500-line region,
;; and decode-coding-string (heap destination path,
;; unchanged) sanity.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert (string-as-unibyte
           (string ?a ?\r ?\n ?b #xE9 ?\r ?\n #x3BB ?\r ?\n)))
  (decode-coding-region (point-min) (point-max) 'utf-8-dos)
  (egr--check "dosrope-mb" (string ?a ?\n ?b #xE9 ?\n #x3BB ?\n)
              (buffer-string)))

(with-temp-buffer
  (insert (string-as-unibyte (string ?a ?\r ?b ?\r ?\n ?c ?\r)))
  (decode-coding-region (point-min) (point-max) 'utf-8-dos)
  (egr--check "dosrope-stray-cr" (string ?a ?\r ?b ?\n ?c ?\r)
              (buffer-string)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (string ?a ?\r ?\n ?b ?\r ?\n)))
  (decode-coding-region (point-min) (point-max) 'utf-8-dos)
  (egr--check "dosrope-unibyte" (string-as-unibyte (string ?a ?\n ?b ?\n))
              (buffer-string)))

(with-temp-buffer
  (let ((i 0)
        (expected ""))
    (while (< i 500)
      (insert (string-as-unibyte (string ?x #xE9 ?\r ?\n)))
      (setq expected (concat expected (string ?x #xE9 ?\n)))
      (setq i (1+ i)))
    (decode-coding-region (point-min) (point-max) 'utf-8-dos)
    (egr--check "dosrope-large" expected (buffer-string))))

(egr--check "dosrope-string" (string ?a ?\n ?b ?\n)
            (decode-coding-string
             (string-as-unibyte (string ?a ?\r ?\n ?b ?\r ?\n))
             'utf-8-dos))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
