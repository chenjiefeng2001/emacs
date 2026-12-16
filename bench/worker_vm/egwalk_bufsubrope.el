;;; egwalk_bufsubrope.el --- buffer-substring via live rope mirror -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 357 (M1 wiring).
;; make_buffer_string_both (editfns.c) copies out of
;; the rope mirror when it is already built and
;; current; otherwise the gap memcpy remains (no
;; forced build on the hottest substring path).
;; Bench: values probed pre-change on both paths
;; (fresh buffer fallback, built mirror, edits after
;; build, gap-inside large buffer, text properties,
;; unibyte bytes, narrowed region, empty buffer).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--build ()
  (when (> (buffer-size) 0)
    (crdt--rope-char-at 0)))

(with-temp-buffer
  (insert "hello world")
  (egr--check "bufsubrope-fresh-sub" "ello" (buffer-substring 2 6))
  (egr--check "bufsubrope-fresh-rev" "ello" (buffer-substring 6 2))
  (egr--check "bufsubrope-fresh-whole" "hello world" (buffer-string))
  (egr--build)
  (egr--check "bufsubrope-built-sub" "ello" (buffer-substring 2 6))
  (egr--check "bufsubrope-built-whole" "hello world" (buffer-string))
  (insert "!")
  (egr--check "bufsubrope-edited-sub" "ello" (buffer-substring 2 6))
  (egr--check "bufsubrope-edited-whole" "hello world!" (buffer-string))
  (delete-region 2 6)
  (egr--check "bufsubrope-deleted" "h world!" (buffer-string)))

(with-temp-buffer
  (insert (apply #'concat (make-list 500 "abcdefghij")))
  (goto-char 2500)
  (egr--build)
  (let ((s (buffer-substring 100 4900)))
    (egr--check "bufsubrope-large-len" 4800 (length s))
    (egr--check "bufsubrope-large-head" "jabcdefghi" (substring s 0 10))
    (egr--check "bufsubrope-large-eq"
                (substring (apply #'concat (make-list 500 "abcdefghij")) 99 4899)
                s)))

(with-temp-buffer
  (insert "hello")
  (put-text-property 1 4 'face 'bold)
  (egr--build)
  (let ((s (buffer-substring 1 5)))
    (egr--check "bufsubrope-props-str" "hell" (substring s 0 4))
    (egr--check "bufsubrope-props-face0" 'bold (get-text-property 0 'face s))
    (egr--check "bufsubrope-props-face4" nil (get-text-property 4 'face s))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "a" (string #xE9) "z")))
  (egr--check "bufsubrope-uni-fresh"
              (string-as-unibyte (concat "a" (string #xE9) "z"))
              (buffer-string))
  (egr--build)
  (egr--check "bufsubrope-uni-built"
              (string-as-unibyte (concat "a" (string #xE9) "z"))
              (buffer-string))
  (egr--check "bufsubrope-uni-sub" (string-as-unibyte (string #xE9))
              (buffer-substring 2 4)))

(with-temp-buffer
  (insert "xxhelloxx")
  (narrow-to-region 3 8)
  (egr--check "bufsubrope-narrow-fresh" "hello" (buffer-string))
  (egr--build)
  (egr--check "bufsubrope-narrow-built" "hello" (buffer-string))
  (egr--check "bufsubrope-narrow-sub" "ell" (buffer-substring 4 7)))

(with-temp-buffer
  (egr--check "bufsubrope-empty" "" (buffer-string))
  (egr--check "bufsubrope-empty-sub" "" (buffer-substring 1 1)))

(defun egr--rope-consistent-p ()
  (let ((i 0) (ok t))
    (while (< i (buffer-size))
      (unless (eq (crdt--rope-char-at i) (char-after (1+ i)))
        (setq ok nil))
      (setq i (1+ i)))
    ok))

;; Section 357 fix cases: in-place writers (subst-char,
;; casify) invalidate the mirror after their final
;; signal, so buffer-string stays gap-correct and the
;; rebuilt mirror matches char-after everywhere.
(with-temp-buffer
  (insert "ABC\nDEF\n")
  (subst-char-in-region (point-min) (point-max) ?\n ?\r)
  (egr--check "bufsubrope-subst-midbuild" "ABC\rDEF\r" (buffer-string))
  (egr--check "bufsubrope-subst-midbuild-consistent" t
              (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "ABC\nDEF\n")
  (crdt--rope-char-at 0)
  (subst-char-in-region (point-min) (point-max) ?\n ?\r)
  (egr--check "bufsubrope-subst-prebuilt" "ABC\rDEF\r" (buffer-string))
  (egr--check "bufsubrope-subst-prebuilt-consistent" t
              (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "abc def\n")
  (crdt--rope-char-at 0)
  (upcase-region (point-min) (point-max))
  (egr--check "bufsubrope-casify-prebuilt" "ABC DEF\n" (buffer-string))
  (egr--check "bufsubrope-casify-prebuilt-consistent" t
              (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "abc def\n")
  (upcase-region (point-min) (point-max))
  (egr--check "bufsubrope-casify-midbuild" "ABC DEF\n" (buffer-string))
  (egr--check "bufsubrope-casify-midbuild-consistent" t
              (egr--rope-consistent-p)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abc\n")
  (crdt--rope-char-at 0)
  (upcase-region (point-min) (point-max))
  (egr--check "bufsubrope-casify-unibyte" "ABC\n" (buffer-string))
  (egr--check "bufsubrope-casify-unibyte-consistent" t
              (egr--rope-consistent-p)))

(with-temp-buffer
  (insert "abcabc")
  (crdt--rope-char-at 0)
  (let ((tab (make-char-table 'translation-table)))
    (set-char-table-range tab ?a ?A)
    (translate-region (point-min) (point-max) tab))
  (egr--check "bufsubrope-translate" "AbcAbc" (buffer-string))
  (egr--check "bufsubrope-translate-consistent" t
              (egr--rope-consistent-p)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
