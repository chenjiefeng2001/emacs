;;; egwalk_isolocvar.el --- localized var cross-VM first load -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 288.  Companion to sections
;; 241/284: a buffer-localized variable first defined
;; inside an isolated thread needs no flush -- its
;; default lives in the shared defcell and its
;; buffer-local binding in the shared *scratch*
;; buffer's alist.  Checks: iso thread defvars 42,
;; makes it buffer-local, setq 43 in *scratch*;
;; after join, main reads 43 in *scratch* and the
;; default 42 in a fresh temp buffer.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let ((th (make-thread
           (lambda ()
             (defvar xlv-var 42)
             (make-variable-buffer-local 'xlv-var)
             (setq xlv-var 43)
             (list 'iso-scratch xlv-var (buffer-name (current-buffer))))
           nil nil t)))
  (egr--check "isolocvar-iso" '(iso-scratch 43 "*scratch*")
              (thread-join th)))

(egr--check "isolocvar-main-scratch" 43 xlv-var)
(with-temp-buffer
  (egr--check "isolocvar-main-other" 42 xlv-var))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
