;;; latency_core.el --- worker-VM idle-latency stress.  -*- lexical-binding: t; -*-
;;
;; Contract for the worker-VM measurement gate (WORKER_VM.md section 8):
;; the main UI VM must keep its event loop responsive while background
;; isolated VMs run.  The metric is timer lateness: a repeating timer is
;; due every WVM_PERIOD seconds, and the main thread idles in
;; `accept-process-output', which enters `wait_reading_process_output'
;; and releases the global lock for one select timeout.  Lateness is
;; the delay between the timer's due time and the moment the callback
;; actually runs, in milliseconds.  A late timer means the UI actor was
;; blocked (normally waiting for the global lock) when its work came
;; due.  p99 < 16 ms is the gate (one 60 Hz frame).
;;
;; `sleep-for' is deliberately not used: `Fsleep_for' loops on any
;; positive remainder, so an early wake costs a second full select
;; timeout.  That inflated the metric by one WSL jiffy and made the
;; result depend on unrelated process state.
;;
;; Modes:
;;   none  -- control, no worker threads
;;   coop  -- workers burn CPU in WVM_CHUNK-second slices and call
;;            `thread-yield' between slices (the supported cooperative
;;            model; the global lock is released at the yield)
;;   hog   -- workers never yield, showing the global-lock boundary
;;            (expected to fail the gate; recorded, not hidden)
;;
;; Writes one row per metric to WVM_LOG:
;;   WVM|<build>|<mode>|<metric>|<value>
;; and exits.  Run it under a pty via latency_run.sh.

(require 'cl-lib)

(defconst wvm--build (or (getenv "WVM_BUILD") "worker-vm"))
(defconst wvm--log (or (getenv "WVM_LOG") "/tmp/wvm_latency.log"))
(defconst wvm--mode (or (getenv "WVM_MODE") "coop"))
(defconst wvm--workers (string-to-number (or (getenv "WVM_WORKERS") "4")))
(defconst wvm--duration (string-to-number (or (getenv "WVM_DURATION") "6.0")))
(defconst wvm--period (string-to-number (or (getenv "WVM_PERIOD") "0.05")))
(defconst wvm--chunk (string-to-number (or (getenv "WVM_CHUNK") "0.002")))
;; Diagnostics for the gate experiment, not part of the claim:
;;   WVM_ISOLATED=0 runs workers in the main VM (plain threads)
;;   WVM_YIELD_GAP=<ms> makes a cooperating worker sleep after the
;;   yield instead of immediately reacquiring the global lock.
(defconst wvm--isolated (string-to-number (or (getenv "WVM_ISOLATED") "1")))
(defconst wvm--yield-gap (string-to-number (or (getenv "WVM_YIELD_GAP") "0")))

(defvar wvm--samples nil)
(defvar wvm--next-due nil)
(defvar wvm--timer nil)

(defun wvm--emit (metric value)
  (with-temp-buffer
    (insert (format "WVM|%s|%s|%s|%.4f\n"
                    wvm--build wvm--mode metric value))
    (append-to-file (point-min) (point-max) wvm--log)))

(defun wvm--pct (l p)
  (let* ((s (sort (copy-sequence l) #'<))
         (n (length s))
         (idx (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
    (nth idx s)))

(defun wvm--report (l)
  (wvm--emit "n" (float (length l)))
  (if (null l)
      ;; No timer ever ran: the UI was blocked for the whole run.
      (wvm--emit "starved" 1.0)
    (dolist (p '(50 95 99))
      (wvm--emit (format "p%d_ms" p) (wvm--pct l p)))
    (wvm--emit "max_ms" (car (last (sort (copy-sequence l) #'<))))
    (wvm--emit "over16" (float (cl-count-if (lambda (x) (> x 16.0)) l)))))

(defun wvm--tick ()
  "Record the lateness of this timer firing and schedule the next one.
The schedule is absolute, so a late firing does not push later dues
back; every missed slot is recorded once."
  (let ((now (float-time)))
    (while (< wvm--next-due (+ now 1e-6))
      (push (* 1000.0 (max 0.0 (- now wvm--next-due))) wvm--samples)
      (setq wvm--next-due (+ wvm--next-due wvm--period)))
    (setq wvm--timer (run-at-time (max 0.0 (- wvm--next-due (float-time)))
                                  nil #'wvm--tick))))

(defun wvm--busy (end chunk yield gap)
  "Hold the global lock in CHUNK-second slices until END.
YIELD non-nil releases the lock between slices.  GAP is an optional
sleep in seconds after each release; it lets the UI thread win the
lock back.  Return a checksum so the compiler cannot remove the work."
  (let ((acc 0) (i 0))
    (while (< (float-time) end)
      (let ((slice-end (+ (float-time) chunk)))
        (while (< (float-time) slice-end)
          (dotimes (_ 2000)
            (setq i (logand (1+ i) 65535))
            (setq acc (logxor acc i))))
        (when yield
          (thread-yield)
          (when (> gap 0) (sleep-for gap))))
      (setq acc (logxor acc 1)))
    acc))

(defun wvm--run ()
  (let* ((start (float-time))
         (end (+ start wvm--duration))
         (yield (not (string= wvm--mode "hog")))
         (workers nil))
    (when (and (not (string= wvm--mode "none")) (> wvm--workers 0))
      (dotimes (_ wvm--workers)
        (push (make-thread (lambda () (wvm--busy end wvm--chunk yield wvm--yield-gap))
                           nil nil (not (zerop wvm--isolated)))
              workers)))
    ;; Start the timer and idle like a UI: one select timeout per
    ;; iteration, with the global lock released inside it.  The timer
    ;; is due at fixed absolute times, so its lateness measures how
    ;; long the UI was unable to run Lisp when the work came due.
    (setq wvm--next-due (+ (float-time) wvm--period))
    (setq wvm--timer (run-at-time wvm--period nil #'wvm--tick))
    (while (< (float-time) end)
      (accept-process-output nil wvm--period))
    (when (timerp wvm--timer)
      (cancel-timer wvm--timer))
    (wvm--report wvm--samples)
    (let ((raw (getenv "WVM_RAW")))
      (when (and raw (not (string-empty-p raw)))
        (with-temp-file raw
          (dolist (s (nreverse (copy-sequence wvm--samples)))
            (insert (format "%.4f\n" s))))))
    (wvm--emit "workers" (float (length workers)))
    (wvm--emit "duration_ms" (* 1000.0 wvm--duration))
    (wvm--emit "chunk_ms" (* 1000.0 wvm--chunk))
    (wvm--emit "period_ms" (* 1000.0 wvm--period))
    (wvm--emit "isolated" (float wvm--isolated))
    (wvm--emit "yield_gap_ms" (* 1000.0 wvm--yield-gap))
    (if (fboundp 'worker-ui-handoffs)
        (wvm--emit "ui_handoffs" (float (worker-ui-handoffs))))
    (wvm--emit "vm_main" (if (eq (vm-main-p) t) 1.0 0.0))
    (dolist (w workers)
      (thread-join w))
    (wvm--emit "joined" (float (length workers)))))

(wvm--run)
(kill-emacs 0)
