;;; egwalk_bfibernest.el --- nested bytecode fibers -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 189.  A bytecode fiber creates
;; and resumes another bytecode fiber inside its own
;; segment (section 179 step 3).  Interleaving yields
;; exact sequences; inner freed by the outer body,
;; outer freed by main after done, GC between resumes.
;; Creation inside a fiber byte-compiles the inner body
;; (deep specpdl use), which grows the outer segment's
;; specpdl array -- the section 189 grow hook keeps its
;; GC root registration valid across the realloc.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((outer-body
        (byte-compile
         '(lambda ()
            (let ((inner (crdt--bfiber-new
                          (byte-compile
                           '(lambda ()
                              (dotimes (i 3)
                                (crdt--bfiber-yield (* i 10)))
                              'inner-done)))))
              (dotimes (k 3)
                (crdt--bfiber-yield (list k (crdt--bfiber-resume inner))))
              (crdt--bfiber-resume inner)
              (crdt--bfiber-free inner)
              'outer-done))))
       (outer (crdt--bfiber-new outer-body))
       (seq nil))
  (dotimes (_ 4)
    (push (crdt--bfiber-resume outer) seq)
    (garbage-collect))
  (setq seq (nreverse seq))
  (egr--check "bfibernest-seq"
              '((yield (0 (yield 0)))
                (yield (1 (yield 10)))
                (yield (2 (yield 20)))
                (done outer-done))
              seq)
  (crdt--bfiber-free outer)
  (princ (format "CRDT|bfibernest|bad=%d\n" egr--bad))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
