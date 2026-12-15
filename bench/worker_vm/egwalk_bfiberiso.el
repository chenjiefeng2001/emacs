;;; egwalk_bfiberiso.el --- bfibers inside isolated VMs -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 248.  Bytecode fibers compose
;; with isolated-VM threads: a fiber created and run
;; inside an iso thread completes there (result via
;; thread-join's return value), and a fiber created
;; and suspended inside an iso thread resumes cleanly
;; in the main thread afterwards (fiber segment state
;; is VM-agnostic; resume swaps against the resuming
;; thread's segments).  Bodies are compiled in main
;; before thread creation (section 241 load order).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bfi--body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 1)
      (crdt--bfiber-yield 2)
      'xvm-done)))

;; A: create + complete inside the iso thread.
(let ((th (make-thread
           (lambda ()
             (let ((f (crdt--bfiber-new bfi--body)))
               (prog1 (list (crdt--bfiber-resume f)
                            (crdt--bfiber-resume f)
                            (crdt--bfiber-resume f))
                 (crdt--bfiber-free f))))
           nil nil t)))
  (egr--check "bfiberiso-internal"
              '((yield 1) (yield 2) (done xvm-done))
              (thread-join th)))

;; B: create + suspend inside iso thread, resume in main.
(let ((idx nil))
  (let ((th (make-thread
             (lambda ()
               (let ((f (crdt--bfiber-new bfi--body)))
                 (crdt--bfiber-resume f)
                 f))
             nil nil t)))
    (setq idx (thread-join th)))
  (egr--check "bfiberiso-cross-y2" '(yield 2) (crdt--bfiber-resume idx))
  (egr--check "bfiberiso-cross-d" '(done xvm-done)
              (crdt--bfiber-resume idx))
  (crdt--bfiber-free idx))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
