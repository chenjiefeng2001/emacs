;;; egwalk_bfibercap.el --- bfiber registry cap scaling -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 213/218/219.  Registry capacity
;; audit: the bfiber registry is a flat array (64 slots
;; until section 219 raised it to 512); every live fiber
;; registers its 512K-word bc stack arena
;; (BC_STACK_SIZE) as an MPS root, so forced-GC cost
;; should scale with live fibers.  Measures per tier
;; (1/8/32/64/256/512 live fibers): cumulative create
;; time and mean forced-GC time over 5 collections
;; (warmup GC untimed).  Plus: the 513rd creation
;; signals an error, and a 500-cycle create/resume/free
;; churn timing.
;; Bodies are started once per tier before the GC
;; measurement (one resume touches the first frames),
;; so the scan runs over faulted-in arena pages.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bfc--body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 1)
      'done)))

(defun bfc--gc-mean-ms ()
  (garbage-collect)
  (let ((t0 (float-time)))
    (dotimes (_ 5) (garbage-collect))
    (* 1000.0 (/ (- (float-time) t0) 5))))

(dolist (k '(1 8 32 64 256 512))
  (let ((idx (make-vector k nil))
        (t0 (float-time)))
    (dotimes (i k) (aset idx i (crdt--bfiber-new bfc--body)))
    (let ((create-ms (* 1000.0 (- (float-time) t0))))
      (dotimes (i k) (crdt--bfiber-resume (aref idx i)))
      (let ((gc-ms (bfc--gc-mean-ms)))
        (princ (format "CRDT|bfibercap|live=%d|create-ms=%.3f|gc-ms=%.3f|bad=%d\n"
                       k create-ms gc-ms egr--bad)))
      (dotimes (i k) (crdt--bfiber-free (aref idx i))))))

;; 513th live fiber must signal.
(let ((idx (make-vector 512 nil)) (caught nil))
  (dotimes (i 512) (aset idx i (crdt--bfiber-new bfc--body)))
  (condition-case nil
      (crdt--bfiber-new bfc--body)
    (error (setq caught t)))
  (egr--check "bfibercap-overflow" t caught)
  (princ (format "CRDT|bfibercap-overflow|caught=%S|bad=%d\n" caught egr--bad))
  (dotimes (i 512) (crdt--bfiber-free (aref idx i))))

;; Churn: create/resume-to-done/free cycles.
(let ((t0 (float-time)))
  (dotimes (_ 500)
    (let ((f (crdt--bfiber-new bfc--body)))
      (crdt--bfiber-resume f)
      (crdt--bfiber-resume f)
      (crdt--bfiber-free f)))
  (princ (format "CRDT|bfibercap-churn|cycles=500|ms=%.3f|bad=%d\n"
                 (* 1000.0 (- (float-time) t0)) egr--bad)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
