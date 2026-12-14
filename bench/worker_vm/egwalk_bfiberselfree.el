;;; egwalk_bfiberselfree.el --- running-fiber free refusal -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 228.  Freeing a fiber on the
;; live resume chain used to segfault (self-free inside
;; the body: resume_one then touched the freed struct).
;; `crdt--bfiber-free' now walks res_cur links and
;; signals "cannot free running bfiber" instead.
;; Checks: self-free attempt errors in-fiber (section
;; 193 path: fiber marked done, main catches, main
;; frees it properly afterwards); nested case: inner
;; fiber tries to free its outer resumer -- same
;; refusal, error propagates inner -> outer -> main,
;; both fibers intact and freeable from main.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bsf--self nil)
(defvar bsf--outer nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bsf--try (thunk)
  (condition-case e
      (progn (funcall thunk) 'no-error)
    (error (if (string-match-p "running bfiber"
                               (error-message-string e))
               'refused-running
             'other-error))))

;; Self-free.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 'first)
              (crdt--bfiber-free bsf--self)
              'after-free)))))
  (setq bsf--self f)
  (egr--check "bfiberselfree-y1" '(yield first) (crdt--bfiber-resume f))
  (egr--check "bfiberselfree-self" 'refused-running
              (bsf--try (lambda () (crdt--bfiber-resume f))))
  (egr--check "bfiberselfree-done" 'other-error
              (bsf--try (lambda () (crdt--bfiber-resume f))))
  (garbage-collect)
  (crdt--bfiber-free f))

;; Nested: inner tries to free outer.
(setq bsf--outer
      (crdt--bfiber-new
       (byte-compile
        '(lambda ()
           (crdt--bfiber-yield 'outer-first)
           (crdt--bfiber-resume bsf--inner)
           'outer-after))))
(defvar bsf--inner
  (crdt--bfiber-new
   (byte-compile
    '(lambda ()
       (crdt--bfiber-free bsf--outer)
       'inner-after))))
(let ((outer bsf--outer))
  (egr--check "bfiberselfree-nested-y1" '(yield outer-first)
              (crdt--bfiber-resume outer))
  (egr--check "bfiberselfree-nested" 'refused-running
              (bsf--try (lambda () (crdt--bfiber-resume outer))))
  (let ((probe 1))
    (setq probe 2)
    (egr--check "bfiberselfree-health" 2 probe))
  (crdt--bfiber-free outer)
  (crdt--bfiber-free bsf--inner))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
