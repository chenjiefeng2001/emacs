;;; egwalk_bmrope.el --- boyer_moore bytepos arm via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 370 (M1 wiring).
;; boyer_moore dispatches to a bytepos arm over
;; the rope mirror when it is current (leaf-local
;; fetches); the original pointer BM remains as
;; fallback.  Bench: search results probed
;; pre-change on the pointer arm (literal finds/
;; misses, overlaps, multibyte patterns, case-fold
;; translated patterns, multi-match, inhibit-
;; changing-match-data, narrowed/gap-inside/long/
;; unibyte buffers), most with mirror built to
;; exercise the bytepos arm, two fresh fallback
;; cases, plus informational latency prints.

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

(egr--case "bmrope-fwd"
           (lambda () (insert "hello world hello") (goto-char 1))
           (lambda () (list (search-forward "world") (match-string 0)
                            (match-beginning 0) (match-end 0)))
           '(12 "world" 7 12))
(egr--case "bmrope-miss"
           (lambda () (insert "hello world") (goto-char 1))
           (lambda () (list (search-forward "xyz" nil t) (point))) '(nil 1))
(egr--case "bmrope-back"
           (lambda () (insert "hello world hello") (goto-char (point-max)))
           (lambda () (list (search-backward "hello") (match-string 0) (point)))
           '(13 "hello" 13))
(egr--case "bmrope-overlap"
           (lambda () (insert "aaaaa") (goto-char 1))
           (lambda () (search-forward "aaa")
             (list (match-beginning 0) (match-end 0)
                   (search-forward "aaa" nil t) (match-beginning 0)))
           '(1 4 nil 1))
(egr--case "bmrope-atstart"
           (lambda () (insert "abcabc") (goto-char 1))
           (lambda () (list (search-forward "abc") (match-beginning 0))) '(4 1))
(egr--case "bmrope-atend"
           (lambda () (insert "abcabc") (goto-char 1))
           (lambda () (search-forward "abc") (search-forward "abc")
             (list (match-beginning 0) (match-end 0) (point))) '(4 7 7))
(egr--case "bmrope-mbpat"
           (lambda () (insert "x" #xE9 #x20AC "y" #xE9 #x20AC "z") (goto-char 1))
           (lambda () (search-forward (string #xE9 #x20AC))
             (list (match-beginning 0) (match-end 0) (match-string 0)))
           (list 2 4 (string #xE9 #x20AC)))
(egr--case "bmrope-fold"
           (lambda () (insert "aBcDe") (goto-char 1))
           (lambda () (let ((case-fold-search t))
                        (search-forward "bcd")
                        (list (match-string 0) (match-beginning 0))))
           '("BcD" 2))
(egr--case "bmrope-foldmb"
           (lambda () (insert "x" #xC9 "y") (goto-char 1))
           (lambda () (let ((case-fold-search t))
                        (list (search-forward (string #xE9) nil t)
                              (match-string 0))))
           (list 3 (string #xC9)))
(egr--case "bmrope-count2"
           (lambda () (insert "aa aa aa aa") (goto-char 1))
           (lambda () (search-forward "aa") (search-forward "aa")
             (list (match-beginning 0) (match-end 0))) '(4 6))
(egr--case "bmrope-countback2"
           (lambda () (insert "aa aa aa aa") (goto-char (point-max)))
           (lambda () (search-backward "aa") (search-backward "aa")
             (list (match-beginning 0) (match-end 0) (point))) '(7 9 7))
(egr--case "bmrope-inhibit"
           (lambda () (insert "hello world hello") (goto-char 1))
           (lambda () (search-forward "hello")
             (let ((inhibit-changing-match-data t)
                   (before (match-data)))
               (list (search-forward "world") (point)
                     (equal (match-data) before) (match-string 0))))
           '(12 12 t "hello"))
(egr--case "bmrope-narrow"
           (lambda () (insert "zzhello worldzz")
             (narrow-to-region 3 14) (goto-char (point-min)))
           (lambda () (list (search-forward "world") (match-beginning 0)))
           '(14 9))
(egr--case "bmrope-gapinside"
           (lambda () (insert "0123456789needleXYZ") (goto-char 5))
           (lambda () (list (search-forward "needle") (match-beginning 0)))
           '(17 11))
(egr--case "bmrope-longbuf"
           (lambda () (insert (make-string 5000 ?a) "needle" (make-string 5000 ?b))
             (goto-char 1))
           (lambda () (list (search-forward "needle") (match-beginning 0)))
           '(5007 5001))
(egr--case "bmrope-unibyte"
           (lambda () (set-buffer-multibyte nil) (insert "xxneedle yy") (goto-char 1))
           (lambda () (list (search-forward "needle") (match-string 0)))
           '(9 "needle"))

;; Small-reach tail (the case that made the original arm take its
;; "hard way"): the bytepos arm has no gap discontinuity, so its fast
;; loop must already cover it (section 422).
(egr--case "bmrope-tail-fwd"
           (lambda () (insert "padding text here and more tail")
             (goto-char (- (point-max) 8)))
           (lambda () (let ((case-fold-search t))
                        (list (search-forward "TAIL" nil t)
                              (match-beginning 0) (match-end 0))))
           '(32 28 32))
(egr--case "bmrope-tail-mb"
           (lambda () (insert "x y z padding " (string #xC9) " end")
             (goto-char (- (point-max) 4)))
           (lambda () (let ((case-fold-search t))
                        (search-forward (string #xE9) nil t)))
           nil)
(egr--case "bmrope-tail-back"
           (lambda () (insert "head abcdef tail") (goto-char 8))
           (lambda () (list (search-backward "he" nil t) (match-beginning 0)))
           '(1 1))

;; Fresh-buffer fallback cases (mirror not built).
(with-temp-buffer
  (insert "hello world hello")
  (goto-char 1)
  (egr--check "bmrope-fresh-fwd" '(12 "world" 7 12)
              (list (search-forward "world") (match-string 0)
                    (match-beginning 0) (match-end 0))))
(with-temp-buffer
  (insert "hello world hello")
  (goto-char (point-max))
  (egr--check "bmrope-fresh-back" '(13 "hello" 13)
              (list (search-backward "hello") (match-string 0) (point))))

;; Informational latency: literal near end of 1MB buffer.
(let ((text (concat (make-string 1000000 ?a) "needle")))
  (with-temp-buffer
    (insert text)
    (goto-char 1)
    (let ((t0 (float-time)))
      (search-forward "needle")
      (princ (format "CRDT|bmrope|lat-fresh=%.4f\n" (- (float-time) t0)))))
  (with-temp-buffer
    (insert text)
    (crdt--rope-char-at 0)
    (goto-char 1)
    (let ((t0 (float-time)))
      (search-forward "needle")
      (princ (format "CRDT|bmrope|lat-built=%.4f\n" (- (float-time) t0))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
