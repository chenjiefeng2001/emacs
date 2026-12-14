;;; egwalk_bcloop.el --- bytecode loop/call costs -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 173.  Cost inputs for a bytecode-
;; fiber design (sections 147/157/166/171): interpreted
;; vs byte-compiled loop iteration, and per-call funcall
;; cost in both modes.  A bytecode fiber switch must be
;; paid from this budget: ordinary bytecode between
;; switches costs ~loop rates below; the switch itself
;; (save/restore evaluator state) is what remains to
;; engineer.  2M iterations per variant, two rounds.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--n (string-to-number (or (getenv "CRDT_N") "2000000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bc--time (label thunk expected)
  (let ((t0 (float-time)))
    (egr--check (format "bc-%s-result" label) expected (funcall thunk))
    (princ (format "CRDT|bcloop-%s|iters=%d|us-per=%.3f|bad=%d\n"
                   label egr--n
                   (* 1000000.0 (/ (- (float-time) t0) egr--n))
                   egr--bad))))

;; Interpreted loop (eval'd from this file's load).
(bc--time "interp-loop"
          (lambda ()
            (let ((i 0))
              (while (< i egr--n) (setq i (1+ i)))
              i))
          egr--n)
;; Byte-compiled loop.
(let ((fn (byte-compile (lambda ()
                          (let ((i 0))
                            (while (< i egr--n) (setq i (1+ i)))
                            i)))))
  (bc--time "compiled-loop" fn egr--n))
;; Interpreted funcall per iteration.
(bc--time "interp-funcall"
          (lambda ()
            (let ((f (lambda (x) (1+ x))) (acc 0))
              (dotimes (_ egr--n) (setq acc (funcall f acc)))
              acc))
          egr--n)
;; Byte-compiled funcall per iteration.
(let ((fn (byte-compile (lambda ()
                          (let ((f (lambda (x) (1+ x))) (acc 0))
                            (dotimes (_ egr--n) (setq acc (funcall f acc)))
                            acc)))))
  (bc--time "compiled-funcall" fn egr--n))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
