;;; egwalk_fiberlat.el --- fiber cancellation latency -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 122.  Extends section 112's native
;; generator fibers: after advancing fibers partway, cancel
;; the root scope and measure, per fiber, the wall time from
;; the cancel signal to that fiber's termination signal.
;; Cooperative bound: a fiber notices only at its next step,
;; so scheduler-visible latency = sweep position x step cost
;; + one iter-next.  Correctness side: exactly one extra
;; iter-next per fiber, zero hunks applied after cancel
;; (branch texts byte-identical to their pre-cancel state),
;; every fiber ends 'cancelled in every round.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar egr--rounds (string-to-number (or (getenv "CRDT_ROUNDS") "30")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun flat--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

;; Scope: [CANCEL-CELL PARENT]
(defun flat--scope-new (parent) (vector (cons nil nil) parent))
(defun flat--cancelled-p (scope)
  (or (car (aref scope 0))
      (and (aref scope 1) (flat--cancelled-p (aref scope 1)))))
(defun flat--cancel (scope) (setcar (aref scope 0) t))

(defun flat--make-fiber (idx branches hunks scope)
  "Iterator applying HUNKS to BRANCHES[IDX], yielding per hunk."
  (let ((gen (iter-lambda ()
               (let ((snap (aref branches idx))
                     (cancelled nil)
                     (i 0)
                     (delta 0))
                 (while (and (< i (length hunks)) (not cancelled))
                   (if (flat--cancelled-p scope)
                       (setq cancelled t)
                     (let* ((h (nth i hunks))
                            (beg (aref h 0)) (end (aref h 1))
                            (repl (aref h 2)))
                       (setq snap (buffer-snapshot-replace
                                   snap (+ beg delta) (+ end delta) repl))
                       (aset branches idx snap)
                       (setq delta (+ delta (length repl) (- beg end)))
                       (iter-yield i)
                       (setq i (1+ i)))))
                 (if cancelled 'cancelled 'done)))))
    (funcall gen)))

(defun flat--step (iter)
  "One iter-next; returns 'yield, or the fiber's final value."
  (condition-case e
      (progn (iter-next iter) 'yield)
    (iter-end-of-sequence (cdr e))))

(defun flat--stats (vals)
  "Return (MIN P50 P95 MAX) of VALS, a list of numbers (ms)."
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
       (lat-by-pos (make-vector nfiles nil))
       (extra-nexts-ok t)
       (results-ok t)
       (branches-ok t))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "fiberlat-file-%d" f)))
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
      (push (flat--rename-hunks (aref orig-texts f)
                                "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks))
  (dotimes (round egr--rounds)
    (let* ((root (flat--scope-new nil))
           (branches (vconcat (mapcar #'buffer-snapshot-fork
                                      (append bases nil))))
           (fibers (make-vector nfiles nil))
           (pre (mod round 5)))
      (dotimes (f nfiles)
        (aset fibers f (flat--make-fiber f branches (nth f all-hunks) root)))
      ;; Advance every fiber PRE steps (0..4 by round).
      (dotimes (f nfiles)
        (dotimes (_ pre) (flat--step (aref fibers f))))
      ;; Snapshot branch texts: nothing may change after cancel.
      (let ((pre-texts (mapcar #'buffer-snapshot-text
                               (append branches nil))))
        (let ((t0 (float-time)))
          (flat--cancel root)
          (dotimes (f nfiles)
            (let ((nexts 0) (res nil))
              (while (null res)
                (setq nexts (1+ nexts)
                      res (flat--step (aref fibers f))))
              (push (* 1000.0 (- (float-time) t0)) lat-all)
              (aset lat-by-pos f
                    (cons (* 1000.0 (- (float-time) t0))
                          (aref lat-by-pos f)))
              (unless (= nexts 1) (setq extra-nexts-ok nil))
              (unless (eq res 'cancelled) (setq results-ok nil))))
          (dotimes (f nfiles)
            (unless (equal (nth f pre-texts)
                           (buffer-snapshot-text (aref branches f)))
              (setq branches-ok nil)))))))
  (egr--check "fiberlat-extra-nexts" t extra-nexts-ok)
  (egr--check "fiberlat-results" t results-ok)
  (egr--check "fiberlat-branches-frozen" t branches-ok)
  (dotimes (f nfiles)
    (egr--check (format "fiberlat-base-intact-%d" f)
                (aref orig-texts f)
                (buffer-snapshot-text (aref bases f))))
  (let ((st (flat--stats lat-all)))
    (princ (format "CRDT|fiberlat|rounds=%d|fibers=%d|n=%d|min-ms=%.4f|p50-ms=%.4f|p95-ms=%.4f|max-ms=%.4f|bad=%d\n"
                   egr--rounds nfiles (length lat-all)
                   (nth 0 st) (nth 1 st) (nth 2 st) (nth 3 st) egr--bad)))
  (let ((pos-line "CRDT|fiberlat-pos"))
    (dotimes (f nfiles)
      (setq pos-line
            (format "%s|p%d=%.4f" pos-line f
                    (nth 1 (flat--stats (aref lat-by-pos f))))))
    (princ (format "%s|bad=%d\n" pos-line egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
