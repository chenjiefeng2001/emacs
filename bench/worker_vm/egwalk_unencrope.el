;;; egwalk_unencrope.el --- unencodable-char-position via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 353 (M1 wiring).
;; Funencodable_char_position's buffer branch walks
;; a copy-out of the region span
;; (buffer_rope_substring_bytes) instead of
;; CHAR_POS_ADDR over the gap; the
;; charset_map_loaded recompute refreshes from the
;; copy.  Bench: positions probed pre-change
;; (latin-1/utf-8/ascii, count args incl. 0 quirk,
;; subrange, empty, gap-inside, string controls,
;; ascii/unibyte early returns, large region).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "caf" #xE9 " " #x20AC "x\n")
  (egr--check "unencrope-latin1" 6
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1))
  (egr--check "unencrope-utf8" nil
              (unencodable-char-position (point-min) (point-max) 'utf-8))
  (egr--check "unencrope-ascii" 4
              (unencodable-char-position (point-min) (point-max) 'ascii))
  (egr--check "unencrope-asciicount" '(4 6)
              (unencodable-char-position (point-min) (point-max) 'ascii 3))
  (egr--check "unencrope-count0" '(6)
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1 0))
  (egr--check "unencrope-sub" 6
              (unencodable-char-position 5 8 'iso-latin-1))
  (egr--check "unencrope-empty" nil
              (unencodable-char-position 2 2 'iso-latin-1))
  (goto-char 4)
  (egr--check "unencrope-gapinside" 6
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1))
  (egr--check "unencrope-str" 4
              (unencodable-char-position 0 5 'iso-latin-1 nil
                                         (concat "caf" (string #xE9 #x20AC))))
  (egr--check "unencrope-strcount" '(3 4)
              (unencodable-char-position 0 5 'ascii 3
                                         (concat "caf" (string #xE9 #x20AC)))))

(with-temp-buffer
  (insert "plain ascii\n")
  (egr--check "unencrope-asciitext" nil
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "caf" (string #xE9) "\n")))
  (egr--check "unencrope-unibyte" nil
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1)))

(with-temp-buffer
  (let ((i 0))
    (while (< i 500)
      (insert "a" #xE9 " " #x20AC "b")
      (setq i (1+ i))))
  (egr--check "unencrope-large3" '(4 9 14)
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1 3))
  (egr--check "unencrope-largeascii2" '(2 4)
              (unencodable-char-position (point-min) (point-max) 'ascii 2)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
