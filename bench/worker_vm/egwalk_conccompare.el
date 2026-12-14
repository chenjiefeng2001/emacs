;;; egwalk_conccompare.el --- concurrency model throughput -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 140/141.  End-to-end throughput
;; of the same rename workload (8 files, 20 hunks each,
;; snapshot-replace per hunk) under four execution
;; models: sequential loop, cooperative generator fibers
;; with an Elisp round-robin scheduler (section 112),
;; the same fibers under the section 141 C scheduler,
;; and one thread per file (section 84 pattern, no
;; sleeps).  All modes must produce byte-identical
;; branch texts.  Timing includes the work itself; the
;; global lock serializes thread Lisp execution, so
;; threads are expected to track (or trail) sequential,
;; while fibers add scheduling only.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar egr--quantum (string-to-number (or (getenv "CRDT_QUANTUM") "3")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cc--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun cc--apply-one (snap h delta)
  (buffer-snapshot-replace snap (+ (aref h 0) delta) (+ (aref h 1) delta)
                           (aref h 2)))

(let* ((nfiles egr--files)
       (bufs (make-vector nfiles nil))
       (bases (make-vector nfiles nil))
       (orig-texts (make-vector nfiles nil))
       (all-hunks nil)
       (expected nil))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "conccompare-file-%d" f)))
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
      (push (cc--rename-hunks (aref orig-texts f)
                              "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks))
  (setq expected (mapcar (lambda (tx)
                           (replace-regexp-in-string
                            "old_func_name" "new_func_name" tx))
                         (append orig-texts nil)))
  (cl-labels
      ((fresh-branches ()
         (vconcat (mapcar #'buffer-snapshot-fork (append bases nil))))
       (check-branches (label branches)
         (dotimes (f nfiles)
           (egr--check (format "%s-branch-%d" label f)
                       (nth f expected)
                       (buffer-snapshot-text (aref branches f))))))
    ;; Sequential.
    (let ((branches (fresh-branches))
          (t0 (float-time)))
      (dotimes (f nfiles)
        (let ((snap (aref branches f)) (delta 0))
          (dolist (h (nth f all-hunks))
            (setq snap (cc--apply-one snap h delta))
            (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))
          (aset branches f snap)))
      (check-branches "seq" branches)
      (princ (format "CRDT|conc-seq|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad)))
    ;; Fibers: round-robin quantum 3 over generator fibers.
    (let* ((branches (fresh-branches))
           (fibers (make-vector nfiles nil))
           (t0 (float-time)))
      (dotimes (f nfiles)
        (let ((idx f)
              (hunks (nth f all-hunks)))
          (aset fibers f
                (funcall (iter-lambda ()
                           (let ((snap (aref branches idx)) (delta 0))
                             (dolist (h hunks)
                               (setq snap (cc--apply-one snap h delta))
                               (setq delta (+ delta (length (aref h 2))
                                              (- (aref h 0) (aref h 1))))
                               (aset branches idx snap)
                               (iter-yield idx))
                             'done))))))
      (let ((remaining nfiles))
        (while (> remaining 0)
          (dotimes (f nfiles)
            (condition-case nil
                (dotimes (_ egr--quantum) (iter-next (aref fibers f)))
              (iter-end-of-sequence (setq remaining (1- remaining)))))))
      (check-branches "fiber" branches)
      (princ (format "CRDT|conc-fiber|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad)))
    ;; Fibers via the section 141 C scheduler.
    (let* ((branches (fresh-branches))
           (fibers (make-vector nfiles nil))
           (t0 (float-time)))
      (dotimes (f nfiles)
        (let ((idx f)
              (hunks (nth f all-hunks)))
          (aset fibers f
                (funcall (iter-lambda ()
                           (let ((snap (aref branches idx)) (delta 0))
                             (dolist (h hunks)
                               (setq snap (cc--apply-one snap h delta))
                               (setq delta (+ delta (length (aref h 2))
                                              (- (aref h 0) (aref h 1))))
                               (aset branches idx snap)
                               (iter-yield idx))
                             'done))))))
      (let ((res (crdt--fiber-schedule fibers egr--quantum)))
        (egr--check "conc-cfiber-results" t
                    (cl-every (lambda (v) (eq v 'done)) (append res nil))))
      (check-branches "cfiber" branches)
      (princ (format "CRDT|conc-cfiber|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad)))
    ;; Threads: one per file, join all.
    (let* ((branches (fresh-branches))
           (threads nil)
           (t0 (float-time)))
      (dotimes (f nfiles)
        (let ((idx f))
          (push (make-thread
                 (lambda ()
                   (let ((snap (aref branches idx)) (delta 0))
                     (dolist (h (nth idx all-hunks))
                       (setq snap (cc--apply-one snap h delta))
                       (setq delta (+ delta (length (aref h 2))
                                      (- (aref h 0) (aref h 1)))))
                     (aset branches idx snap))))
                threads)))
      (dolist (th threads) (thread-join th))
      (check-branches "thread" branches)
      (princ (format "CRDT|conc-thread|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad))))
  (dotimes (f nfiles)
    (egr--check (format "conc-base-intact-%d" f)
                (aref orig-texts f)
                (buffer-snapshot-text (aref bases f))))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
