;;; egwalk_isoflusherr.el --- flush on iso thread error exit -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 290.  Section 284's exit flush
;; also runs when the isolated thread dies by an
;; uncaught error (finalize -> vm_remove_thread):
;; a variable first defvar'd in the thread is bound
;; in main after join, with the thread's value.
;; (Threads cannot be killed in Emacs -- no
;; delete-thread -- so error exit and normal exit,
;; section 284, are the two flush triggers.)

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let ((th (make-thread
           (lambda ()
             (defvar fle-var 42)
             (signal 'error nil))
           nil nil t)))
  (thread-join th))

(egr--check "isoflusherr-val" 42 fle-var)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
