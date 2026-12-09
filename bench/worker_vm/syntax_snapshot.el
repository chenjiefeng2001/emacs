;;; syntax_snapshot.el --- worker consumes a buffer snapshot.  -*- lexical-binding: t; -*-
;;
;; Measures the stage-3 consumer path on a 100k-line emacs-lisp buffer:
;; the main VM takes `buffer-snapshot' (O(1) after the rope exists), sends
;; it to an isolated VM over a channel, and that VM parses the snapshot
;; text with `syntax-ppss' while the main VM keeps its event loop alive.
;;
;; The metric for UI responsiveness is the same as latency_core.el: a
;; repeating timer is due every SS_PERIOD seconds and its callback records
;; the lateness.  p99 < 16 ms is the existing gate.  Worker timings are
;; reported separately; the full parse is expected to take much more than
;; 1 ms (see WORKER_VM.md section 10), so this harness reports it instead
;; of claiming the acceptance target.
;;
;; Writes WVM| rows to SS_LOG.  Run under a pty via syntax_snapshot_run.sh.

(require 'cl-lib)

(defconst ss--build (or (getenv "SS_BUILD") "worker-vm"))
(defconst ss--log (or (getenv "SS_LOG") "/tmp/wvm_syntax_snapshot.log"))
(defconst ss--lines (string-to-number (or (getenv "SS_LINES") "100000")))
(defconst ss--mode (or (getenv "SS_MODE") "consumer"))
(defconst ss--period (string-to-number (or (getenv "SS_PERIOD") "0.05")))
(defconst ss--insert-chunk
  (string-to-number (or (getenv "SS_INSERT_CHUNK") "10000")))
(defconst ss--parse-chunk
  (string-to-number (or (getenv "SS_PARSE_CHUNK") "2000")))
(defconst ss--yield-gap
  (string-to-number (or (getenv "SS_YIELD_GAP") "0")))

(defun ss--yield ()
  (thread-yield)
  (when (> ss--yield-gap 0)
    (sleep-for ss--yield-gap)))

(defvar ss--samples nil)
(defvar ss--next-due nil)
(defvar ss--timer nil)
(defvar ss--last-lock-wait-us 0)
(defvar ss--tick-lock-waits nil)

(defun ss--emit (metric value)
  (let ((row (format "WVM|%s|syntax-snapshot|%s|%.4f\n"
                     ss--build metric value)))
    (with-temp-buffer
      (insert row)
      (append-to-file (point-min) (point-max) ss--log))))

(defun ss--pct (l p)
  (let* ((s (sort (copy-sequence l) #'<))
         (n (length s))
         (idx (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
    (nth idx s)))

(defun ss--report-ui (l)
  (ss--emit "ui_n" (float (length l)))
  (if (null l)
      (ss--emit "starved" 1.0)
    (dolist (p '(50 95 99))
      (ss--emit (format "ui_p%d_ms" p) (ss--pct l p)))
    (ss--emit "ui_max_ms" (car (last (sort (copy-sequence l) #'<))))
    (ss--emit "ui_over16" (float (cl-count-if (lambda (x) (> x 16.0)) l))))
  (let ((w ss--tick-lock-waits))
    (ss--emit "ui_tick_lock_wait_max_ms" (if w (apply #'max w) 0.0))
    (ss--emit "ui_tick_lock_wait_sum_ms" (if w (apply #'+ w) 0.0))))

(defun ss--tick ()
  (let ((now (float-time)))
    (unless ss--next-due
      (setq ss--next-due (+ now ss--period)))
    ;; Lock wait accumulated since the previous timer callback: this is
    ;; the part of the callback lateness that is attributable to the
    ;; global lock rather than to select/timer granularity.
    (let ((cur (worker-ui-lock-wait-us)))
      (push (/ (- cur ss--last-lock-wait-us) 1000.0) ss--tick-lock-waits)
      (setq ss--last-lock-wait-us cur))
    (while (< ss--next-due (+ now 1e-6))
      (push (* 1000.0 (max 0.0 (- now ss--next-due))) ss--samples)
      (setq ss--next-due (+ ss--next-due ss--period)))
    (let ((delay (max 0.0 (- ss--next-due now))))
      (setq ss--timer (run-at-time delay nil #'ss--tick)))))

(defun ss--build-lines (n)
  (dotimes (i n)
    (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i))))

(defun ss--worker (req out)
  (condition-case err
      (let ((snap (channel-receive req))
            (insert-ms nil)
            (parse-ms nil)
            (car nil)
            (total-ms nil)
            (t-all (float-time)))
        (with-temp-buffer
          (emacs-lisp-mode)
          (let* ((text (buffer-snapshot-text snap))
                 (ti (float-time))
                 (n (length text))
                 (i 0))
            (while (< i n)
              (insert (substring text i (min n (+ i ss--insert-chunk))))
              (setq i (min n (+ i ss--insert-chunk)))
              (ss--yield))
            (setq insert-ms (* 1000 (- (float-time) ti)))
            (let ((tp (float-time))
                  (pos 1)
                  (end (point-max)))
              (while (< pos end)
                (setq pos (min end (+ pos ss--parse-chunk)))
                (syntax-ppss pos)
                (ss--yield))
              (setq parse-ms (* 1000 (- (float-time) tp)))
              (setq car (car (syntax-ppss (point-max))))))
        (setq total-ms (* 1000 (- (float-time) t-all)))
        (channel-send out (list car insert-ms parse-ms total-ms)))
    (error (channel-send out (list 'error err nil nil nil))))))

(message "syntax-snapshot: start")
(with-temp-buffer
  (emacs-lisp-mode)
  (ss--build-lines ss--lines)
  (let* ((chars (point-max))
         (t0 (float-time))
         (snap (buffer-snapshot))
         (first-us (* 1e6 (- (float-time) t0)))
         (t2 (float-time))
         (snap2 (buffer-snapshot))
         (steady-us (* 1e6 (- (float-time) t2)))
         (t1 (float-time))
         (text (buffer-snapshot-text snap))
         (flatten-ms (* 1000 (- (float-time) t1)))
         (main-car (car (syntax-ppss (point-max))))
         (control (string= ss--mode "control"))
         (handoffs0 (worker-ui-handoffs))
         (lock-waits0 (worker-ui-lock-waits))
         (lock-wait-us0 (worker-ui-lock-wait-us))
         (lock-blocks0 (worker-ui-lock-blocks))
         (lock-spin-us0 (worker-ui-lock-spin-us))
         (lock-block-us0 (worker-ui-lock-block-us))
         (req (make-channel))
         (out (make-channel))
         (th (unless control
               (make-thread (lambda () (ss--worker req out))
                            "syntax-snapshot-worker" nil t))))
    (unless control (channel-send req snap))
    (setq ss--next-due (+ (float-time) ss--period))
    (setq ss--last-lock-wait-us (worker-ui-lock-wait-us))
    (setq ss--timer (run-at-time ss--period nil #'ss--tick))
    (let ((deadline (+ (float-time) (if control 0.35 120))))
      (while (and (or control (not (channel-pending-p out)))
                  (< (float-time) deadline))
        (accept-process-output nil ss--period)))
    (when (timerp ss--timer) (cancel-timer ss--timer))
    (ss--emit "control" (if control 1.0 0.0))
    (ss--emit "lines" (float ss--lines))
    (ss--emit "chars" (float chars))
    (ss--emit "snapshot_first_us" first-us)
    (ss--emit "snapshot_steady_us" steady-us)
    (ss--emit "flatten_ms" flatten-ms)
    (ss--emit "ui_handoffs" (float (- (worker-ui-handoffs) handoffs0)))
    (ss--emit "ui_lock_waits" (float (- (worker-ui-lock-waits) lock-waits0)))
    (ss--emit "ui_lock_wait_ms"
              (/ (- (worker-ui-lock-wait-us) lock-wait-us0) 1000.0))
    (ss--emit "ui_lock_blocks"
              (float (- (worker-ui-lock-blocks) lock-blocks0)))
    (ss--emit "ui_lock_spin_ms"
              (/ (- (worker-ui-lock-spin-us) lock-spin-us0) 1000.0))
    (ss--emit "ui_lock_block_ms"
              (/ (- (worker-ui-lock-block-us) lock-block-us0) 1000.0))
    (unless control
      (let ((result (channel-receive out)))
        (thread-join th)
        (ss--emit "insert_ms" (float (nth 1 result)))
        (ss--emit "parse_ms" (float (nth 2 result)))
        (ss--emit "worker_total_ms" (float (nth 3 result)))
        (ss--emit "match" (if (and (numberp (nth 0 result))
                                   (= (nth 0 result) main-car)) 1.0 0.0))))
    (ss--report-ui ss--samples)))
(message "syntax-snapshot: done")
(kill-emacs 0)
