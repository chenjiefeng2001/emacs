;;; egwalk_isofirstload.el --- iso-VM first-load boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 241/284.  First-loading a
;; library inside an isolated VM: plain defvars record
;; per-VM overrides, leaving shared cells unbound --
;; main byte-compile used to signal void-variable
;; byte-compile-current-file.  Section 284 flushes
;; first definitions into the shared cells at iso
;; thread exit, so both load orders now work.
;; One scenario per process (library load state is
;; process-global), selected by SCEN env.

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
      (egr--check "isofirstload-main-after-iso" 1 (ifl--try-compile 1)))
  (progn
    (egr--check "isofirstload-main-first-ok" 1 (ifl--try-compile 1))
    (egr--check "isofirstload-iso-after-main" 7 (ifl--iso-compile 7))
    (egr--check "isofirstload-main-again-ok" 1 (ifl--try-compile 1))))

(princ (format "CRDT|isofirstload|scen=%s|bad=%d\n" ifl--scen egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
