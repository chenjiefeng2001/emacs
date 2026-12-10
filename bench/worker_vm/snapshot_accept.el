;;; snapshot_accept.el --- v2.0 buffer-snapshot acceptance timing.  -*- lexical-binding: t; -*-
;;
;; The v2.0 acceptance target is "buffer-snapshot < 1 us, O(1), no copy".
;; This harness measures the steady-state call directly:
;;
;;   snap_first_ms      -- first snapshot on a fresh buffer (builds the rope)
;;   snap_steady_*_us   -- per-call wall cost in 100 blocks of 200 calls,
;;                         timed as a block so the two `float-time' reads
;;                         are amortised over 200 calls
;;   snap_edit_us       -- per insert+snapshot+delete cycle (incremental rope)
;;   snap_rebuilds_*    -- rope rebuild deltas; 0 proves the snapshot reused
;;                         the incrementally maintained rope
;;
;; Sizes come from SA_SIZES (space-separated line counts).  Output is WVM|
;; rows to SA_LOG; batch mode is enough, there is no UI metric here.

(require 'cl-lib)

(defconst sa--build (or (getenv "SA_BUILD") "worker-vm"))
(defconst sa--log (or (getenv "SA_LOG") "/tmp/wvm_snapshot_accept.log"))
(defconst sa--sizes
  (mapcar #'string-to-number
          (split-string (or (getenv "SA_SIZES") "1000 10000 100000") " +" t)))
(defconst sa--blocks (string-to-number (or (getenv "SA_BLOCKS") "100")))
(defconst sa--calls (string-to-number (or (getenv "SA_CALLS") "200")))
(defconst sa--edits (string-to-number (or (getenv "SA_EDITS") "100")))

(defun sa--emit (metric value)
  (with-temp-buffer
    (insert (format "WVM|%s|snapshot-accept|%s|%.6f\n"
                    sa--build metric value))
    (append-to-file (point-min) (point-max) sa--log)))

(defun sa--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)))
    (let* ((n (length s))
           (i (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
      (nth i s))))

(defun sa--build-lines (n)
  (dotimes (i n)
    (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i))))

(defun sa--measure (lines)
  (with-temp-buffer
    (emacs-lisp-mode)
    (sa--build-lines lines)
    (let* ((chars (point-max))
           (r0 (buffer-snapshot-rope-rebuilds))
           (t0 (float-time))
           (_first (buffer-snapshot))
           (first-ms (* 1000 (- (float-time) t0)))
           (r-first (buffer-snapshot-rope-rebuilds))
           (acc 0)
           (blocks nil)
           (edits nil))
      (dotimes (_ 50) (buffer-snapshot))     ; warm the allocation path
      (dotimes (_ sa--blocks)
        (let ((t1 (float-time)))
          (dotimes (_ sa--calls)
            (setq acc (+ acc (buffer-snapshot-modiff (buffer-snapshot)))))
          (push (* 1e6 (/ (- (float-time) t1) (float sa--calls))) blocks)))
      (let ((r1 (buffer-snapshot-rope-rebuilds)))
        (dotimes (_ sa--edits)
          (let ((t1 (float-time)))
            (goto-char (point-max))
            (insert "x")
            (buffer-snapshot)
            (delete-char -1)
            (push (* 1e6 (- (float-time) t1)) edits)))
        (sa--emit "snap_lines" (float lines))
        (sa--emit "snap_chars" (float chars))
        (sa--emit "snap_first_ms" first-ms)
        (sa--emit "snap_steady_n" (float (* sa--blocks sa--calls)))
        (sa--emit "snap_steady_p50_us" (sa--pct blocks 50))
        (sa--emit "snap_steady_p99_us" (sa--pct blocks 99))
        (sa--emit "snap_steady_max_us" (apply #'max blocks))
        (sa--emit "snap_first_rebuilds" (float (- r-first r0)))
        (sa--emit "snap_steady_rebuilds" (float (- r1 r-first)))
        (sa--emit "snap_edit_n" (float sa--edits))
        (sa--emit "snap_edit_p50_us" (sa--pct edits 50))
        (sa--emit "snap_edit_max_us" (apply #'max edits))
        (sa--emit "snap_edit_rebuilds"
                  (float (- (buffer-snapshot-rope-rebuilds) r1)))
        (message "snapshot-accept: lines=%d chars=%d first=%.2fms steady_p50=%.3fus acc=%d"
                 lines chars first-ms (sa--pct blocks 50) acc)))))

(message "snapshot-accept: start sizes=%S" sa--sizes)
(dolist (n sa--sizes) (sa--measure n))
(message "snapshot-accept: done")
(kill-emacs 0)
