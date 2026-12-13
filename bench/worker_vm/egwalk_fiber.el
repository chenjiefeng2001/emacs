;;; egwalk_fiber.el --- cooperative fibers over workspace branches  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 112.  Structured concurrency with
;; native Emacs generators (`iter-lambda'): one fiber per
;; workspace file applies rename hunks to its branch, one
;; hunk per yield.  A round-robin scheduler steps fibers
;; quantum-at-a-time; cancelling the root scope stops all
;; descendants deterministically (step counts are exact --
;; single-threaded, no timing races, unlike section 84's
;; threads).  Bases stay byte-identical (branches are
;; never published); yield overhead is measured against a
;; plain loop.  Cooperative only: a fiber that never
;; yields cannot be preempted.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun fib--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

;; Scope: [CANCEL-CELL PARENT]
(defun fib--scope-new (parent) (vector (cons nil nil) parent))
(defun fib--cancelled-p (scope)
  (or (car (aref scope 0))
      (and (aref scope 1) (fib--cancelled-p (aref scope 1)))))
(defun fib--cancel (scope) (setcar (aref scope 0) t))

(defun fib--make-fiber (idx branches hunks scope)
  "Iterator applying HUNKS to BRANCHES[IDX], yielding per hunk."
  (let ((gen (iter-lambda ()
               (let ((snap (aref branches idx))
                     (cancelled nil)
                     (i 0)
                     (delta 0))
                 (while (and (< i (length hunks)) (not cancelled))
                   (if (fib--cancelled-p scope)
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

(defun fib--schedule (fibers quantum rounds)
  "Step FIBERS (vector of (ITER . DONE-SLOT)) quantum per round.
Returns (STEPS-VECTOR DONE-COUNT).  DONE-SLOT is a 1-cell list
set to t when the fiber ended, to its final symbol otherwise."
  (let ((steps (make-vector (length fibers) 0))
        (done 0))
    (dotimes (_ rounds)
      (dotimes (fi (length fibers))
        (unless (car (cdr (aref fibers fi)))
          (dotimes (_ quantum)
            (unless (car (cdr (aref fibers fi)))
              (condition-case e
                  (progn (iter-next (car (aref fibers fi)))
                         (aset steps fi (1+ (aref steps fi))))
                (iter-end-of-sequence
                 (setcar (cdr (aref fibers fi)) (cdr e))
                 (setq done (1+ done)))))))))
    (list steps done)))

(let* ((nfiles egr--files)
       (bufs (make-vector nfiles nil))
       (bases (make-vector nfiles nil))
       (orig-texts (make-vector nfiles nil))
       (all-hunks nil))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "fiber-file-%d" f)))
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
      (push (fib--rename-hunks (aref orig-texts f)
                               "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks))
  (cl-labels ((run-scenario (label quantum rounds cancel-after)
                (let* ((root (fib--scope-new nil))
                       (child (fib--scope-new root))
                       (branches (vconcat (mapcar #'buffer-snapshot-fork
                                                  (append bases nil))))
                       (fibers (make-vector nfiles nil)))
                  (dotimes (f nfiles)
                    (aset fibers f
                          (cons (fib--make-fiber
                                 f branches (nth f all-hunks)
                                 (if (evenp f) root child))
                                (cons nil nil))))
                  (let ((res (fib--schedule fibers quantum rounds)))
                    (when cancel-after
                      (fib--cancel root))
                    (list res branches fibers root)))))
    ;; Scenario A: quantum 3 x 4 rounds = 12 steps each, then
    ;; cancel root: all 8 fibers cancelled by scope teardown,
    ;; no further steps when rescheduled.
    (pcase-let ((`(,res ,branches ,fibers ,root)
                 (run-scenario "partial" 3 4 t)))
      (let ((steps (nth 0 res)))
        (egr--check "fiber-partial-steps" 12
                    (aref steps 0))
        (egr--check "fiber-partial-uniform" t
                    (cl-every (lambda (s) (= s 12))
                              (append steps nil)))
        (egr--check "fiber-partial-done" 0 (nth 1 res))
        (egr--check "fiber-no-steps-after-cancel" t
                    (cl-every (lambda (s) (= s 0))
                              (append (nth 0 (fib--schedule fibers 3 1))
                                      nil)))
        (dotimes (f nfiles)
          (egr--check (format "fiber-base-intact-%d" f)
                      (aref orig-texts f)
                      (buffer-snapshot-text (aref bases f))))))
    ;; Scenario B: quantum covers all hunks: every fiber done.
    (pcase-let ((`(,res ,branches ,fibers ,root)
                 (run-scenario "full" 25 1 nil)))
      (ignore root)
      (let ((steps (nth 0 res)) (nh (length (car all-hunks))))
        (egr--check "fiber-full-done" nfiles (nth 1 res))
        (egr--check "fiber-full-steps" t
                    (cl-every (lambda (s) (= s nh)) (append steps nil)))
        (dotimes (f nfiles)
          (egr--check (format "fiberfull-branch-%d" f) t
                      (if (string-match-p "new_func_name"
                                          (buffer-snapshot-text
                                           (aref branches f)))
                          t nil)))))
    ;; Yield overhead vs plain loop.
    (let* ((t0 (float-time))
           (it (funcall (iter-lambda ()
                          (let ((i 0))
                            (while (< i 100000)
                              (iter-yield i)
                              (setq i (1+ i)))
                            'done))))
           (n 0))
      (condition-case nil
          (while t (iter-next it) (setq n (1+ n)))
        (iter-end-of-sequence nil))
      (let ((fiber-ms (* 1000.0 (- (float-time) t0))))
        (egr--check "fiber-overhead-count" 100000 n)
        (let* ((t1 (float-time)) (m 0))
          (while (< m 100000) (setq m (1+ m)))
          (princ (format "CRDT|fiber-overhead|fiber-ms=%.2f|loop-ms=%.2f|us-per-yield=%.3f|bad=%d\n"
                         fiber-ms (* 1000.0 (- (float-time) t1))
                         (/ (* 1000.0 fiber-ms) 100000.0) egr--bad))))))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
