;;; side_table_read_bench.el --- text-property reads: table vs intervals  -*- lexical-binding: t; -*-
;;
;; Same-session A/B for the read API over the parser-side syntax table
;; (WORKER_VM.md sections 15 and 16).  Two buffers hold identical text
;; and identical carried syntax properties: one keeps them in the
;; parser-side table, the other in a real interval tree (the same
;; entries applied with NO-FAST).  Both run in the same session, so the
;; comparison is not distorted by the 1.5-2x host drift recorded in
;; WORKER_VM.md section 11.6.
;;
;; Four reads are timed, each as a whole-buffer sweep:
;;
;;   get     get-text-property at every position, twice
;;           (syntax-table and syntax-multiline)
;;   walk    next-single-property-change run by run, reading the value
;;           at each run start (the old capture loop)
;;   back    previous-single-property-change run by run from the end
;;   any     text-property-any for a value that never occurs, i.e. the
;;           worst case that visits every run
;;
;; Runs under --batch; it reports time, not a pass/fail gate.
;; Correctness is the ERT test
;; `buffer-snapshot-apply-syntax-properties-read-api-matches-intervals',
;; which compares every read at every position against the interval
;; tree.
;;
;; Env: ST_LINES (default 20000), ST_ROUNDS (default 5), ST_LOG.
;;
;;   emacs -Q --batch -l bench/worker_vm/side_table_read_bench.el

;;; Code:

(require 'cl-lib)

(defconst st--lines (string-to-number (or (getenv "ST_LINES") "20000")))
(defconst st--rounds (string-to-number (or (getenv "ST_ROUNDS") "5")))
(defconst st--log (or (getenv "ST_LOG") "/tmp/wvm_side_table_read.log"))

(defun st--emit (fmt &rest args)
  (let ((row (apply #'format fmt args)))
    (princ row)
    (terpri)
    (with-temp-buffer
      (insert row "\n")
      (append-to-file (point-min) (point-max) st--log))))

(defun st--build-heavy (n)
  "Text with many constructs that `elisp-mode-syntax-propertize' marks."
  (dotimes (i n)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun st--collect ()
  "Collect before a timed run so the other buffer's allocation debt
does not land inside this measurement (MPS collects lazily)."
  (if (fboundp 'igc--collect)
      (igc--collect)
    (garbage-collect)))

(defun st--ms (fn)
  (st--collect)
  (let ((t0 (float-time)))
    (funcall fn)
    (* 1000.0 (- (float-time) t0))))

(defun st--paired (tag round fn-table fn-tree)
  "Run FN-TABLE and FN-TREE, alternating order by ROUND, and report both."
  (if (= 0 (% round 2))
      (let ((table (st--ms fn-table))
	    (tree (st--ms fn-tree)))
	(st--emit "%s %d table_ms %.3f tree_ms %.3f ratio %.2f"
		  tag round table tree (/ tree table)))
    (let ((tree (st--ms fn-tree))
	  (table (st--ms fn-table)))
      (st--emit "%s %d table_ms %.3f tree_ms %.3f ratio %.2f"
		tag round table tree (/ tree table)))))

(defun st--get-all (buf prop)
  "Call `get-text-property' at every position of BUF; return the count
of non-nil values, so the loop cannot be optimised away."
  (with-current-buffer buf
    (let ((pos (point-min)) (end (point-max)) (n 0))
      (while (< pos end)
	(when (get-text-property pos prop)
	  (setq n (1+ n)))
	(setq pos (1+ pos)))
      n)))

(defun st--walk-forward (buf prop)
  "Walk BUF with `next-single-property-change', reading each run start."
  (with-current-buffer buf
    (let ((pos (point-min)) (end (point-max)) (n 0))
      (while (< pos end)
	(let ((next (or (next-single-property-change pos prop nil end) end)))
	  (when (get-text-property pos prop)
	    (setq n (1+ n)))
	  (setq pos (max (1+ pos) next))))
      n)))

(defun st--walk-backward (buf prop)
  "Walk BUF with `previous-single-property-change', reading each run start."
  (with-current-buffer buf
    (let ((pos (point-max)) (beg (point-min)) (n 0))
      (while (> pos beg)
	(let ((prev (or (previous-single-property-change pos prop nil beg) beg)))
	  (when (get-text-property prev prop)
	    (setq n (1+ n)))
	  (setq pos (min (1- pos) prev))))
      n)))

(defun st--any-whole (buf prop value)
  "Worst-case `text-property-any' over the whole of BUF."
  (with-current-buffer buf
    (text-property-any (point-min) (point-max) prop value)))

(with-temp-buffer
  (emacs-lisp-mode)
  (st--build-heavy st--lines)
  ;; Propertize exactly as redisplay would before taking the snapshot.
  (car (syntax-ppss (point-max)))
  (let* ((snapshot (buffer-snapshot))
	 (text (buffer-substring-no-properties (point-min) (point-max)))
	 (carrier (buffer-snapshot-syntax-properties snapshot))
	 (props (plist-get carrier :properties))
	 (table-buf (generate-new-buffer " *st-table*"))
	 (tree-buf (generate-new-buffer " *st-tree*"))
	 (absent (list 'no-such-syntax-value)))
    (unwind-protect
	(progn
	  (with-current-buffer table-buf
	    (emacs-lisp-mode)
	    (insert text)
	    (buffer-snapshot--apply-syntax-properties props 0 nil))
	  (with-current-buffer tree-buf
	    (emacs-lisp-mode)
	    (insert text)
	    (buffer-snapshot--apply-syntax-properties props 0 t))
	  (st--emit "lines %d chars %d entries %d table_export %d"
		    st--lines (length text) (length props)
		    (length (with-current-buffer table-buf
			      (buffer-snapshot--syntax-properties))))
	  (dotimes (round st--rounds)
	    (st--paired "get" round
			(lambda ()
			  (+ (st--get-all table-buf 'syntax-table)
			     (st--get-all table-buf 'syntax-multiline)))
			(lambda ()
			  (+ (st--get-all tree-buf 'syntax-table)
			     (st--get-all tree-buf 'syntax-multiline))))
	    (st--paired "walk" round
			(lambda () (st--walk-forward table-buf 'syntax-table))
			(lambda () (st--walk-forward tree-buf 'syntax-table)))
	    (st--paired "back" round
			(lambda () (st--walk-backward table-buf 'syntax-table))
			(lambda () (st--walk-backward tree-buf 'syntax-table)))
	    (st--paired "any" round
			(lambda () (st--any-whole table-buf 'syntax-table absent))
			(lambda () (st--any-whole tree-buf 'syntax-table absent)))))
      (kill-buffer table-buf)
      (kill-buffer tree-buf)))
  (st--emit "done"))

;;; side_table_read_bench.el ends here
