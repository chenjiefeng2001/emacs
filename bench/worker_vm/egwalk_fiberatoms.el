;;; egwalk_fiberatoms.el --- CPS atom cost slope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 157.  Section 147 attributed
;; work-bearing fiber step overhead to CPS state
;; transitions (~per atom between yields).  Test
;; directly: generators with K trivial `(setq x (1+ x))'
;; atoms per yield segment, K = 0/1/2/4/8/16, stepped
;; 20000 times each.  Slope = per-atom CPS cost;
;; intercept = bare yield + loop cost.  Final counter
;; values asserted exact.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--steps (string-to-number (or (getenv "CRDT_STEPS") "20000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defmacro fa--gen (k)
  "Generator yielding K setq-atoms per step, K a literal."
  `(funcall (iter-lambda ()
              (let ((x 0))
                (dotimes (_ egr--steps)
                  ,@(make-list k '(setq x (1+ x)))
                  (iter-yield x))
                x))))

(defun fa--run (label iter k)
  (let ((t0 (float-time)) (n 0) (last nil))
    (condition-case e
        (while t (setq last (iter-next iter)) (setq n (1+ n)))
      (iter-end-of-sequence nil))
    (egr--check (format "fa-%s-count" label) egr--steps n)
    (egr--check (format "fa-%s-final" label) (* k egr--steps) last)
    (princ (format "CRDT|fiberatoms|k=%d|steps=%d|us-per=%.3f|bad=%d\n"
                   k egr--steps (/ (* 1000000.0 (- (float-time) t0))
                                   egr--steps)
                   egr--bad))))

(fa--run "k0" (fa--gen 0) 0)
(fa--run "k1" (fa--gen 1) 1)
(fa--run "k2" (fa--gen 2) 2)
(fa--run "k4" (fa--gen 4) 4)
(fa--run "k8" (fa--gen 8) 8)
(fa--run "k16" (fa--gen 16) 16)
(princ (format "CRDT|done|bad=%d\n" egr--bad))
