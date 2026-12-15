;;; egwalk_bfiberschedup.el --- scheduler duplicate index -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 256.  Duplicate fiber indexes
;; in one schedule vector: the scheduler tracks done
;; per *position*, so when the shared fiber completes
;; at its first position, the second position's next
;; resume signals "bfiber already done" mid-schedule
;; and propagates (steps already taken are retained).
;; Also: empty vector returns immediately; huge
;; quantum completes in one round.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bsd--steps 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bsd--body
  (byte-compile
   '(lambda ()
      (dotimes (_ 3)
        (setq bsd--steps (1+ bsd--steps))
        (crdt--bfiber-yield bsd--steps))
      'fin)))

;; Duplicate index: completes at position 1 (second slot
;; runs segments 3+done after slot 0 ran 1-2), then slot 0
;; errors on its next round.
(let* ((f (crdt--bfiber-new bsd--body))
       (err (progn
              (setq bsd--steps 0)
              (condition-case e
                  (progn (crdt--bfiber-schedule (vector f f) 2) 'no-error)
                (error (error-message-string e))))))
  (egr--check "bfiberschedup-dup-msg" t
              (and (string-match-p "bfiber already done" err) t))
  (egr--check "bfiberschedup-dup-steps" 3 bsd--steps)
  (crdt--bfiber-free f))

;; Empty vector returns empty immediately.
(egr--check "bfiberschedup-empty" [] (crdt--bfiber-schedule [] 5))

;; Huge quantum completes in one round.
(let* ((f (crdt--bfiber-new bsd--body))
       (res (crdt--bfiber-schedule (vector f) 1000000)))
  (egr--check "bfiberschedup-huge-q" [fin] res)
  (crdt--bfiber-free f))

;; Scheduler usable after the duplicate error above.
(let* ((f (crdt--bfiber-new bsd--body))
       (res (crdt--bfiber-schedule (vector f) 2)))
  (egr--check "bfiberschedup-after" [fin] res)
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
