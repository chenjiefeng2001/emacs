;;; egwalk_fibercancel.el --- group-cancel latency -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 145.  The C scheduler (section 141)
;; gains a cancel cell: checked before every step, stop
;; scheduling as soon as it is set.  Fiber 0 sets the cell
;; (recording the time and total progress) at its fifth
;; step; latency = schedule-return time minus cancel
;; time, and steps-after-cancel counts hunks applied by
;; any fiber after the cell was set.  Contrast section
;; 138: the Elisp-scheduler sweep notices cancel only
;; when each fiber reaches its own next step (latency
;; grows with fiber count); here the scheduler stops at
;; the next checkpoint of any fiber.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar egr--rounds (string-to-number (or (getenv "CRDT_ROUNDS") "20")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun fc--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun fc--stats (vals)
  (let ((sorted (sort (copy-sequence vals) #'<))
        (n (length vals)))
    (list (nth 0 sorted)
          (nth (/ n 2) sorted)
          (nth (min (1- n) (floor (* 0.95 n))) sorted)
          (nth (1- n) sorted))))

(let* ((nfiles egr--files)
       (bufs (make-vector nfiles nil))
       (bases (make-vector nfiles nil))
       (orig-texts (make-vector nfiles nil))
       (all-hunks nil)
       (lat-all nil)
       (steps-after-all nil)
       (results-ok t)
       (recorded-ok t))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "fibercancel-file-%d" f)))
          (parts nil))
      (dotimes (i egr--lines)
        (push (if (zerop (mod i 10))
                  (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
                (format "/* file %d filler line %d */\n" f i))
              parts))
      (setq parts (nreverse parts))
      (with-current-buffer buf
        (erase-buffer)
        (dolist (tx parts) (insert tx))
        (setq buffer-undo-list nil))
      (aset bufs f buf)
      (aset bases f (buffer-snapshot buf))
      (aset orig-texts f (apply #'concat parts))
      (push (fc--rename-hunks (aref orig-texts f)
                              "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks))
  (dotimes (_round egr--rounds)
    (let* ((branches (vconcat (mapcar #'buffer-snapshot-fork
                                      (append bases nil))))
           (fibers (make-vector nfiles nil))
           (progress (make-vector nfiles 0))
           (cell (list nil))
           (cancel-progress 0))
      (dotimes (f nfiles)
        (let ((idx f)
              (hunks (nth f all-hunks)))
          (aset fibers f
                (funcall (iter-lambda ()
                           (let ((snap (aref branches idx)) (delta 0) (i 0))
                             (dolist (h hunks)
                               (when (and (= idx 0) (= i 4))
                                 (setcar cell (float-time))
                                 (setq cancel-progress
                                       (cl-reduce #'+ progress)))
                               (setq snap (buffer-snapshot-replace
                                           snap (+ (aref h 0) delta)
                                           (+ (aref h 1) delta) (aref h 2)))
                               (setq delta (+ delta (length (aref h 2))
                                              (- (aref h 0) (aref h 1))))
                               (aset branches idx snap)
                               (aset progress idx (1+ (aref progress idx)))
                               (setq i (1+ i))
                               (iter-yield idx))
                             'done))))))
      (let ((res (crdt--fiber-schedule fibers 3 cell))
            (t1 (float-time)))
        (unless (cl-every (lambda (v) (eq v 'cancelled)) (append res nil))
          (setq results-ok nil))
        (if (car cell)
            (progn
              (push (* 1000.0 (- t1 (car cell))) lat-all)
              (push (- (cl-reduce #'+ progress) cancel-progress)
                    steps-after-all))
          (setq recorded-ok nil)))))
  (egr--check "fibercancel-results" t results-ok)
  (egr--check "fibercancel-recorded" t recorded-ok)
  (dotimes (f nfiles)
    (egr--check (format "fibercancel-base-intact-%d" f)
                (aref orig-texts f)
                (buffer-snapshot-text (aref bases f))))
  (let ((st (fc--stats lat-all))
        (ss (fc--stats steps-after-all)))
    (princ (format "CRDT|fibercancel|rounds=%d|fibers=%d|n=%d|min-ms=%.4f|p50-ms=%.4f|p95-ms=%.4f|max-ms=%.4f|steps-after-max=%d|bad=%d\n"
                   egr--rounds nfiles (length lat-all)
                   (nth 0 st) (nth 1 st) (nth 2 st) (nth 3 st)
                   (nth 3 ss) egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
