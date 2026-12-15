;;; egwalk_bfiberxerr.el --- cross-VM bfiber error recovery -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 250.  Uncaught fiber errors
;; recover (section 193) regardless of which VM
;; created vs resumed the fiber:
;;   A: iso thread creates + suspends; main resumes
;;      and the signal propagates to main's handler,
;;      fiber done, main frees it;
;;   B: main creates + suspends; iso thread resumes
;;      and signals -- its handler restores to the iso
;;      segment and re-signals to the thread's own
;;      condition-case (result via thread-join);
;;      fiber done, main frees it afterwards.
;; Bodies compiled in main first (section 241).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")

(defvar bfx--body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 'first)
      (signal 'bfiber-err nil)
      'unreached)))

(defun bfx--try (thunk)
  (condition-case e
      (progn (funcall thunk) 'no-error)
    (bfiber-err 'caught-bfiber)
    (error 'other-error)))

;; A: create+suspend in iso, error in main.
(let ((idx nil))
  (let ((th (make-thread
             (lambda ()
               (let ((f (crdt--bfiber-new bfx--body)))
                 (crdt--bfiber-resume f)
                 f))
             nil nil t)))
    (setq idx (thread-join th)))
  (egr--check "bfiberxerr-a-main" 'caught-bfiber
              (bfx--try (lambda () (crdt--bfiber-resume idx))))
  (egr--check "bfiberxerr-a-done" 'other-error
              (bfx--try (lambda () (crdt--bfiber-resume idx))))
  (crdt--bfiber-free idx))

;; B: create+suspend in main, error in iso thread.
(let ((f (crdt--bfiber-new bfx--body)))
  (egr--check "bfiberxerr-b-y1" '(yield first) (crdt--bfiber-resume f))
  (let ((th (make-thread
             (lambda () (bfx--try (lambda () (crdt--bfiber-resume f))))
             nil nil t)))
    (egr--check "bfiberxerr-b-iso" 'caught-bfiber (thread-join th)))
  (egr--check "bfiberxerr-b-done" 'other-error
              (bfx--try (lambda () (crdt--bfiber-resume f))))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
