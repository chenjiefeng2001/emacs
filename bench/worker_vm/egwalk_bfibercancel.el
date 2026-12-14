;;; egwalk_bfibercancel.el --- bfiber scheduler cancel bound -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 195.  Deterministic step bound
;; for `crdt--bfiber-schedule' group cancel (section 145
;; pattern for CPS fibers, translated): the cancel cell
;; is checked before every segment, so once fiber 0 sets
;; it at its S-th step, no further segment may run --
;; at any quantum.  Bodies count their own steps into
;; per-fiber state; counts after cancel must match a
;; reference schedule-order simulation exactly (any
;; extra segment executed after the cell was set would
;; change some count).  Quanta 1/3/25, S=7, 4 fibers:
;; expected counts (7 6 6 6), (7 6 6 6), (7 0 0 0).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bc--states nil)
(defvar bc--cur 0)
(defvar bc--setpoint 7)
(defvar bc--cancel-cell nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar bc--body
  (byte-compile
   '(lambda ()
      (let ((st (aref bc--states bc--cur)))
        (dotimes (_ 100)
          (aset st 0 (1+ (aref st 0)))
          (when (and (= bc--cur 0) (= (aref st 0) bc--setpoint))
            (setcar bc--cancel-cell t))
          (crdt--bfiber-yield (aref st 0)))
        'done))))

(defun bc--sim (q s)
  (let ((counts (make-vector 4 0)) (cancelled nil) (f 0))
    (while (not cancelled)
      (setq f 0)
      (while (and (< f 4) (not cancelled))
        (let ((k 0))
          (while (and (< k q) (not cancelled))
            (aset counts f (1+ (aref counts f)))
            (when (and (= f 0) (= (aref counts f) s))
              (setq cancelled t))
            (setq k (1+ k))))
        (setq f (1+ f))))
    (append counts nil)))

(defun bc--run (q s)
  (setq bc--states (make-vector 4 nil)
        bc--setpoint s
        bc--cancel-cell (cons nil nil))
  (dotimes (f 4) (aset bc--states f (vector 0)))
  (let ((idx (make-vector 4 nil)))
    (dotimes (f 4) (aset idx f (crdt--bfiber-new bc--body)))
    (let ((results (crdt--bfiber-schedule idx q bc--cancel-cell 'bc--cur)))
      (prog1 (list (mapcar (lambda (st) (aref st 0))
                           (append bc--states nil))
                   (append results nil))
        (dotimes (f 4) (crdt--bfiber-free f))))))

(dolist (qs '((1 (7 6 6 6)) (3 (7 6 6 6)) (25 (7 0 0 0))))
  (let* ((q (car qs))
         (expected (cadr qs))
         (sim (bc--sim q bc--setpoint))
         (r (bc--run q bc--setpoint)))
    (egr--check (format "bfibercancel-sim-q%d" q) expected sim)
    (egr--check (format "bfibercancel-counts-q%d" q) expected (nth 0 r))
    (egr--check (format "bfibercancel-results-q%d" q)
                '(cancelled cancelled cancelled cancelled) (nth 1 r))
    (princ (format "CRDT|bfibercancel|q=%d|counts=%S|bad=%d\n"
                   q (nth 0 r) egr--bad))))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
