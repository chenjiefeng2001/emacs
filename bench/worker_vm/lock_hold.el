;;; lock_hold.el --- UI gap as a function of one worker parse size -*- lexical-binding: t; -*-
;;
;;   LH_SIZE=8192 taskset -c 4 ./src/emacs -Q --batch \
;;     -l bench/worker_vm/lock_hold.el
;;
;; Section 31 showed that the UI gap in the frame-and-forward path is
;; the worker's longest uninterruptible parse plus about 5 ms.  This
;; bench turns that correlation into a curve: a worker decodes bodies of
;; LH_SIZE bytes back to back, while the main thread idles like a UI.
;; Sweeping LH_SIZE gives the largest reply that still fits a 16 ms
;; frame, i.e. the payload budget for the chunked decoder of section 32.
;; LH_SIZE=0 measures the floor with no parse at all.
;;
;; Two instruments, because the parse is microseconds and the timer
;; resolution is not (`sleep-for', `sit-for' and `accept-process-output'
;; all take 10 ms for a 1 ms request here, scan_cost.el's neighbour
;; sleepgran.el):
;;
;;   LH_MODE=handoff  the worker stamps the body copy and the parse,
;;                    and the UI blocks on a channel, so each sample
;;                    separates the worker's lock stretch from the
;;                    handoff cost and the wake-to-wake gap.
;;   LH_MODE=timer    the UI idles in `accept-process-output' while a
;;                    repeating LH_PERIOD timer records its lateness,
;;                    the metric of the section 8 gate.  This is the
;;                    number to compare with the 16 ms frame.
;;
;; LH_PAUSE sets the MPS pause target (e.g. 0.001).  One process per
;; arm.
;;
;; The worker must not switch buffers (section 32), so the body is
;; copied into one scratch buffer that is the worker's initial current
;; buffer, and the parse runs there.

(require 'cl-lib)

(defvar lh--size (string-to-number (or (getenv "LH_SIZE") "65536")))
(defvar lh--seconds (string-to-number (or (getenv "LH_SECONDS") "3")))
(defvar lh--mode (or (getenv "LH_MODE") "handoff"))
(defvar lh--period (string-to-number (or (getenv "LH_PERIOD") "0.01")))
(defvar lh--body nil)
(defvar lh--rep nil)
(defvar lh--scratch nil)
(defvar lh--lateness nil)
(defvar lh--next-due nil)
(defvar lh--timer nil)

(defun lh--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :detail "int"
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 60))
        :selectionRange (list :start (list :line i :character 11)
                              :end (list :line i :character 23))))

(defun lh--build-body (size)
  "Build a result array whose JSON text is about SIZE bytes."
  (let* ((per 200)
         (n (max 1 (/ size per))))
    (json-serialize (list :jsonrpc "2.0" :id 1
                          :result (vconcat (cl-loop for i below n
                                                    collect (lh--symbol i))))
                    :null-object nil :false-object :json-false)))

(defun lh--parse (body)
  ;; In the worker's own scratch buffer: erase, refill, parse.  No
  ;; `with-temp-buffer', no `set-buffer'.
  (erase-buffer)
  (insert body)
  (goto-char (point-min))
  (json-parse-buffer :object-type 'plist
                     :null-object nil :false-object :json-false))

(defun lh--worker (body rep sendp)
  (let ((deadline (+ (float-time) lh--seconds))
        (n 0))
    (while (< (float-time) deadline)
      (let ((t0 (float-time)))
        (lh--parse body)
        (when sendp
          (channel-send rep (list t0 (float-time)))))
      (cl-incf n)
      (thread-yield))
    (channel-send rep (cons 'stop n))))

(defun lh--tick ()
  "Record this timer's lateness, then schedule the next absolute due."
  (let ((now (float-time)))
    (while (< lh--next-due (+ now 1e-6))
      (push (* 1000.0 (max 0.0 (- now lh--next-due))) lh--lateness)
      (setq lh--next-due (+ lh--next-due lh--period)))
    (setq lh--timer (run-at-time (max 0.0 (- lh--next-due (float-time)))
                                 nil #'lh--tick))))

(defun lh--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(let ((pause (getenv "LH_PAUSE")))
  (when (and pause (not (equal pause "")) (fboundp 'igc--set-pause-time))
    (igc--set-pause-time (string-to-number pause))
    (princ (format "LH|pause|seconds=%s\n" pause))))

(setq lh--body (lh--build-body lh--size)
      lh--rep (make-channel)
      lh--scratch (generate-new-buffer " *lh-parse*"))
(with-current-buffer lh--scratch
  (set-buffer-multibyte nil)
  (set (make-local-variable 'before-change-functions) nil)
  (set (make-local-variable 'after-change-functions) nil))
(princ (format "LH|payload|want=%d|bytes=%d|mode=%s\n"
               lh--size (length lh--body) lh--mode))

(let ((buf (current-buffer))
      (worker nil))
  (unwind-protect
      (progn
        (set-buffer lh--scratch)
        (setq worker (make-thread
                      (lambda ()
                        (lh--worker lh--body lh--rep
                                    (equal lh--mode "handoff")))
                      "lh-worker" nil t)))
    (set-buffer buf))
  (if (equal lh--mode "timer")
      (let ((end (+ (float-time) lh--seconds)))
        (setq lh--next-due (+ (float-time) lh--period))
        (setq lh--timer (run-at-time lh--period nil #'lh--tick))
        (while (< (float-time) end)
          (accept-process-output nil lh--period))
        (when (timerp lh--timer) (cancel-timer lh--timer))
        (thread-join worker)
        (let* ((sorted (sort (copy-sequence lh--lateness) #'<))
               (n (length sorted))
               (over16 (cl-count-if (lambda (x) (> x 16.0)) lh--lateness)))
          (when (= n 0) (princ "LH|starved|1\n"))
          (princ (format
                  (concat "LH|%d|bytes=%d|n=%d|mode=timer|"
                          "late-p50=%.3f|late-p95=%.3f|late-p99=%.3f|"
                          "late-max=%.3f|over16=%d\n")
                  lh--size (length lh--body) n
                  (lh--percentile sorted 0.5)
                  (lh--percentile sorted 0.95)
                  (lh--percentile sorted 0.99)
                  (if sorted (car (last sorted)) 0.0)
                  over16))))
    (let ((last (float-time))
          (stretches nil)
          (wakes nil)
          (gaps nil)
          (n 0)
          (done nil))
      (while (not done)
        (let ((item (channel-receive lh--rep)))
          (if (eq (car-safe item) 'stop)
              (progn (setq done t) (setq n (cdr item)))
            (let ((now (float-time)))
              (push (- (nth 1 item) (nth 0 item)) stretches)
              (push (- now (nth 1 item)) wakes)
              (push (- now last) gaps)
              (setq last now)))))
      (thread-join worker)
      (let ((st (sort (copy-sequence stretches) #'<))
            (wk (sort (copy-sequence wakes) #'<))
            (gp (sort (copy-sequence gaps) #'<))
            (over16 0))
        (dolist (g gaps) (when (> g 0.016) (cl-incf over16)))
        (princ (format
                (concat "LH|%d|bytes=%d|n=%d|mode=handoff|"
                        "stretch-p50=%.3f|stretch-p99=%.3f|stretch-max=%.3f|"
                        "wake-p50=%.3f|wake-p99=%.3f|wake-max=%.3f|"
                        "gap-p50=%.3f|gap-p99=%.3f|gap-max=%.3f|over16=%d\n")
                lh--size (length lh--body) n
                (* 1000 (lh--percentile st 0.5))
                (* 1000 (lh--percentile st 0.99))
                (* 1000 (if st (car (last st)) 0.0))
                (* 1000 (lh--percentile wk 0.5))
                (* 1000 (lh--percentile wk 0.99))
                (* 1000 (if wk (car (last wk)) 0.0))
                (* 1000 (lh--percentile gp 0.5))
                (* 1000 (lh--percentile gp 0.99))
                (* 1000 (if gp (car (last gp)) 0.0))
                over16))))))

(princ "LOCK HOLD done\n")

;;; lock_hold.el ends here
