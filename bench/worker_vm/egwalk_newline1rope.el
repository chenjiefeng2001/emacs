;;; egwalk_newline1rope.el --- find_newline1 leaf-segment scan -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 364 (M1 wiring).
;; find_newline1 (search.c) now scans by rope-leaf
;; segments when the mirror is current (memchr
;; within the current leaf; gap loop fallback)
;; instead of gap-ceiling segments.  Bench:
;; newline-cache-check results probed pre-change —
;; the second vector is built by find_newline1
;; direct scans and must match the cached vector
;; and the probed positions exactly (small/large/
;; unibyte/multibyte/narrowed/no-newline buffers,
;; no-cache and empty cases).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--vec2 (positions)
  (let ((v (apply #'vector positions)))
    (vector v (copy-sequence v))))

(with-temp-buffer
  (insert "one\ntwo\nthree\nfour\n")
  (egr--check "newline1rope-nocache" nil (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "one\ntwo\nthree\nfour\n")
  (goto-char (point-max))
  (forward-line -3)
  (crdt--rope-char-at 0)
  (egr--check "newline1rope-small" (egr--vec2 '(4 8 14 19))
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert (apply #'concat (make-list 200 "line\n")))
  (goto-char (point-min))
  (forward-line 199)
  (crdt--rope-char-at 0)
  (let ((v (newline-cache-check))
        (expected (make-vector 200 0))
        (i 0))
    (while (< i 200)
      (aset expected i (* 5 (1+ i)))
      (setq i (1+ i)))
    (egr--check "newline1rope-large-cachevec" expected (aref v 0))
    (egr--check "newline1rope-large-directvec" expected (aref v 1))))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "a\nb\nc")
  (goto-char (point-max))
  (forward-line -2)
  (egr--check "newline1rope-nonl-end" (egr--vec2 '(2 4))
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "\n\n\n")
  (goto-char (point-max))
  (forward-line -2)
  (egr--check "newline1rope-emptylines" (egr--vec2 '(1 2 3))
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "abc")
  (goto-char (point-max))
  (forward-line -1)
  (egr--check "newline1rope-nonl" (vector [] [])
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "caf" #xE9 "\n" #x20AC "x\n")
  (goto-char (point-max))
  (forward-line -1)
  (crdt--rope-char-at 0)
  (egr--check "newline1rope-mb" (egr--vec2 '(5 8))
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (insert "a\nb\nc")
  (narrow-to-region 1 4)
  (goto-char (point-max))
  (forward-line -1)
  (egr--check "newline1rope-narrow" (egr--vec2 '(2))
              (newline-cache-check)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (setq cache-long-scans t)
  (insert "a\nbb\nccc\n")
  (goto-char (point-max))
  (forward-line -2)
  (egr--check "newline1rope-unibyte" (egr--vec2 '(2 5 9))
              (newline-cache-check)))

(with-temp-buffer
  (setq cache-long-scans t)
  (egr--check "newline1rope-empty" nil (newline-cache-check)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
