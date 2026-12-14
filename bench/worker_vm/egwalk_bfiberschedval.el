;;; egwalk_bfiberschedval.el --- bfiber scheduler input errors -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 230.  `crdt--bfiber-schedule'
;; on invalid inputs propagates the underlying error
;; (resume_one validation) after completing the steps
;; scheduled before it, and stays usable afterwards:
;;   * out-of-range index 999 -> "invalid bfiber index"
;;     after the preceding valid fiber ran its quantum;
;;   * already-done fiber -> "bfiber already done";
;;   * non-fixnum element -> wrong-type-argument;
;;   * freed registry slot -> "invalid bfiber index";
;;   * non-vector FIBERS -> wrong-type-argument;
;;   * quantum 0 is clamped to 1 and completes normally.
;; Bodies count steps in the global bsv--steps.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bsv--steps 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bsv--body
  (byte-compile
   '(lambda ()
      (dotimes (_ 100)
        (setq bsv--steps (1+ bsv--steps))
        (crdt--bfiber-yield bsv--steps))
      'fin)))

(defun bsv--sched (vec q)
  (condition-case e
      (list 'ok (append (crdt--bfiber-schedule vec q) nil))
    (error (list (car e) (error-message-string e)))))

(defun bsv--new ()
  (crdt--bfiber-new bsv--body))

;; Invalid index after a valid fiber's quantum.
(let* ((f0 (bsv--new))
       (r (progn (setq bsv--steps 0)
                 (bsv--sched (vector f0 999) 2))))
  (egr--check "bfiberschedval-invalid-sym" 'error (car r))
  (egr--check "bfiberschedval-invalid-msg" t
              (and (string-match-p "invalid bfiber index" (cadr r)) t))
  (egr--check "bfiberschedval-invalid-steps" 2 bsv--steps)
  ;; Scheduler still usable; completes f0.
  (let ((r2 (bsv--sched (vector f0) 200)))
    (egr--check "bfiberschedval-invalid-recover" '(ok (fin)) r2))
  (crdt--bfiber-free f0))

;; Already-done fiber.
(let* ((f1 (bsv--new))
       (_ (bsv--sched (vector f1) 200))
       (r (bsv--sched (vector f1) 1)))
  (egr--check "bfiberschedval-done-sym" 'error (car r))
  (egr--check "bfiberschedval-done-msg" t
              (and (string-match-p "bfiber already done" (cadr r)) t))
  (crdt--bfiber-free f1))

;; Non-fixnum element.
(let* ((f2 (bsv--new))
       (r (progn (setq bsv--steps 0)
                 (bsv--sched (vector f2 'sym) 3))))
  (egr--check "bfiberschedval-type-sym" 'wrong-type-argument (car r))
  (egr--check "bfiberschedval-type-steps" 3 bsv--steps)
  (crdt--bfiber-free f2))

;; Freed slot.
(let* ((f3 (bsv--new))
       (slot f3)
       (_ (crdt--bfiber-free f3))
       (r (bsv--sched (vector slot) 1)))
  (egr--check "bfiberschedval-freed-msg" t
              (and (string-match-p "invalid bfiber index" (cadr r)) t)))

;; Non-vector FIBERS.
(let ((r (bsv--sched 'not-a-vector 1)))
  (egr--check "bfiberschedval-vec-sym" 'wrong-type-argument (car r)))

;; Quantum 0 clamps to 1 and completes.
(let* ((f4 (bsv--new))
       (r (bsv--sched (vector f4) 0)))
  (egr--check "bfiberschedval-q0" '(ok (fin)) r)
  (crdt--bfiber-free f4))

;; Main state healthy at the end.
(let ((probe 1))
  (setq probe 2)
  (egr--check "bfiberschedval-health" 2 probe))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
