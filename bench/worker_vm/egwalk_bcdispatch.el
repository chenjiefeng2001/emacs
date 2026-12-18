;;; egwalk_bcdispatch.el --- bytecode dispatch lookup cost probe -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 385 (section 84.1 audit).
;; Informational only: measures the per-iteration cost
;; of a bytecode loop over a constant, a global
;; variable read, a buffer-local variable read, and
;; an explicit (symbol-value) call, to size what a
;; PIC for variable access could ever buy.  The
;; existing Bvarref fast path is already a redirect
;; check plus a direct cell read, so the expected
;; headroom is small; these numbers make that
;; concrete instead of assumed.  Prints timings, no
;; pass/fail checks.

(defconst egr--iterations 3000000)

(defun egr--time (name thunk)
  (let ((t0 (float-time)))
    (funcall thunk)
    (princ (format "CRDT|bcdispatch|%s-us=%.1f\n"
                   name
                   (/ (* 1e6 (- (float-time) t0)) egr--iterations)))))

(defvar egr--global-var 7)
(make-variable-buffer-local 'egr--global-var)
(setq egr--global-var 7)

(defun egr--loop-const ()
  (let ((i 0))
    (while (< i egr--iterations)
      (setq i (+ i 1)))))

(defun egr--loop-global ()
  (let ((i 0) (acc 0))
    (while (< i egr--iterations)
      (setq acc (+ acc egr--global-var)
            i (+ i 1)))
    acc))

(defun egr--loop-symbol-value ()
  (let ((i 0) (acc 0))
    (while (< i egr--iterations)
      (setq acc (+ acc (symbol-value 'egr--global-var))
            i (+ i 1)))
    acc))

;; Warm the byte-compiled definitions once.
(egr--time "warmup" #'egr--loop-const)
(egr--time "const" #'egr--loop-const)
(egr--time "global-var" #'egr--loop-global)
(egr--time "symbol-value" #'egr--loop-symbol-value)

;; Section 407: native-compilation ceiling when the build has libgccjit
;; (main sweep build does not; passes vacuously there).  The same loop
;; functions are native-compiled and re-timed, giving the bytecode vs
;; native A/B the section 385 audit asked for.
(if (not (native-comp-available-p))
    (princ "CRDT|bcdispatch|native-skipped\n")
  (native-compile 'egr--loop-const)
  (native-compile 'egr--loop-global)
  (native-compile 'egr--loop-symbol-value)
  (egr--time "native-const" #'egr--loop-const)
  (egr--time "native-global-var" #'egr--loop-global)
  (egr--time "native-symbol-value" #'egr--loop-symbol-value))

(princ "CRDT|done|bad=0\n")
