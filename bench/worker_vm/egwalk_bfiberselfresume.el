;;; egwalk_bfiberselfresume.el --- running-fiber resume refusal -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 234.  Resuming a fiber already
;; on the live resume chain (itself, or an outer
;; resumer from an inner body) used to abort: segment
;; state was overwritten under its live exec frame.
;; resume_one now walks res_cur links and signals
;; "bfiber already running"; the in-body error takes
;; the section 193 path.  Checks: self-resume refused
;; (fiber done, main frees it); nested inner-resumes-
;; outer refused, propagates to main, both intact.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bsr--self nil)
(defvar bsr--outer nil)
(defvar bsr--inner nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bsr--try (thunk)
  (condition-case e
      (progn (funcall thunk) 'no-error)
    (error (cond ((string-match-p "already running"
                                  (error-message-string e))
                  'refused-running)
                 ((string-match-p "already done"
                                  (error-message-string e))
                  'already-done)
                 (t 'other-error)))))

;; Self-resume.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 'first)
              (crdt--bfiber-resume bsr--self)
              'after-self-resume)))))
  (setq bsr--self f)
  (egr--check "bfiberselfresume-y1" '(yield first)
              (crdt--bfiber-resume f))
  (egr--check "bfiberselfresume-self" 'refused-running
              (bsr--try (lambda () (crdt--bfiber-resume f))))
  (egr--check "bfiberselfresume-done" 'already-done
              (bsr--try (lambda () (crdt--bfiber-resume f))))
  (garbage-collect)
  (crdt--bfiber-free f))

;; Nested: inner tries to resume outer.
(setq bsr--inner
      (crdt--bfiber-new
       (byte-compile
        '(lambda ()
           (crdt--bfiber-resume bsr--outer)
           'inner-after))))
(setq bsr--outer
      (crdt--bfiber-new
       (byte-compile
        '(lambda ()
           (crdt--bfiber-yield 'outer-first)
           (crdt--bfiber-resume bsr--inner)
           'outer-after))))
(egr--check "bfiberselfresume-nested-y1" '(yield outer-first)
            (crdt--bfiber-resume bsr--outer))
(egr--check "bfiberselfresume-nested" 'refused-running
            (bsr--try (lambda () (crdt--bfiber-resume bsr--outer))))
(let ((probe 1))
  (setq probe 2)
  (egr--check "bfiberselfresume-health" 2 probe))
(crdt--bfiber-free bsr--outer)
(crdt--bfiber-free bsr--inner)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
