;;; egwalk_mirrorgate.el --- mirror gate: detect, repair, abort -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 415, rope-primary form (section S4.1).
;; `crdt--mirror-corrupt' inflates the current buffer's derived
;; length counters (z/z_byte) without changing the authoritative
;; rope.  Two modes are checked:
;;
;;   repair (in-process): with crdt-mirror-check and
;;     crdt-mirror-repair both set, the next sync detects the
;;     mismatch, repairs the counters from the rope and increments
;;     crdt-mirror-repairs -- the buffer and the mirror stay exactly
;;     equal afterwards;
;;   abort (subprocess): with repair off, the same sequence aborts
;;     Emacs (the gate must not be silently defeatable), asserted via
;;     a nonzero child exit.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;;;; Repair mode (in-process).

(setq crdt-mirror-check t crdt-mirror-repair t)
(let ((base (crdt-mirror-repairs)))
  (with-temp-buffer
    (insert "abcdef")
    (buffer-snapshot)              ; build the mirror
    (egr--check "mirrorgate-corrupt" t (crdt--mirror-corrupt))
    (insert "X")                   ; splice runs the gate
    (egr--check "mirrorgate-repaired" 1
                (- (crdt-mirror-repairs) base))
    (egr--check "mirrorgate-buffer" "abcdefX" (buffer-string))
    (egr--check "mirrorgate-mirror" "abcdefX"
                (buffer-snapshot-text (buffer-snapshot)))
    ;; Subsequent edits stay exact (no poisoning).
    (insert "Y")
    (egr--check "mirrorgate-after" "abcdefXY"
                (buffer-snapshot-text (buffer-snapshot)))))
(setq crdt-mirror-check nil crdt-mirror-repair nil)

;;;; Abort mode (subprocess: an abort would kill this Emacs).

(let* ((emacs (expand-file-name invocation-name invocation-directory))
       (code "(with-temp-buffer (insert \"abcdef\") (buffer-snapshot) \
(setq crdt-mirror-check t) (crdt--mirror-corrupt) (insert \"X\") (princ \"survived\"))")
       (status (call-process emacs nil nil nil "--batch" "--eval" code)))
  ;; A signal death reports a string, a failed exit a nonzero number.
  (egr--check "mirrorgate-aborts" t
              (if (numberp status) (not (zerop status)) t))
  (princ (format "CRDT|mirrorgate|abort-status=%S\n" status)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
