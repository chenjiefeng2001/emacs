;;; bulk_transfer_bench.el --- old vs new syntax-property carry  -*- lexical-binding: t; -*-
;;
;; Same-process A/B for the Worker-VM syntax-property carry
;; (WORKER_VM.md sections 13 and 15).  It measures three pairs:
;;
;;   capture  C tree walk vs the original Lisp walker
;;            (`get-text-property' + `next-single-property-change')
;;   apply    public apply (parser-side table) vs the original
;;            per-range `add-text-properties' loop
;;   table    C table install vs the C range-by-range apply, on
;;            identical zero-property buffers
;;
;; Every pair runs on the same buffer in the same session, so the
;; comparison is not distorted by the 1.5-2x host drift recorded in
;; WORKER_VM.md section 11.6.
;;
;; Runs under --batch; it reports time, not a pass/fail gate.  Correctness
;; is checked separately by carry_props_check.el.
;;
;; Env: BT_LINES (default 20000), BT_ROUNDS (default 5), BT_LOG.
;;
;;   emacs -Q --batch -l bench/worker_vm/bulk_transfer_bench.el

;;; Code:

(require 'cl-lib)

(defconst bt--lines (string-to-number (or (getenv "BT_LINES") "20000")))
(defconst bt--rounds (string-to-number (or (getenv "BT_ROUNDS") "5")))
(defconst bt--log (or (getenv "BT_LOG") "/tmp/wvm_bulk_transfer.log"))

(defun bt--emit (fmt &rest args)
  (let ((row (apply #'format fmt args)))
    (princ row)
    (terpri)
    (with-temp-buffer
      (insert row "\n")
      (append-to-file (point-min) (point-max) bt--log))))

(defun bt--build-heavy (n)
  "Text with many constructs that `elisp-mode-syntax-propertize' marks."
  (dotimes (i n)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun bt--old-capture (snapshot)
  "The pre-C capture: walk both properties with Lisp text-property primitives."
  (with-current-buffer (buffer-snapshot-buffer snapshot)
    (save-restriction
      (widen)
      (let ((properties nil)
	    (end (point-max)))
	(dolist (property '(syntax-table syntax-multiline))
	  (let ((pos (point-min)))
	    (while (< pos end)
	      (let ((value (get-text-property pos property))
		    (next (next-single-property-change pos property nil end)))
		(when value
		  (push (list pos next property value) properties))
		(setq pos (max (1+ pos) next))))))
	(nreverse properties)))))

(defun bt--old-apply (properties)
  "The pre-C apply: one `add-text-properties' call per captured range."
  (dolist (p properties)
    (add-text-properties (nth 0 p) (nth 1 p)
			 (list (nth 2 p) (nth 3 p))))
  (setq-local parse-sexp-lookup-properties t)
  (setq-local syntax-propertize-function nil)
  (setq-local syntax-propertize--done (point-max)))

(defun bt--collect ()
  "Collect before a timed run so the other implementation's allocation
debt does not land inside this measurement (MPS collects lazily)."
  (if (fboundp 'igc--collect)
      (igc--collect)
    (garbage-collect)))

(defun bt--ms (fn)
  (bt--collect)
  (let ((t0 (float-time)))
    (funcall fn)
    (* 1000.0 (- (float-time) t0))))

(defun bt--paired (tag round fn-new fn-old)
  "Run FN-NEW and FN-OLD, alternating order by ROUND, and report both."
  (if (= 0 (% round 2))
      (let ((new (bt--ms fn-new))
	    (old (bt--ms fn-old)))
	(bt--emit "%s %d new_ms %.3f old_ms %.3f ratio %.2f"
		  tag round new old (/ old new)))
    (let ((old (bt--ms fn-old))
	  (new (bt--ms fn-new)))
      (bt--emit "%s %d new_ms %.3f old_ms %.3f ratio %.2f"
		tag round new old (/ old new)))))

(with-temp-buffer
  (emacs-lisp-mode)
  (bt--build-heavy bt--lines)
  ;; Propertize exactly as redisplay would before taking the snapshot.
  (car (syntax-ppss (point-max)))
  (let* ((snapshot (buffer-snapshot))
	 (text (buffer-substring-no-properties (point-min) (point-max)))
	 (new-carrier (buffer-snapshot-syntax-properties snapshot))
	 (new-props (plist-get new-carrier :properties))
	 (old-props (bt--old-capture snapshot)))
    (bt--emit "lines %d chars %d new_count %d old_count %d"
	      bt--lines (length text) (length new-props) (length old-props))
    (dotimes (round bt--rounds)
      (bt--paired "capture" round
		  (lambda () (buffer-snapshot-syntax-properties snapshot))
		  (lambda () (bt--old-capture snapshot)))
      (let ((b-new (generate-new-buffer " *bt-new*"))
	    (b-old (generate-new-buffer " *bt-old*"))
	    (b-table (generate-new-buffer " *bt-table*"))
	    (b-range (generate-new-buffer " *bt-range*")))
	(unwind-protect
	    (progn
	      (with-current-buffer b-new
		(emacs-lisp-mode)
		(insert text))
	      (with-current-buffer b-old
		(emacs-lisp-mode)
		(insert text))
	      (with-current-buffer b-table
		(emacs-lisp-mode)
		(insert text))
	      (with-current-buffer b-range
		(emacs-lisp-mode)
		(insert text))
	      (bt--paired "apply" round
			  (lambda ()
			    (with-current-buffer b-new
			      (buffer-snapshot-apply-syntax-properties
			       new-carrier)))
			  (lambda ()
			    (with-current-buffer b-old
			      (bt--old-apply old-props))))
	      ;; C table install (new) against C range-by-range apply
	      ;; (old), on identical zero-property buffers.
	      (bt--paired "table" round
			  (lambda ()
			    (with-current-buffer b-table
			      (buffer-snapshot--apply-syntax-properties
			       new-props 0 nil)))
			  (lambda ()
			    (with-current-buffer b-range
			      (buffer-snapshot--apply-syntax-properties
			       new-props 0 t)))))
	  (kill-buffer b-new)
	  (kill-buffer b-old)
	  (kill-buffer b-table)
	  (kill-buffer b-range)))))
  (bt--emit "done"))

;;; bulk_transfer_bench.el ends here
