;;; egwalk_bfiberevaldepth.el --- bfiber eval-depth restore -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 215/216.  Suspended fibers must not
;; hold the resumer's lisp_eval_depth budget: bc-to-bc
;; calls increment it (bytecode.c Bcalln) and Breturn
;; decrements, but a suspend returns from exec without
;; Breturn, so without the depth_delta save/restore a
;; deep suspended fiber leaks its depth into main
;; (scratch probe: cumulative leaks hit max depth at
;; the 512-live tier).  Checks: four fibers suspended
;; at recursion depth 300 each, then main recurses
;; 1000 deep successfully; completing the fibers
;; (second resume to done) also restores depth.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bed--deep-fn nil)
(setq bed--deep-fn
      (byte-compile
       '(lambda (n)
          (if (zerop n)
              (progn (crdt--bfiber-yield 'bottom) 0)
            (+ 1 (funcall bed--deep-fn (1- n)))))))
(fset 'bed--deep-fn bed--deep-fn)

(defvar bed--count-fn nil)
(setq bed--count-fn
      (byte-compile
       '(lambda (n)
          (if (zerop n)
              0
            (+ 1 (bed--count-down (1- n)))))))
(fset 'bed--count-down bed--count-fn)

(let ((fibers nil))
  (dotimes (_ 4)
    (push (crdt--bfiber-new
           (byte-compile
            '(lambda () (bed--deep-fn 300))))
          fibers))
  (dolist (f fibers)
    (egr--check "bfiberevaldepth-suspend" '(yield bottom)
                (crdt--bfiber-resume f)))
  (let ((r (condition-case nil
               (bed--count-down 1000)
             (error 'depth-error))))
    (egr--check "bfiberevaldepth-main-deep" 1000 r))
  (dolist (f fibers)
    (egr--check "bfiberevaldepth-done" '(done 300)
                (crdt--bfiber-resume f)))
  (dolist (f fibers) (crdt--bfiber-free f)))

(let ((r (condition-case nil
             (bed--count-down 1000)
           (error 'depth-error))))
  (egr--check "bfiberevaldepth-after-done" 1000 r))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
