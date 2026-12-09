;;; attr_pty_repro.el --- reproduce the worker chunk tail in a pty  -*- lexical-binding: t; -*-

;;; Commentary:

;; Minimal, dependency-free reproduction of the 20-40 ms chunk stalls
;; reported in WORKER_VM.md section 11.3.  It copies the shape of
;; bench/worker_vm/syntax_snapshot.el: the main thread builds a 100k-line
;; buffer, takes a `buffer-snapshot', and a worker thread flattens the
;; snapshot, inserts the text in 10k-char chunks, and runs `syntax-ppss'
;; in SS_PARSE_CHUNK-sized steps.  The main thread waits in
;; `accept-process-output', as the bench does.
;;
;; The same file run with `--batch' is clean, so it must be run under a
;; pty (see attr_pty_repro.sh).  Only the chunk timings are reported.
;;
;; Environment:
;;   PD_LOG         output file (default /tmp/pd.log)
;;   PD_LINES       source lines (default 100000)
;;   PD_CHUNK       parse chunk in chars (default 500)
;;   PD_BUILD       worker (default) or cross
;;   PD_MAINCAR     1 to call `syntax-ppss' on the main thread first
;;   PD_PRIME       none (default), collect, or step
;;   PD_NOTIMERS    1 to cancel all timers before the run
;;   PD_COMMIT      arena commit limit in bytes (default unlimited)

;;; Code:

(require 'cl-lib)

(defvar pd-log (or (getenv "PD_LOG") "/tmp/pd.log"))

(defun pd-emit (fmt &rest args)
  (with-temp-buffer
    (insert (apply #'format fmt args) "\n")
    (append-to-file (point-min) (point-max) pd-log)))

(defun pd-ms (t0) (* 1000.0 (- (float-time) t0)))
(defun pd-committed () (nth 2 (assoc "committed" (igc-info))))

(defun pd-build (n)
  (dotimes (i n)
    (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i))))

(defun pd-work (text chunk)
  (with-temp-buffer
    (emacs-lisp-mode)
    (let* ((n (length text)) (i 0))
      (while (< i n)
        (let ((end (min n (+ i 10000))))
          (insert (substring text i end))
          (setq i end))
        (thread-yield)))
    (let ((pos 1) (end (point-max)) (top nil) (parse 0.0) (gt5 0) (gt20 0))
      (while (< pos end)
        (setq pos (min end (+ pos chunk)))
        (let* ((t0 (float-time))
               (ms (progn (syntax-ppss pos) (pd-ms t0))))
          (setq parse (+ parse ms))
          (when (> ms 5.0)
            (setq gt5 (1+ gt5))
            (push (list pos (round (* 100.0 ms))) top))
          (when (> ms 20.0) (setq gt20 (1+ gt20))))
        (thread-yield))
      (list parse gt5 gt20 (reverse top)))))

(defun pd-worker (snap out chunk)
  (condition-case err
      (channel-send out (pd-work (buffer-snapshot-text snap) chunk))
    (error (channel-send out (list 'error err)))))

(let* ((build (or (getenv "PD_BUILD") "worker"))
       (maincar (equal (getenv "PD_MAINCAR") "1"))
       (prime (or (getenv "PD_PRIME") "none"))
       (notimers (equal (getenv "PD_NOTIMERS") "1"))
       (commit (getenv "PD_COMMIT"))
       (chunk (string-to-number (or (getenv "PD_CHUNK") "500")))
       (lines (string-to-number (or (getenv "PD_LINES") "100000")))
       (out (make-channel)))
  (when (and commit (fboundp 'igc--set-commit-limit))
    (igc--set-commit-limit (string-to-number commit)))
  (pd-emit "ENV batch=%s build=%s maincar=%s prime=%s commit=%s timers_before=%d"
           noninteractive build maincar prime (or commit "unlimited")
           (length timer-list))
  (when notimers
    (mapc #'cancel-timer (append timer-list timer-idle-list))
    (pd-emit "ENV timers_after=%d" (length timer-list)))
  (if (equal build "cross")
      (let* ((text (with-temp-buffer
                     (emacs-lisp-mode) (pd-build lines) (buffer-string)))
             (t-all (float-time))
             (th (make-thread (lambda () (channel-send out (pd-work text chunk)))
                              "pd" nil t)))
        (let ((deadline (+ (float-time) 120)))
          (while (and (not (channel-pending-p out)) (< (float-time) deadline))
            (accept-process-output nil 0.05)))
        (let ((r (channel-receive out)))
          (thread-join th)
          (pd-emit "RESULT build=cross total=%.1f committed=%s r=%s"
                   (pd-ms t-all) (pd-committed) (prin1-to-string r))))
    (with-temp-buffer
      (emacs-lisp-mode)
      (pd-build lines)
      (let* ((snap (buffer-snapshot))
             (main-car (and maincar (car (syntax-ppss (point-max)))))
             (t-all (float-time))
             (c0 (pd-committed))
             (th nil))
        (cond ((equal prime "collect")
               (igc--collect)
               (pd-emit "PRIME collect committed=%s" (pd-committed)))
              ((equal prime "step")
               (let ((guard 0))
                 (while (and (< guard 10000) (igc--arena-step 0.005 1))
                   (setq guard (1+ guard))))
               (pd-emit "PRIME step n=%d committed=%s" guard (pd-committed))))
        (setq c0 (pd-committed))
        (setq th (make-thread (lambda () (pd-worker snap out chunk)) "pd" nil t))
        (pd-emit "BEFORE committed=%s main_car=%s" c0 main-car)
        (let ((deadline (+ (float-time) 120)))
          (while (and (not (channel-pending-p out)) (< (float-time) deadline))
            (accept-process-output nil 0.05)))
        (let ((r (channel-receive out)))
          (thread-join th)
          (pd-emit "RESULT build=worker total=%.1f committed=%s r=%s"
                   (pd-ms t-all) (pd-committed) (prin1-to-string r)))))))
(kill-emacs 0)

;;; attr_pty_repro.el ends here
