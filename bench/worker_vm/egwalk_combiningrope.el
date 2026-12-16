;;; egwalk_combiningrope.el --- count_combining reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 372 (M1 wiring).
;; count_combining_before/after (insdel.c) scan the
;; buffer side over the rope mirror when it is
;; current (gap fallback otherwise).  Bench:
;; decomposed-sequence insert/delete contents and
;; mirror-vs-gap consistency probed pre-change,
;; with mirror pre-built (rope path) and fresh
;; (fallback); decode chunk-split read at 8191
;; bytes with mirror pre-built.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--rope-consistent-p ()
  (let ((i 1) (ok t))
    (while (<= i (buffer-size))
      (unless (eq (crdt--rope-char-at (1- (position-bytes i))) (char-after i))
        (setq ok nil))
      (setq i (1+ i)))
    ok))

(defun egr--build ()
  (when (> (buffer-size) 0)
    (crdt--rope-char-at 0)))

(with-temp-buffer
  (insert "e")
  (egr--build)
  (goto-char (point-max))
  (insert (string #x301))
  (egr--check "combiningrope-ins" '(101 769) (string-to-list (buffer-string)))
  (egr--check "combiningrope-ins-consist" t (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "e" (string #x301) "x")
  (egr--build)
  (goto-char 1)
  (delete-char 1)
  (egr--check "combiningrope-del" '(769 120) (string-to-list (buffer-string)))
  (egr--check "combiningrope-del-consist" t (egr--rope-consistent-p)))

(with-temp-buffer
  (insert (string #x301) "x")
  (egr--build)
  (goto-char 1)
  (insert "e")
  (egr--check "combiningrope-insbase" '(101 769 120)
              (string-to-list (buffer-string)))
  (egr--check "combiningrope-insbase-consist" t (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "e" (string #x301) "x")
  (egr--build)
  (goto-char 2)
  (delete-char 1)
  (egr--check "combiningrope-delcomb" '(101 120)
              (string-to-list (buffer-string)))
  (egr--check "combiningrope-delcomb-consist" t (egr--rope-consistent-p)))

;; Fresh-buffer fallback variants (mirror not built).
(with-temp-buffer
  (insert "e" (string #x301) "x")
  (goto-char 1)
  (delete-char 1)
  (egr--check "combiningrope-fresh-del" '(769 120)
              (string-to-list (buffer-string)))
  (egr--check "combiningrope-fresh-consist" t (egr--rope-consistent-p)))

;; Decode chunk-split: 8191 a's + é (C3 A9) + z, mirror pre-built.
(let ((file (make-temp-name "/tmp/egr-combining-")))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert (make-string 8191 ?a))
    (insert (unibyte-string #xC3 #xA9))
    (insert "z")
    (write-region (point-min) (point-max) file))
  (with-temp-buffer
    (insert "PRE")
    (egr--build)
    (goto-char (point-max))
    (insert-file-contents file)
    (egr--check "combiningrope-chunksplit-len" 8196 (buffer-size))
    (egr--check "combiningrope-chunksplit-tail" '(97 97 97 233 122)
                (string-to-list
                 (substring (buffer-string) (- (length (buffer-string)) 5))))
    (egr--check "combiningrope-chunksplit-consist" t
                (egr--rope-consistent-p)))
  (delete-file file))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
