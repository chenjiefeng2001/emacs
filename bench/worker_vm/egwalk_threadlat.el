;;; egwalk_threadlat.el --- thread cancellation latency -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 137.  Companion to section 122
;; (fiber cancellation latency 0.043 ms p50): the same
;; workload shape on real threads with section 84's scope
;; pattern -- workers check the scope cell per hunk, apply
;; one hunk, sleep-for 2 ms, thread-yield.  Main cancels
;; the root scope and each worker records its exit time;
;; latency = exit - cancel.  Correctness side: progress
;; and branch texts frozen after join (no orphans), bases
;; intact, no live threads remain.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar egr--rounds (string-to-number (or (getenv "CRDT_ROUNDS") "20")))

(define-error 'tlat-cancelled "Scope cancelled")

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun tlat--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

;; Scope: [CANCEL-CELL] (single root scope here).
(defun tlat--scope-new () (vector (cons nil nil)))
(defun tlat--cancelled-p (scope) (car (aref scope 0)))
(defun tlat--cancel (scope) (setcar (aref scope 0) t))

(defun tlat--stats (vals)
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
       (all-lat nil)
       (frozen-ok t)
       (recorded-ok t))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "threadlat-file-%d" f)))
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
      (aset orig-texts f (apply #'concat parts))))
  (dotimes (_round egr--rounds)
    (let* ((root (tlat--scope-new))
           (branches (vconcat (mapcar #'buffer-snapshot-fork
                                      (append bases nil))))
           (done-times (make-vector nfiles 0.0))
           (progress (make-vector nfiles 0))
           (threads nil))
      (dotimes (f nfiles)
        (let ((idx f))
          (push (make-thread
                 (lambda ()
                   (let* ((tx (buffer-snapshot-text (aref branches idx)))
                          (hunks (tlat--rename-hunks
                                  tx "old_func_name" "new_func_name"))
                          (snap (aref branches idx))
                          (delta 0))
                     (condition-case nil
                         (dolist (h hunks)
                           (when (tlat--cancelled-p root)
                             (signal 'tlat-cancelled nil))
                           (setq snap (buffer-snapshot-replace
                                       snap (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
                           (setq delta (+ delta (length (aref h 2))
                                          (- (aref h 0) (aref h 1))))
                           (aset branches idx snap)
                           (aset progress idx (1+ (aref progress idx)))
                           (sleep-for 0.002)
                           (thread-yield))
                       (tlat-cancelled nil))
                     (aset done-times idx (float-time)))))
                threads)))
      (sleep-for 0.01)
      (let ((t0 (float-time)))
        (tlat--cancel root)
        (dolist (th threads) (thread-join th))
        (dotimes (f nfiles)
          (let ((lat (* 1000.0 (- (aref done-times f) t0))))
            (push lat all-lat)
            (unless (> lat 0) (setq recorded-ok nil))))
        (let ((p1 (copy-sequence progress))
              (texts1 (mapcar #'buffer-snapshot-text
                              (append branches nil))))
          (sleep-for 0.05)
          (unless (equal p1 progress) (setq frozen-ok nil))
          (when (cl-some #'thread-live-p threads)
            (setq frozen-ok nil))
          (dotimes (f nfiles)
            (unless (equal (nth f texts1)
                           (buffer-snapshot-text (aref branches f)))
              (setq frozen-ok nil)))))))
  (egr--check "threadlat-recorded" t recorded-ok)
  (egr--check "threadlat-frozen" t frozen-ok)
  (dotimes (f nfiles)
    (egr--check (format "threadlat-base-intact-%d" f)
                (aref orig-texts f)
                (buffer-snapshot-text (aref bases f))))
  (let ((st (tlat--stats all-lat)))
    (princ (format "CRDT|threadlat|rounds=%d|threads=%d|n=%d|min-ms=%.4f|p50-ms=%.4f|p95-ms=%.4f|max-ms=%.4f|bad=%d\n"
                   egr--rounds nfiles (length all-lat)
                   (nth 0 st) (nth 1 st) (nth 2 st) (nth 3 st) egr--bad)))
  (princ "CRDT|fiberlat-ref-section122|p50-ms=0.043-0.044|p95-ms=0.105-0.112|max-ms=0.148-0.159\n")
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
