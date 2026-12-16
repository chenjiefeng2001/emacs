;;; egwalk_findnewlinerope.el --- find_newline dumb loops via leaf segments -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 366 (M1 wiring).
;; find_newline's dumb loops (search.c, cached
;; scan) now memchr/memrchr within rope-leaf
;; segments when the mirror is current (gap loops
;; remain as fallback otherwise);
;; cache consult and know_region_cache calls are
;; unchanged in shape.  Bench: forward-line /
;; line-number-at-pos / count-lines / cache-check
;; values probed pre-change, with cache on and off
;; (off forces the dumb loops), gap-inside, long
;; multi-leaf lines, narrowing.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--case (name setup thunk expected)
  (with-temp-buffer
    (funcall setup)
    (when (> (buffer-size) 0)
      (crdt--rope-char-at 0))
    (egr--check name expected (funcall thunk))))

;; Fresh-buffer cases exercise the gap fallback (mirror
;; not built; find_newline must not force a build).
(with-temp-buffer
  (insert "one\ntwo\nthree\nfour")
  (goto-char 1)
  (egr--check "findnewlinerope-fresh-fwd" '(0 9 3)
              (list (forward-line 2) (point) (line-number-at-pos))))
(with-temp-buffer
  (insert "one\ntwo\nthree\nfour")
  (goto-char (point-max))
  (egr--check "findnewlinerope-fresh-back" '(0 5 2)
              (list (forward-line -2) (point) (line-number-at-pos))))

(egr--case "findnewlinerope-fwd2"
           (lambda () (insert "one\ntwo\nthree\nfour") (goto-char 1))
           (lambda () (list (forward-line 2) (point) (line-number-at-pos)))
           '(0 9 3))
(egr--case "findnewlinerope-fwdover"
           (lambda () (insert "one\ntwo\n") (goto-char 1))
           (lambda () (list (forward-line 99) (point))) '(97 9))
(egr--case "findnewlinerope-back2"
           (lambda () (insert "one\ntwo\nthree\nfour") (goto-char (point-max)))
           (lambda () (list (forward-line -2) (point) (line-number-at-pos)))
           '(0 5 2))
(egr--case "findnewlinerope-countlines"
           (lambda () (insert "one\ntwo\nthree\nfour"))
           (lambda () (count-lines (point-min) (point-max))) 4)
(egr--case "findnewlinerope-lineno-mid"
           (lambda () (insert "one\ntwo\nthree\nfour") (goto-char 7))
           (lambda () (line-number-at-pos)) 2)
(egr--case "findnewlinerope-nocache-fwd"
           (lambda () (setq cache-long-scans nil)
             (insert "one\ntwo\nthree\nfour") (goto-char 1))
           (lambda () (list (forward-line 3) (point))) '(0 15))
(egr--case "findnewlinerope-nocache-back"
           (lambda () (setq cache-long-scans nil)
             (insert "one\ntwo\nthree\nfour") (goto-char (point-max)))
           (lambda () (list (forward-line -2) (point) (line-number-at-pos)))
           '(0 5 2))
(egr--case "findnewlinerope-gapinside"
           (lambda () (insert "one\ntwo\nthree\nfour") (goto-char 6))
           (lambda () (list (forward-line 1) (point) (line-number-at-pos)))
           '(0 9 3))
(egr--case "findnewlinerope-longline"
           (lambda () (setq cache-long-scans nil)
             (insert (make-string 5000 ?a) "\n" "b") (goto-char 1))
           (lambda () (list (forward-line 1) (point) (line-number-at-pos)))
           '(0 5002 2))
(egr--case "findnewlinerope-longline-back"
           (lambda () (setq cache-long-scans nil)
             (insert (make-string 5000 ?a) "\n" "b") (goto-char (point-max)))
           (lambda () (list (forward-line -1) (point) (line-number-at-pos)))
           '(0 1 1))
(egr--case "findnewlinerope-narrow"
           (lambda () (insert "z\none\ntwo\nthree\nz")
             (narrow-to-region 3 12) (goto-char (point-min)))
           (lambda () (list (forward-line 1) (point) (line-number-at-pos)))
           '(0 7 2))
(egr--case "findnewlinerope-emptylines"
           (lambda () (setq cache-long-scans nil) (insert "\n\n\n") (goto-char 1))
           (lambda () (list (forward-line 2) (point))) '(0 3))
(egr--case "findnewlinerope-nonewline"
           (lambda () (setq cache-long-scans nil) (insert "abc") (goto-char 1))
           (lambda () (list (forward-line 1) (point) (line-number-at-pos)))
           '(0 4 1))
(egr--case "findnewlinerope-cachecheck-backbuilt"
           (lambda () (setq cache-long-scans t)
             (insert "one\ntwo\nthree\nfour\n")
             (goto-char (point-max)) (forward-line -3))
           (lambda () (newline-cache-check))
           [[4 8 14 19] [4 8 14 19]])

(with-temp-buffer
  ;; Mirror built while narrowed empty at end (nil root),
  ;; then widened: sync must rebuild by size validation.
  (insert "abc\ndef\n")
  (narrow-to-region (point-max) (point-max))
  (search-forward "a" nil t)
  (widen)
  (goto-char (point-min))
  (egr--check "findnewlinerope-narrowbuild-fwd" '(0 5)
              (list (forward-line 1) (point)))
  (goto-char (point-max))
  (egr--check "findnewlinerope-narrowbuild-back" '(0 5)
              (list (forward-line -1) (point))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
