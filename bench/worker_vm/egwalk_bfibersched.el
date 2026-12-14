;;; egwalk_bfibersched.el --- C bfiber group scheduler -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 191.  `crdt--bfiber-schedule'
;; steps a vector of bytecode fibers round-robin in C
;; (quantum segments per round, cancel cell checked
;; before every segment, optional cur-var set before
;; every segment), mirroring `crdt--fiber-schedule'
;; (sections 141/145) for CPS fibers.  Checks:
;;   * Elisp round-robin (section 183 loop shape) and
;;     the C scheduler produce identical per-fiber logs
;;     and finals on trivial bodies (scheduler cost
;;     dominates, so the saving is measurable), timed
;;     paired in one session;
;;   * group cancel: a body sets the cancel cell at its
;;     6th step (fiber 0), so fiber 0 logs 6 entries,
;;     the others 3 (one quantum round), and every
;;     result is `cancelled'.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bs--states nil)
(defvar bs--cur 0)
(defvar bs--cancel-cell nil)
(defvar bs--cancel-armed nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bs--body
  (byte-compile
   '(lambda ()
      (let* ((st (aref bs--states bs--cur))
             (acc (aref st 0)))
        (dotimes (i 20)
          (setq acc (+ acc bs--cur i))
          (when (and bs--cancel-armed (= bs--cur 0) (= i 5))
            (setcar bs--cancel-cell t))
          (aset st 0 acc)
          (aset st 1 (cons acc (aref st 1)))
          (crdt--bfiber-yield acc))
        (aref st 1)))))

(defun bs--make-states ()
  (let ((v (make-vector 8 nil)))
    (dotimes (f 8) (aset v f (vector 0 nil)))
    v))

(defun bs--logs ()
  (let ((r nil))
    (dotimes (f 8) (push (aref (aref bs--states f) 1) r))
    (nreverse r)))

(defun bs--expected ()
  (let ((r nil))
    (dotimes (f 8)
      (let ((acc 0) (log nil))
        (dotimes (i 20)
          (setq acc (+ acc f i))
          (push acc log))
        (push log r)))
    (nreverse r)))

(defun bs--run-elisp ()
  (setq bs--states (bs--make-states)
        bs--cancel-cell nil
        bs--cancel-armed nil)
  (let ((fibers (make-vector 8 nil)) (remaining 8))
    (dotimes (f 8) (aset fibers f (crdt--bfiber-new bs--body)))
    (garbage-collect)
    (let ((t0 (float-time)))
      (while (> remaining 0)
        (dotimes (f 8)
          (unless (eq (aref fibers f) 'dead)
            (let ((done-round nil))
              (dotimes (_ 3)
                (unless done-round
                  (setq bs--cur f)
                  (let ((r (crdt--bfiber-resume (aref fibers f))))
                    (when (eq (car r) 'done)
                      (setq done-round t
                            remaining (1- remaining))))))
              (when done-round (aset fibers f 'dead))))))
      (let ((ms (* 1000.0 (- (float-time) t0))))
        (dotimes (f 8) (crdt--bfiber-free f))
        ms))))

(defun bs--run-c (cancel-cell armed)
  (setq bs--states (bs--make-states)
        bs--cancel-cell cancel-cell
        bs--cancel-armed armed)
  (let ((idx (make-vector 8 nil)))
    (dotimes (f 8) (aset idx f (crdt--bfiber-new bs--body)))
    (garbage-collect)
    (let* ((t0 (float-time))
           (results (crdt--bfiber-schedule idx 3 cancel-cell 'bs--cur))
           (ms (* 1000.0 (- (float-time) t0))))
      (dotimes (f 8) (crdt--bfiber-free f))
      (list ms results (bs--logs)))))

(let ((expected (bs--expected)))
  (let ((ms (bs--run-elisp)))
    (egr--check "bfibersched-elisp-logs" expected (bs--logs))
    (princ (format "CRDT|bfibersched-elisp|ms=%.3f|bad=%d\n" ms egr--bad)))
  (let ((r (bs--run-c nil nil)))
    (egr--check "bfibersched-c-logs" expected (nth 2 r))
    (egr--check "bfibersched-c-finals" expected (append (nth 1 r) nil))
    (princ (format "CRDT|bfibersched-c|ms=%.3f|bad=%d\n" (nth 0 r) egr--bad)))
  ;; Group cancel (section 145 pattern): fiber 0 sets the
  ;; cell at step 6; scheduler stops before the next step.
  (let* ((cell (cons nil nil))
         (r (bs--run-c cell t)))
    (egr--check "bfibersched-cancel-results"
                '(cancelled cancelled cancelled cancelled
                  cancelled cancelled cancelled cancelled)
                (append (nth 1 r) nil))
    (egr--check "bfibersched-cancel-loglens"
                '(6 3 3 3 3 3 3 3)
                (mapcar #'length (nth 2 r)))))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
