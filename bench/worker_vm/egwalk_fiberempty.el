;;; egwalk_fiberempty.el --- empty-step scheduler cost -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 166.  Section 141 attributed the
;; C scheduler's small deficit to the public Ffuncall
;; wrapper (backtrace record + maybe_gc per step) vs the
;; bytecode FUNCALL path.  Isolate it: empty while-loop
;; generators (section 147 shape, ~2.2 us/step via Elisp
;; iter-next), 8 fibers x 20000 yields, stepped by the
;; Elisp scheduler and by crdt--fiber-schedule (C).
;; No work per step, so any delta is dispatch+schedule.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--steps (string-to-number (or (getenv "CRDT_STEPS") "20000")))
(defvar egr--fibers-n (string-to-number (or (getenv "CRDT_FILES") "8")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun fe--make-fibers ()
  (let ((v (make-vector egr--fibers-n nil)))
    (dotimes (f egr--fibers-n)
      (aset v f
            (funcall (iter-lambda ()
                       (let ((i 0))
                         (while (< i egr--steps)
                           (iter-yield i)
                           (setq i (1+ i)))
                         'done)))))
    v))

;; Elisp scheduler, quantum 1000.
(let* ((fibers (fe--make-fibers))
       (remaining egr--fibers-n)
       (t0 (float-time)))
  (while (> remaining 0)
    (dotimes (f egr--fibers-n)
      (condition-case nil
          (dotimes (_ 1000) (iter-next (aref fibers f)))
        (iter-end-of-sequence (setq remaining (1- remaining))))))
  (princ (format "CRDT|fiberempty-elisp|steps=%d|fibers=%d|us-per=%.3f|bad=%d\n"
                 egr--steps egr--fibers-n
                 (/ (* 1000000.0 (- (float-time) t0))
                    (* egr--steps egr--fibers-n))
                 egr--bad)))
;; C scheduler, quantum 1000.
(let* ((fibers (fe--make-fibers))
       (t0 (float-time))
       (res (crdt--fiber-schedule fibers 1000))
       (ms (* 1000.0 (- (float-time) t0))))
  (egr--check "fe-cfiber-results" t
              (cl-every (lambda (v) (eq v 'done)) (append res nil)))
  (princ (format "CRDT|fiberempty-c|steps=%d|fibers=%d|us-per=%.3f|bad=%d\n"
                 egr--steps egr--fibers-n
                 (/ (* 1000.0 ms) (* egr--steps egr--fibers-n))
                 egr--bad)))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
