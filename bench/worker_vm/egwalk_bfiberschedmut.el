;;; egwalk_bfiberschedmut.el --- scheduler vector mutation -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 260.  The scheduler reads each
;; vector slot fresh at its turn, and bodies can mutate
;; the vector mid-schedule via a global alias:
;;   * slot replaced with invalid 999 while fiber 0 is
;;     mid-run -> next visit errors "invalid bfiber
;;     index", prior steps retained;
;;   * slot replaced with another live fiber -> the
;;     replacement runs instead; the displaced fiber
;;     never runs under the scheduler (resumed manually
;;     afterwards, cleanly);
;;   * non-cons cancel cell (a symbol) is ignored --
;;     cancel only via a cons cell (section 191).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bsm--vec nil)
(defvar bsm--steps 0)
(defvar bsm--replacement nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bsm--mut-body
  (byte-compile
   '(lambda ()
      (dotimes (_ 3)
        (setq bsm--steps (1+ bsm--steps))
        (when (= bsm--steps 1)
          (aset bsm--vec 1 bsm--replacement))
        (crdt--bfiber-yield bsm--steps))
      'mut-fin)))

(defvar bsm--plain-body
  (byte-compile
   '(lambda ()
      (dotimes (_ 3)
        (setq bsm--steps (1+ bsm--steps))
        (crdt--bfiber-yield bsm--steps))
      'plain-fin)))

(defun bsm--sched (vec q cell)
  (condition-case e
      (list 'ok (append (crdt--bfiber-schedule vec q cell) nil))
    (error (list (car e) (error-message-string e)))))

;; Invalid replacement mid-schedule.
(let* ((f0 (crdt--bfiber-new bsm--mut-body))
       (f1 (crdt--bfiber-new bsm--plain-body))
       (r nil))
  (setq bsm--steps 0
        bsm--replacement 999
        bsm--vec (vector f0 f1))
  (setq r (bsm--sched bsm--vec 1 nil))
  (egr--check "bfiberschedmut-invalid-sym" 'error (car r))
  (egr--check "bfiberschedmut-invalid-msg" t
              (and (string-match-p "invalid bfiber index" (cadr r)) t))
  (egr--check "bfiberschedmut-invalid-steps" 1 bsm--steps)
  (crdt--bfiber-free f0)
  (crdt--bfiber-free f1))

;; Valid replacement: slot 1 becomes f2; f1 displaced.
(let* ((f0 (crdt--bfiber-new bsm--mut-body))
       (f1 (crdt--bfiber-new bsm--plain-body))
       (f2 (crdt--bfiber-new bsm--plain-body)))
  (setq bsm--steps 0
        bsm--replacement f2
        bsm--vec (vector f0 f1))
  (let ((r (bsm--sched bsm--vec 10 nil)))
    (egr--check "bfiberschedmut-swap-results" '(ok (mut-fin plain-fin)) r))
  (egr--check "bfiberschedmut-swap-steps" 6 bsm--steps)
  ;; Displaced f1 never ran: manual resume yields its step 1.
  (egr--check "bfiberschedmut-displaced" '(yield 7)
              (crdt--bfiber-resume f1))
  (crdt--bfiber-free f0)
  (crdt--bfiber-free f1)
  (crdt--bfiber-free f2))

;; Non-cons cancel cell ignored: runs to completion.
(let* ((f (crdt--bfiber-new bsm--plain-body))
       (r (bsm--sched (vector f) 2 'not-a-cell)))
  (egr--check "bfiberschedmut-cell-symbol" '(ok (plain-fin)) r)
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
