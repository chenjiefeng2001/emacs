;;; egwalk_bfiberxthread.el --- cross-thread same-fiber refusal -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 254.  While thread A is
;; mid-segment inside a fiber (sleeping in the body),
;; thread B (main) must not resume or free that same
;; fiber: running_thread (section 252) refuses both
;; with "already running" / "cannot free running",
;; while A's own run completes undisturbed when it
;; wakes.  Synchronization: A sets bfx--inside right
;; before its second resume; main polls the flag,
;; attempts resume + free (both refused), then joins
;; A and finishes the fiber itself.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bfx--inside nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bfx--try (thunk)
  (condition-case e
      (progn (funcall thunk) 'no-error)
    (error (cond ((string-match-p "already running"
                                  (error-message-string e))
                  'refused-running)
                 ((string-match-p "cannot free running"
                                  (error-message-string e))
                  'refused-free)
                 (t 'other-error)))))

(defvar bfx--body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 'first)
      (sleep-for 0.5)
      (crdt--bfiber-yield 'second)
      'xthread-done)))

(let* ((f (crdt--bfiber-new bfx--body))
       (th (make-thread
            (lambda ()
              (crdt--bfiber-resume f)
              (setq bfx--inside t)
              (list (crdt--bfiber-resume f)
                    (crdt--bfiber-resume f)))
            nil nil nil)))
  (while (and (not bfx--inside) (thread-live-p th))
    (sleep-for 0.005))
  (egr--check "bfiberxthread-resume-refused" 'refused-running
              (bfx--try (lambda () (crdt--bfiber-resume f))))
  (egr--check "bfiberxthread-free-refused" 'refused-free
              (bfx--try (lambda () (crdt--bfiber-free f))))
  (egr--check "bfiberxthread-owner-finishes"
              '((yield second) (done xthread-done))
              (thread-join th))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
