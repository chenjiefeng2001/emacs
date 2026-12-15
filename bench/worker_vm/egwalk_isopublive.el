;;; egwalk_isopublive.el --- live first-definition publication -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 303.  A plain variable first
;; defvar'd (or defconst'd) inside an isolated thread
;; is published into the shared cell at the definition
;; point, and later plain sets in that thread mirror
;; live.  The same publication happens at a plain set
;; whose shared cell is still unbound (defcustom and
;; setq-first variables).  A variable already bound in
;; main stays isolated (iso setq invisible).
;; Marker-buffer synchronization throughout.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar pre303-var 1)

(let* ((logbuf (get-buffer-create "pub303-log"))
       (th (make-thread
            (lambda ()
              (defvar pub303-var 42)
              (defconst pub303-const 7)
              (setq pre303-var 2)
              (setq fresh303-var 5)
              (with-current-buffer logbuf
                (erase-buffer)
                (insert "defined"))
              (while (not (with-current-buffer logbuf
                            (string-match-p "go" (buffer-string))))
                (sleep-for 0.005))
              (setq pub303-var 44)
              (with-current-buffer logbuf
                (erase-buffer)
                (insert "set44"))
              (sleep-for 0.3))
            nil nil t))
       (wait-for (lambda (txt)
                   (let ((deadline (+ (float-time) 10)))
                     (while (and (< (float-time) deadline)
                                 (not (with-current-buffer logbuf
                                        (string-match-p
                                         txt (buffer-string)))))
                       (sleep-for 0.005))))))
  (funcall wait-for "defined")
  (egr--check "isopublive-defvar" 42 pub303-var)
  (egr--check "isopublive-defconst" 7 pub303-const)
  (egr--check "isopublive-prebound" 1 pre303-var)
  (egr--check "isopublive-fresh-live" 5 fresh303-var)
  (setq pub303-var 99)
  (egr--check "isopublive-main-set" 99 pub303-var)
  (with-current-buffer logbuf
    (erase-buffer)
    (insert "go"))
  (funcall wait-for "set44")
  (egr--check "isopublive-mirror" 44 pub303-var)
  (thread-join th)
  (egr--check "isopublive-final" 44 pub303-var)
  (egr--check "isopublive-prebound-after" 1 pre303-var)
  (egr--check "isopublive-fresh-after" 5 fresh303-var)
  (kill-buffer logbuf))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
