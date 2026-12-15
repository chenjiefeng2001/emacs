;;; egwalk_isoflushlive.el --- exit-flush timing boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 286.  Section 284's flush runs
;; at isolated-thread exit: while the iso thread is
;; still alive (sleeping after its byte-compile load),
;; the main VM still sees byte-compile-current-file
;; as void; after thread-join (thread exited, flush
;; ran) main byte-compile succeeds.  Synchronization
;; via a shared marker buffer the thread writes right
;; before sleeping.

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
  (egr--check "isoflushlive-during"
              '(void-variable byte-compile-current-file)
              (ifl2--try-compile 1))
  (thread-join th)
  (egr--check "isoflushlive-after" 1 (ifl2--try-compile 1))
  (kill-buffer logbuf))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
