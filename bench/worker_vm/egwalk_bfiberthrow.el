;;; egwalk_bfiberthrow.el --- throw across resume boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 282.  A throw from inside a
;; fiber body targeting a catch in the *resumer*
;; does not cross the segment boundary: the fiber's
;; handler chain contains no such catch, so the throw
;; becomes a no-catch error, taken by the section 193
;; recovery (fiber done, segments restored) and
;; signaled in the resumer, whose catch does not
;; intercept errors.  Main catches no-catch; fiber
;; is done; main healthy afterwards.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 'first)
              (throw 'outer-tag 'thrown-val)
              'unreached)))))
  (egr--check "bfiberthrow-y1" '(yield first) (crdt--bfiber-resume f))
  (let ((result
         (catch 'outer-tag
           (condition-case e
               (list 'returned (crdt--bfiber-resume f))
             (error (list 'caught (car e)))))))
    (egr--check "bfiberthrow-nocatch" '(caught no-catch) result))
  (egr--check "bfiberthrow-done" 'other-error
              (condition-case nil
                  (progn (crdt--bfiber-resume f) 'no-error)
                (error 'other-error)))
  (let ((probe 1))
    (setq probe 2)
    (egr--check "bfiberthrow-health" 2 probe))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
