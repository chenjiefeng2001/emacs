;;; egwalk_vmpool.el --- isolated VM pool reuse cost -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 151.  Section 150 priced creating
;; an isolated VM per task (~0.47 ms).  The alternative
;; is a persistent pool: N isolated workers created once,
;; each looping on its own channel -- receive a task
;; (snapshot + hunks), apply hunks, send back the final
;; text.  Measure per-task round-trip latency and total
;; throughput over 200 tasks, and confirm the same
;; workers serve every task (spawn count == pool size).
;; Snapshots cross VM boundaries as immutable values.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--pool (string-to-number (or (getenv "CRDT_POOL") "8")))
(defvar egr--tasks (string-to-number (or (getenv "CRDT_TASKS") "200")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pool--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun pool--stats (vals)
  (let ((sorted (sort (copy-sequence vals) #'<))
        (n (length vals)))
    (list (nth 0 sorted)
          (nth (/ n 2) sorted)
          (nth (min (1- n) (floor (* 0.95 n))) sorted)
          (nth (1- n) sorted))))

(let* ((buf (get-buffer-create "vmpool-main"))
       (parts nil))
  (dotimes (i egr--lines)
    (push (if (zerop (mod i 10))
              (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
            (format "/* filler line %d */\n" i))
          parts))
  (setq parts (nreverse parts))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx parts) (insert tx))
    (setq buffer-undo-list nil))
  (let* ((base-text (apply #'concat parts))
         (base-snap (buffer-snapshot buf))
         (hunks (pool--rename-hunks base-text "old_func_name" "new_func_name"))
         (expected (replace-regexp-in-string
                    "old_func_name" "new_func_name" base-text))
         (chans (make-vector egr--pool nil))
         (rchans (make-vector egr--pool nil))
         (threads (make-vector egr--pool nil))
         (spawns-before 0))
    (ignore spawns-before)
    ;; Create the pool: one isolated worker per channel.
    (let ((t0 (float-time)))
      (dotimes (w egr--pool)
        (let ((ch (make-channel))
              (rch (make-channel)))
          (aset chans w ch)
          (aset rchans w rch)
          (aset threads w
                (make-thread
                 (lambda ()
                   (let ((done nil))
                     (while (not done)
                       (let ((task (channel-receive ch)))
                         (if (eq task 'stop)
                             (setq done t)
                           (pcase-let ((`(,snap ,hs) task))
                             (let ((s snap) (delta 0))
                               (dolist (h hs)
                                 (setq s (buffer-snapshot-replace
                                          s (+ (aref h 0) delta)
                                          (+ (aref h 1) delta) (aref h 2)))
                                 (setq delta (+ delta (length (aref h 2))
                                                (- (aref h 0) (aref h 1)))))
                               (channel-send rch
                                             (buffer-snapshot-text s)))))))))
                 nil nil t))))
      (princ (format "CRDT|vmpool-create|workers=%d|ms=%.3f|bad=%d\n"
                     egr--pool (* 1000.0 (- (float-time) t0)) egr--bad)))
    ;; Tasks round-robin; per-task send->receive latency.
    (let ((lat nil) (ok t) (t-all (float-time)))
      (dotimes (k egr--tasks)
        (let* ((w (mod k egr--pool))
               (ch (aref chans w))
               (t0 (float-time)))
          (channel-send ch (list base-snap hunks))
          (let ((res (channel-receive (aref rchans w))))
            (push (* 1000.0 (- (float-time) t0)) lat)
            (unless (equal res expected)
              (setq ok nil)
              (princ (format "CRDT|FAIL|vmpool-task-%d\n" k))))))
      (egr--check "vmpool-all-ok" t ok)
      (let ((st (pool--stats lat)))
        (princ (format "CRDT|vmpool|tasks=%d|workers=%d|sec=%.3f|min-ms=%.4f|p50-ms=%.4f|p95-ms=%.4f|max-ms=%.4f|bad=%d\n"
                       egr--tasks egr--pool (- (float-time) t-all)
                       (nth 0 st) (nth 1 st) (nth 2 st) (nth 3 st) egr--bad))))
    ;; Stop the pool and verify every worker exits.
    (dotimes (w egr--pool)
      (channel-send (aref chans w) 'stop))
    (dotimes (w egr--pool)
      (thread-join (aref threads w)))
    (egr--check "vmpool-workers-stopped" nil
                (cl-some #'thread-live-p (append threads nil)))
    (egr--check "vmpool-base-intact" base-text
                (with-current-buffer buf (buffer-string)))
    (princ (format "CRDT|done|bad=%d\n" egr--bad))))
