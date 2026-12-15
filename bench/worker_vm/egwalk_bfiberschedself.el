;;; egwalk_bfiberschedself.el --- scheduler self-inclusion -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 262.  A fiber body scheduling
;; a vector containing itself: the scheduler's first
;; resume of the running fiber hits the section 234
;; chain check and signals "bfiber already running",
;; propagating out of the nested schedule to the
;; body's condition-case; the other vector member
;; never runs under the scheduler and resumes cleanly
;; by hand afterwards.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bss--self nil)
(defvar bss--other nil)
(defvar bss--msg nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bss--other-body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 'other-first)
      'other-done)))

(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 'first)
              (let ((caught nil))
                (condition-case e
                    (crdt--bfiber-schedule
                     (vector bss--self bss--other) 1)
                  (error (setq caught (car e)
                               bss--msg (error-message-string e))))
                (crdt--bfiber-yield
                 (list 'caught caught
                       (if (string-match-p "already running" bss--msg)
                           t nil)))
                'self-done))))))
  (setq bss--self f
        bss--other (crdt--bfiber-new bss--other-body))
  (egr--check "bfiberschedself-y1" '(yield first) (crdt--bfiber-resume f))
  (egr--check "bfiberschedself-y2" '(yield (caught error t))
              (crdt--bfiber-resume f))
  (egr--check "bfiberschedself-d" '(done self-done)
              (crdt--bfiber-resume f))
  (egr--check "bfiberschedself-other" '(yield other-first)
              (crdt--bfiber-resume bss--other))
  (crdt--bfiber-free f)
  (crdt--bfiber-free bss--other))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
