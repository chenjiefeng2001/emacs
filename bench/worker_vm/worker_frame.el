;;; worker_frame.el --- frame-and-forward: parse whole replies on a worker -*- lexical-binding: t; -*-
;;
;; Run under the worker build, from the source tree:
;;
;;   WF_ARM=frame-yield taskset -c 4 ./src/emacs -Q --batch \
;;     -l bench/worker_vm/worker_frame.el
;;
;; Section 28 showed that a burst of large eglot replies stalls the main
;; thread inside json-parse-buffer, not in batching.  The minimal fix is
;; to make the UI-side process filter only frame messages and forward
;; the raw body to a worker, which parses whole messages and yields
;; between them.  This bench prototypes exactly that split.
;;
;; The UI sends K JSON strings to an isolated worker over a channel (the
;; equivalent of a cheap frame-and-forward step), then behaves like an
;; idle event loop: tiny edits and thread-yield.  The worker parses each
;; string and yields after each one in the frame-yield arm, or never in
;; the frame-tight arm.  The inline arm parses the same K payloads on the
;; main thread as a control.  UI waits are read from the worker-VM
;; counters (section 10.1, 10.2), so they measure lock contention only.
;;
;; WF_ARM selects one arm (or a comma-separated list); each arm is meant
;; to run in a fresh process.  WF_SECONDS sets the UI spin length.

(require 'cl-lib)

;; Optional MPS pause-time override, e.g. WF_PAUSE=0.001.
(when (and (getenv "WF_PAUSE") (fboundp 'igc--set-pause-time))
  (igc--set-pause-time (string-to-number (getenv "WF_PAUSE")))
  (princ (format "WF|pause|seconds=%s\n" (getenv "WF_PAUSE"))))

(defvar wf--gaps nil)

(defvar wf--payload nil
  "One JSON document shaped like a documentSymbol reply.")

(defun wf--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :detail "int"
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 60))
        :selectionRange (list :start (list :line i :character 11)
                              :end (list :line i :character 23))))

(defun wf--build-payload ()
  "Return a documentSymbol-shaped JSON array of about 65-70 KB."
  (json-serialize (vconcat (cl-loop for i below 320 collect (wf--symbol i)))
                  :null-object nil :false-object :json-false))

(defun wf--parse (payload)
  (with-temp-buffer
    (insert payload)
    (goto-char (point-min))
    (json-parse-buffer :object-type 'plist
                       :null-object nil
                       :false-object :json-false)))

(defun wf--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun wf--counter-names ()
  '((waits . worker-ui-lock-waits)
    (wait-us . worker-ui-lock-wait-us)
    (wait-max-us . worker-ui-lock-wait-max-us)
    (blocks . worker-ui-lock-blocks)
    (block-us . worker-ui-lock-block-us)
    (spin-us . worker-ui-lock-spin-us)
    (handoffs . worker-ui-handoffs)))

(defun wf--counters ()
  (let ((result nil))
    (dolist (entry (wf--counter-names))
      (push (cons (car entry) (funcall (cdr entry))) result))
    (nreverse result)))

(defun wf--counter-report (tag before after)
  (let ((waits (- (cdr (assq 'waits after)) (cdr (assq 'waits before))))
        (wait-us (- (cdr (assq 'wait-us after)) (cdr (assq 'wait-us before))))
        (blocks (- (cdr (assq 'blocks after)) (cdr (assq 'blocks before))))
        (block-us (- (cdr (assq 'block-us after)) (cdr (assq 'block-us before))))
        (spin-us (- (cdr (assq 'spin-us after)) (cdr (assq 'spin-us before))))
        (handoffs (- (cdr (assq 'handoffs after)) (cdr (assq 'handoffs before))))
        (max-us (cdr (assq 'wait-max-us after)))
        (max-before (cdr (assq 'wait-max-us before))))
    (princ (format
            "WF|%s|lock|waits=%d|mean=%.1f|max=%d|new-max=%s|blocks=%d|block-us=%d|spin-us=%d|handoffs=%d\n"
            tag waits (/ (if (zerop waits) 0 wait-us) (max 1 waits))
            max-us (if (> max-us max-before) "yes" "no")
            blocks block-us spin-us handoffs))))

(defun wf--gaps-report (tag values)
  (let* ((sorted (sort (copy-sequence values) #'<))
         (n (length sorted)))
    (when (> n 0)
      (princ (format "WF|%s|work|n=%d|p50=%.2f|p99=%.2f|max=%.2f\n"
                     tag n
                     (* 1000 (wf--percentile sorted 0.5))
                     (* 1000 (wf--percentile sorted 0.99))
                     (* 1000 (car (last sorted))))))))

(defun wf--parse-report (tag times)
  (let* ((sorted (sort (copy-sequence times) #'<))
         (n (length sorted)))
    (when (> n 0)
      (princ (format "WF|%s|parse|n=%d|mean=%.2f|p50=%.2f|p99=%.2f|max=%.2f\n"
                     tag n
                     (/ (cl-reduce #'+ times) n)
                     (wf--percentile sorted 0.5)
                     (wf--percentile sorted 0.99)
                     (car (last sorted)))))))

(defun wf--spin (seconds)
  "Do tiny edits for SECONDS, yielding the global lock each iteration."
  (let ((end (+ (float-time) seconds))
        (last (float-time)))
    (with-temp-buffer
      (while (< (float-time) end)
        (insert "x")
        (delete-char -1)
        (let ((now (float-time)))
          (push (- now last) wf--gaps)
          (setq last now))
        (thread-yield)))))

(defun wf--timed-parse (payload)
  (let ((t0 (float-time)))
    (wf--parse payload)
    (* 1000 (- (float-time) t0))))

(defun wf--worker (queue k yield)
  "Receive K payloads from QUEUE, parse each, return (N . TIMES).
Yield after each parse when YIELD is non-nil."
  (let ((n 0)
        (times nil))
    (dotimes (_ k)
      (let ((msg (channel-receive queue)))
        (push (wf--timed-parse msg) times)
        (setq n (1+ n))
        (when yield
          (thread-yield))))
    (cons n (nreverse times))))

(defun wf--spin-step ()
  "One tiny edit and one yield, like a filter returning to the event loop."
  (with-temp-buffer
    (insert "x")
    (delete-char -1))
  (thread-yield))

(defun wf--arm-worker (tag k yield seconds)
  (setq wf--gaps nil)
  (let* ((before (wf--counters))
         (queue (make-channel))
         (worker (make-thread
                  (lambda () (wf--worker queue k yield))
                  tag nil t))
         (parses 0)
         (times nil))
    (dotimes (_ k)
      (channel-send queue wf--payload)
      ;; Each send stands for one framed chunk forwarded by the process
      ;; filter; returning to the event loop gives the worker a chance to
      ;; acquire the lock.
      (wf--spin-step))
    (wf--spin seconds)
    (let ((result (thread-join worker)))
      (setq parses (car result)
            times (cdr result)))
    (let ((after (wf--counters)))
      (wf--counter-report tag before after)
      (wf--gaps-report tag (nreverse wf--gaps))
      (wf--parse-report tag times)
      (princ (format "WF|%s|parses=%d|k=%d\n" tag parses k)))))

(defun wf--arm-inline (tag k seconds)
  (setq wf--gaps nil)
  (let ((before (wf--counters))
        (times nil))
    (dotimes (_ k)
      (push (wf--timed-parse wf--payload) times))
    (wf--spin seconds)
    (let ((after (wf--counters)))
      (wf--counter-report tag before after)
      (wf--gaps-report tag (nreverse wf--gaps))
      (wf--parse-report tag (nreverse times))
      (princ (format "WF|%s|k=%d\n" tag k)))))

(setq wf--payload (wf--build-payload))
(princ (format "WF|payload|bytes=%d\n" (length wf--payload)))
(wf--parse-report "standalone"
                  (let (times)
                    (dotimes (_ 50)
                      (push (wf--timed-parse wf--payload) times))
                    times))

(let* ((spec (or (getenv "WF_ARM")
                 "inline,frame-tight,frame-yield"))
       (k (if (getenv "WF_K")
              (string-to-number (getenv "WF_K"))
            32))
       (seconds (if (getenv "WF_SECONDS")
                    (string-to-number (getenv "WF_SECONDS"))
                 0.6)))
  (dolist (name (split-string spec "," t))
    (cond ((equal name "inline")
           (wf--arm-inline name k seconds))
          ((equal name "frame-tight")
           (wf--arm-worker name k nil seconds))
          ((equal name "frame-yield")
           (wf--arm-worker name k t seconds))
          (t (error "Unknown WF_ARM %s" name)))
    (accept-process-output nil 0.05))
  (princ "WORKER FRAME done\n"))

;;; worker_frame.el ends here
