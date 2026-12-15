;;; egwalk_isofirstload.el --- iso-VM first-load boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 241.  First-loading a library
;; inside an isolated VM does not propagate its
;; defvars back to the main VM: byte-compiling first
;; inside the child works there, but the next
;; main-thread byte-compile signals void-variable
;; byte-compile-current-file (the defvar registered
;; only in the child's per-VM symbol-value cache,
;; cloned at VM creation; sections 131/160).  Loading
;; in main first (SCEN=main-first) makes both orders
;; work.  One scenario per process (library load state
;; is process-global), selected by SCEN env.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar ifl--scen (or (getenv "SCEN") "iso-first"))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun ifl--try-compile (val)
  (condition-case e
      (funcall (byte-compile `(lambda () ,val)))
    (error (list (car e) (cadr e)))))

(defun ifl--iso-compile (val)
  (let ((result nil))
    (let ((th (make-thread
               (lambda () (setq result (ifl--try-compile val)))
               nil nil t)))
      (thread-join th)
      result)))

(if (string= ifl--scen "iso-first")
    (progn
      (egr--check "isofirstload-iso-ok" 7 (ifl--iso-compile 7))
      (egr--check "isofirstload-main-void"
                  '(void-variable byte-compile-current-file)
                  (ifl--try-compile 1)))
  (progn
    (egr--check "isofirstload-main-first-ok" 1 (ifl--try-compile 1))
    (egr--check "isofirstload-iso-after-main" 7 (ifl--iso-compile 7))
    (egr--check "isofirstload-main-again-ok" 1 (ifl--try-compile 1))))

(princ (format "CRDT|isofirstload|scen=%s|bad=%d\n" ifl--scen egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
