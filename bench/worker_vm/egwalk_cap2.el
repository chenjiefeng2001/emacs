;;; egwalk_cap2.el --- capability gates on raw publish paths  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 95.  Closes the section 94 bypass:
;; `set-buffer-published-snapshot' (raw root setter) and
;; `buffer-snapshot-replace' (branch construction) now also
;; require the `publish' capability.  With caps nil both work
;; (all prior benches unaffected); with publish absent both
;; deny with the recorded root intact; with publish present
;; both work while `deliver' (pdeliver) stays denied.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cap2--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "cap2-main"))
       (texts nil) (pairs nil))
  (dotimes (i egr--lines)
    (let ((tx (format "/* line %d */\n" i)))
      (push tx texts)
      (push (vector (cons "base" i) tx) pairs)))
  (setq texts (nreverse texts) pairs (nreverse pairs))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx texts) (insert tx))
    (setq buffer-undo-list nil))
  (let* ((snap (buffer-snapshot buf))
         (branch (buffer-snapshot-fork snap))
         (op1 (vector "A" 0 (list (cons "A" 0)) 'ins 0 "x\n")))
    ;; Unrestricted baseline.
    (egr--check "cap2-setter-default" 'ok
                (cap2--try (lambda () (set-buffer-published-snapshot buf branch))))
    (egr--check "cap2-replace-default" 'ok
                (cap2--try (lambda ()
                             (buffer-snapshot-replace branch 0 0 "y\n"))))
    ;; Deliver-only VM: raw publish paths denied, root intact.
    (setq crdt-vm-capabilities '((deliver . t)))
    (egr--check "cap2-setter-denied" 'error
                (cap2--try (lambda ()
                             (set-buffer-published-snapshot buf snap))))
    (egr--check "cap2-setter-root-intact" t
                (eq branch (buffer-published-snapshot buf)))
    (egr--check "cap2-replace-denied" 'error
                (cap2--try (lambda ()
                             (buffer-snapshot-replace branch 0 0 "z\n"))))
    (egr--check "cap2-publish-edits-denied" 'error
                (cap2--try (lambda ()
                             (buffer-publish-edits buf nil 'main))))
    (egr--check "cap2-deliver-allowed" 'ok
                (cap2--try (lambda ()
                             (crdt--pdeliver snap pairs (list op1) (list op1) 200))))
    ;; Publish-only VM: raw paths open, deliver denied.
    (setq crdt-vm-capabilities '((publish . t)))
    (egr--check "cap2-setter-allowed" 'ok
                (cap2--try (lambda ()
                             (set-buffer-published-snapshot
                              buf snap (buffer-published-snapshot buf)))))
    (egr--check "cap2-replace-allowed" 'ok
                (cap2--try (lambda ()
                             (buffer-snapshot-replace branch 0 0 "z\n"))))
    (egr--check "cap2-deliver-denied" 'error
                (cap2--try (lambda ()
                             (crdt--pdeliver snap pairs (list op1) (list op1) 200))))
    (setq crdt-vm-capabilities nil)
    (princ (format "CRDT|cap2|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
