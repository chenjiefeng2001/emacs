;;; egwalk_isoflushlive.el --- exit-flush timing boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 286/303.  Section 284's flush
;; ran at isolated-thread exit (main saw void while
;; the iso thread was alive after its load).  Section
;; 303 publishes first definitions live at the defvar
;; point and mirrors plain sets for published vars, so
;; main byte-compile now succeeds even while the iso
;; thread is still alive (sleeping), and after join.
;; Synchronization via a shared marker buffer the
;; thread writes right before sleeping.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun ifl2--try-compile (val)
  (condition-case e
      (funcall (byte-compile `(lambda () ,val)))
    (error (list (car e) (cadr e)))))

(let* ((logbuf (get-buffer-create "ifl2-log"))
       (th (make-thread
            (lambda ()
              (funcall (byte-compile '(lambda () 7)))
              (with-current-buffer logbuf
                (erase-buffer)
                (insert "loaded"))
              (sleep-for 2))
            nil nil t)))
  (let ((deadline (+ (float-time) 10)))
    (while (and (< (float-time) deadline)
                (not (with-current-buffer logbuf
                       (string-match-p "loaded" (buffer-string)))))
      (sleep-for 0.01)))
  (egr--check "isoflushlive-during" 1 (ifl2--try-compile 1))
  (thread-join th)
  (egr--check "isoflushlive-after" 1 (ifl2--try-compile 1))
  (kill-buffer logbuf))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
