;;; eglot_burst.el --- queued large replies through the jsonrpc filter -*- lexical-binding: t; -*-
;;
;; Run under the worker build, with clangd on PATH:
;;
;;   taskset -c 4 ./src/emacs -Q --batch -L lisp/progmodes \
;;     -l bench/worker_vm/eglot_burst.el
;;
;; Section 26 measured single eglot replies.  The open question was a
;; burst: if many large documentSymbol replies are requested at once,
;; can the UI thread be locked out for longer than one reply?  JSON
;; parsing happens in `jsonrpc--process-filter', on the main thread and
;; under the global lock; logging and dispatch happen from timers that
;; only run once the filter returns.  This bench sends K requests
;; back-to-back and drains them, while measuring three things:
;;
;;   - the wall time of each `jsonrpc--process-filter' call, and how
;;     many JSON messages each call parsed (batching);
;;   - the lateness of a repeating 5 ms timer, which is how long the
;;     main thread went without running Lisp while the stream drained;
;;   - the wall time to receive all K replies.
;;
;; It is still batch, not the pty UI measurement of section 10, so it
;; makes no UI p99 claim.  It measures main-thread lock-hold proxies.
;;
;; Rounds are interleaved: every K runs with the JSONRPC events log
;; both off and on, and the events buffer is cleared at the start of
;; each logging-on round.  Every combination repeats EB_ROUNDS times
;; (default 3).

(require 'eglot)
(require 'cl-lib)

;; Optional MPS pause-time override, e.g. EB_PAUSE=0.001.  Section 30
;; shows that the default 10 ms target produces the 18-22 ms tails.
(when (and (getenv "EB_PAUSE") (fboundp 'igc--set-pause-time))
  (igc--set-pause-time (string-to-number (getenv "EB_PAUSE")))
  (princ (format "EBG|pause|seconds=%s\n" (getenv "EB_PAUSE"))))

(defvar egb--filter-times nil
  "Milliseconds spent in each `jsonrpc--process-filter' call.")

(defvar egb--filter-msgs nil
  "JSON messages parsed in each `jsonrpc--process-filter' call.")

(defvar egb--read-times nil
  "Milliseconds spent in each `jsonrpc--json-read' call.")

(defvar egb--json-reads 0
  "Number of JSON messages parsed since the last reset.")

(defvar egb--ticks nil
  "Timestamps of the 5 ms timer while a drain is running.")

(defvar egb--done 0
  "Replies received in the current burst.")

(defvar egb--rounds (string-to-number (or (getenv "EB_ROUNDS") "3")))

(defvar egb--burst-sizes '(1 8 32 64))

(defun egb--write-fixture (file)
  (with-temp-file file
    (insert "struct big {\n")
    (dotimes (i 60)
      (insert (format "  int member_%02d;\n" i)))
    (insert "};\n\n")
    (dotimes (i 240)
      (insert (format
               "static int function_%03d(int a, int b) { return a * %d + b; }\n"
               i (1+ i))))
    (insert "\nint main(void) {\n"
            "  struct big value;\n"
            "  int total = value.member_;\n"
            "  return total;\n"
            "}\n")))

(defun egb--set-logging (server on)
  "Turn the JSONRPC events log for SERVER ON or off, clearing it when on."
  (setf (slot-value server '-events-buffer-config)
        (if on '(:size 2000000 :format full) '(:size 0 :format full)))
  (when on
    (with-current-buffer (jsonrpc-events-buffer server)
      (let ((inhibit-read-only t))
        (erase-buffer)))))

(defun egb--doc-symbol-params ()
  (list :textDocument (eglot--TextDocumentIdentifier)))

(defun egb--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun egb--tick ()
  (push (float-time) egb--ticks))

(defun egb--gaps (ticks)
  "Return the gaps between consecutive entries of TICKS, in seconds.
TICKS is newest first, as built by pushes."
  (let ((times (reverse ticks))
        (gaps nil))
    (while (cdr times)
      (push (- (cadr times) (car times)) gaps)
      (setq times (cdr times)))
    (nreverse gaps)))

(defun egb--advice-filter (orig proc string)
  (let ((t0 (float-time))
        (reads egb--json-reads))
    (prog1 (funcall orig proc string)
      (push (* 1000.0 (- (float-time) t0)) egb--filter-times)
      (push (- egb--json-reads reads) egb--filter-msgs))))

(defun egb--advice-read (orig &rest args)
  (let ((t0 (float-time)))
    (prog1 (apply orig args)
      (cl-incf egb--json-reads)
      (push (* 1000.0 (- (float-time) t0)) egb--read-times))))

(advice-add 'jsonrpc--process-filter :around #'egb--advice-filter)
(advice-add 'jsonrpc--json-read :around #'egb--advice-read)

(defun egb--report (tag k logging drain)
  "Print one burst report for TAG, K requests, LOGGING on or off, DRAIN ms."
  (let* ((ftimes (sort (copy-sequence egb--filter-times) #'<))
         (fmsgs (copy-sequence egb--filter-msgs))
         (gaps (egb--gaps egb--ticks))
         (gsorted (sort (copy-sequence gaps) #'<))
         (fn (length ftimes))
         (gn (length gsorted))
         (p (lambda (list p) (egb--percentile list p)))
         (over16 (cl-count-if (lambda (g) (> g 0.016)) gaps))
         (over5 (cl-count-if (lambda (g) (> g 0.005)) gaps))
         (fsum (cl-reduce #'+ ftimes :initial-value 0.0))
         (fmax (if ftimes (car (last ftimes)) 0.0))
         (mmax (if fmsgs (apply #'max fmsgs) 0))
         (rtimes (sort (copy-sequence egb--read-times) #'<))
         (rp99 (funcall p rtimes 0.99))
         (rmax (if rtimes (car (last rtimes)) 0.0)))
    (princ (format
            (concat "EGB|%s|k=%d|log=%s|filters=%d|reads=%d|"
                    "filter-p50=%.2f|filter-p99=%.2f|filter-max=%.2f|"
                    "filter-sum=%.2f|msgs-max=%d|read-p99=%.2f|read-max=%.2f|"
                    "gaps=%d|gap-p50=%.2f|gap-p99=%.2f|gap-max=%.2f|"
                    "over5=%d|over16=%d|done=%d|drain-ms=%.1f\n")
            tag k (if logging "on" "off") fn egb--json-reads
            (funcall p ftimes 0.5)
            (funcall p ftimes 0.99)
            fmax fsum mmax rp99 rmax
            gn
            (* 1000.0 (funcall p gsorted 0.5))
            (* 1000.0 (funcall p gsorted 0.99))
            (* 1000.0 (if gsorted (car (last gsorted)) 0.0))
            over5 over16 egb--done drain))))

(defun egb--burst (server k logging tag)
  "Send K documentSymbol requests at once and drain, reporting as TAG.
LOGGING selects the JSONRPC events log."
  (setq egb--filter-times nil
        egb--read-times nil
        egb--filter-msgs nil
        egb--json-reads 0
        egb--ticks nil
        egb--done 0)
  (egb--set-logging server logging)
  (let* ((params (egb--doc-symbol-params))
         (timer (run-at-time 0 0.005 #'egb--tick))
         (t0 (float-time))
         (deadline (+ t0 60))
         (drain 0.0))
    (unwind-protect
        (progn
          (dotimes (_ k)
            ;; Call the generic async path directly: `eglot--async-request'
            ;; cancels earlier same-hint requests and drops callbacks when
            ;; no hint is given, which would not model a queued burst.
            (jsonrpc-async-request
             server :textDocument/documentSymbol params
             :success-fn (lambda (_result) (cl-incf egb--done))
             :error-fn (lambda (&rest _) (cl-incf egb--done))
             :timeout-fn (lambda () (cl-incf egb--done))))
          (while (and (< egb--done k) (< (float-time) deadline))
            (accept-process-output nil 0.001))
          (setq drain (* 1000.0 (- (float-time) t0))))
      (cancel-timer timer))
    (egb--report tag k logging drain)))

(let* ((dir (file-name-as-directory (make-temp-file "eglot-burst-" t)))
       (file (expand-file-name "main.c" dir))
       (default-directory dir)
       (jsonrpc-default-request-timeout 30))
  (make-directory (expand-file-name ".git" dir))
  (egb--write-fixture file)
  (with-current-buffer (find-file-noselect file)
    (let* ((server (progn
                     (setq-local eglot-sync-connect t
                                 eglot-connect-timeout 30)
                     (apply #'eglot--connect (eglot--guess-contact))))
           (params (egb--doc-symbol-params)))
      (princ (format "EGB|connect|project=%s\n" (eglot--project server)))
      ;; Warm up clangd: the first pass builds the index, and the first
      ;; documentSymbol reply is much slower than steady state.
      (dotimes (_ 3)
        (eglot--request server :textDocument/documentSymbol params))
      (dotimes (round egb--rounds)
        (dolist (k egb--burst-sizes)
          (dolist (logging '(nil t))
            (egb--burst server k logging
                        (format "round%d-%s" round
                                (if logging "log" "nolog"))))))
      (eglot-shutdown server nil 3)
      (accept-process-output nil 1)))
  (delete-directory dir t))

(princ "EGB BURST done\n")
