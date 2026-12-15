;;; egwalk_bfiberthreads.el --- bfibers across plain threads -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 252.  Two plain (non-isolated)
;; threads each create and run their own bytecode
;; fiber, with sleep-for inside the bodies forcing
;; thread switches mid-segment.  This requires the
;; current-fiber pointer to be per-thread
;; (thread_state.m_bfiber_current, section 252): with
;; a single global it was overwritten across the
;; switch, corrupting both runs.  The runner function
;; itself is byte-compiled (interpreted locals showed
;; a separate cross-thread env quirk in probes; fiber
;; bodies are compiled anyway, section 226).
;; Checks: each thread's join result is exactly its
;; own tagged yield sequence plus done.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bft--run nil)
(setq bft--run
      (byte-compile
       '(lambda (tag)
          (condition-case e
              (let* ((body (byte-compile
                            `(lambda ()
                               (dotimes (i 4)
                                 (sleep-for 0.02)
                                 (crdt--bfiber-yield (list ',tag i)))
                               (list ',tag 'done))))
                     (f (crdt--bfiber-new body)) (out nil))
                (dotimes (_ 5)
                  (push (crdt--bfiber-resume f) out))
                (crdt--bfiber-free f)
                (nreverse out))
            (error (list 'err e))))))

(let ((ta (make-thread (lambda () (funcall bft--run 'A)) nil nil nil))
      (tb (make-thread (lambda () (funcall bft--run 'B)) nil nil nil)))
  (egr--check "bfiberthreads-a"
              '((yield (A 0)) (yield (A 1)) (yield (A 2)) (yield (A 3))
                (done (A done)))
              (thread-join ta))
  (egr--check "bfiberthreads-b"
              '((yield (B 0)) (yield (B 1)) (yield (B 2)) (yield (B 3))
                (done (B done)))
              (thread-join tb)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
