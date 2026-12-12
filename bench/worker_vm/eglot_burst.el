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
;; shows that the default 10 ms target produces the 18-22 ms tails.  An
;; empty value means "leave the default": `string-to-number' would turn
;; it into 0, which disables the target and stalls the UI for hundreds
;; of milliseconds (see section 31.3).
(let ((pause (getenv "EB_PAUSE")))
  (when (and pause (not (equal pause "")) (fboundp 'igc--set-pause-time))
    (igc--set-pause-time (string-to-number pause))
    (princ (format "EBG|pause|seconds=%s\n" pause))))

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

(defvar egb--burst-sizes
  (if (getenv "EB_SIZES")
      (mapcar #'string-to-number (split-string (getenv "EB_SIZES") "," t))
    '(1 8 32 64)))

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

;; Section 40: per-collection scan counts instead of window averages.
;; Section 39.5 showed that one window can mix the collector's two
;; modes, so an average over a burst is not a collection's cost.
;; `igc--scan-totals' reads the monotonic scan counters without
;; draining the MPS queue, so reading it after each JSON message does
;; not run finalizers or change what the burst allocates.  A collection
;; triggered by allocation finishes before control returns, so each
;; positive difference is the work of the collections completed in
;; that interval.

(defvar egb--evdist (equal (getenv "EB_EVDIST") "1")
  "Non-nil when per-collection samples are collected.")

(defvar egb--evsamples nil
  "One [REFS OBJS BYTES] per reply interval that completed a collection.")

(defvar egb--evstate nil
  "Vector [REFS OBJS BYTES] at the last `egb--evsample-poll'.")

(defun egb--evsample-reset ()
  (setq egb--evstate (igc--scan-totals)
        egb--evsamples nil))

(defun egb--evsample-poll ()
  (let* ((s (igc--scan-totals))
         (st egb--evstate)
         (d (- (aref s 0) (aref st 0))))
    (when (> d 0)
      (push (vector d (- (aref s 1) (aref st 1))
                    (- (aref s 2) (aref st 2)))
            egb--evsamples)
      (setq egb--evstate s))))

(defun egb--evsample-report (tag)
  "Print the per-collection reference distribution collected under TAG.
A sample is one reply interval, so a collection that costs two
intervals' worth of allocations is still reported as one number; the
mode classes make that visible instead of averaging it away."
  (let* ((all egb--evsamples)
         (refs (sort (mapcar (lambda (v) (aref v 0)) all) #'<))
         (cheap 0) (mid 0) (big 0))
    (dolist (r refs)
      (cond ((< r 150000) (cl-incf cheap))
            ((< r 400000) (cl-incf mid))
            (t (cl-incf big))))
    (princ (format (concat "EGB|%s|evdist|colls=%d|"
                           "refs-min=%d|refs-p50=%d|refs-p95=%d|refs-max=%d|"
                           "cheap=%d|mid=%d|big=%d\n")
                   tag (length all)
                   (if refs (car refs) 0)
                   (if refs (egb--percentile refs 0.5) 0)
                   (if refs (egb--percentile refs 0.95) 0)
                   (if refs (car (last refs)) 0)
                   cheap mid big))))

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
      (push (* 1000.0 (- (float-time) t0)) egb--read-times)
      ;; Section 40: one sample per decoded message.  The success
      ;; callbacks run when jsonrpc dispatches the parsed queue, which
      ;; may be a whole process-filter chunk later, so polling there is
      ;; coarser than polling the decode itself.
      (when (and egb--evdist egb--evstate)
        (egb--evsample-poll)))))

(advice-add 'jsonrpc--process-filter :around #'egb--advice-filter)
(advice-add 'jsonrpc--json-read :around #'egb--advice-read)

;; Optional frame-and-forward decode, section 31.  With EB_DECODE=worker
;; the process filter only frames messages and forwards the raw body to
;; an isolated worker; the worker parses and yields after each message,
;; and a UI timer drains and dispatches the results.  The default path
;; is untouched.
(defvar egf--req nil)
(defvar egf--rep nil)
(defvar egf--conn nil)
(defvar egf--worker nil)
(defvar egf--timer nil)
(defvar egf--parse-times nil)
(defvar egf--forwarded 0)
(defvar egf--forward-times nil)
(defvar egf--drain-times nil)

;; Section 32: chunked decode.  A top-level result array is split at
;; element boundaries and each chunk is parsed on its own, with a yield
;; between chunks, so one collection cannot hold the lock for a whole
;; 67 KB reply.  The scanner yields every EB_SCAN_YIELD structural
;; tokens for the same reason.
;;
;; An isolated VM must not switch buffers: the buffer-local value cache
;; (`where'/`valcell'/`defcell') is process-global while the forwarding
;; slot is per-VM, so a worker parked in a temp buffer makes the next
;; main-thread buffer switch write the main buffer's hook list into the
;; default cell (bench/worker_vm/blv_corrupt.el).  The parse therefore
;; runs in one pre-created scratch buffer, which is also the worker's
;; initial current buffer, and neither the buffer nor the scanner
;; touches a buffer-local forwarded variable (`case-fold-search'
;; included).
(defvar egf--chunk-size (string-to-number (or (getenv "EB_CHUNK") "8192")))
(defvar egf--scan-yield (string-to-number (or (getenv "EB_SCAN_YIELD") "256")))
(defvar egf--chunk-yield (not (equal (getenv "EB_YIELD") "0")))
(defvar egf--lean (equal (getenv "EB_LEAN") "1")
  "Section 37: send only the reply id, not the decoded graph or body.
This isolates the cost of retaining decoded replies in the channel queue
from the cost of the worker VM itself.")
(defvar egf--chunk-counts nil)
(defvar egf--scan-times nil)
(defvar egf--cpu-times nil)
(defvar egf--start-times nil
  "Section 35: absolute CPU-clock time at which each worker parse began.")
(defvar egf--end-times nil
  "Section 35: absolute CPU-clock time at which each worker parse ended.")
(defvar egf--gc-events nil
  "Section 35: MPS collections reported for the current burst.")
(defvar egf--thread-times nil
  "Section 36: worker-thread-only CPU per reply, in ms.")
(defvar egf--scan-deltas nil
  "Section 37: (REFS OBJS BYTES) the collector scanned per reply.")
(defvar egf--chunked-fallback 0)
(defvar egf--scratch nil)
;; Written in the worker VM and shipped back with each reply, because a
;; worker `setq' of a plain global is invisible to the main VM.
(defvar egf--last-chunks 0)
(defvar egf--last-scan 0.0)
(defvar egf--last-fallback 0)

(defun egf--result-array ()
  "Locate the top-level result array in the current unibyte buffer.
Return (OPEN CLOSE COMMAS), where OPEN is the position of `[', CLOSE
is the position just past the matching `]', and COMMAS is the list of
element-separator positions.  Return nil when the body is not shaped
like a reply with an array result.  Yields while scanning."
  (goto-char (point-min))
  ;; `search-forward' honours `case-fold-search', and the worker must
  ;; not let-bind it (that would swap the shared buffer-local cache), so
  ;; verify the matched text case-sensitively instead.
  (let ((found nil))
    (while (and (not found) (search-forward "\"result\":" nil t))
      (when (equal (buffer-substring-no-properties
                    (match-beginning 0) (match-end 0))
                   "\"result\":")
        (setq found t)))
    (when (and found
               (progn (skip-chars-forward " \t\r\n") (eq (char-after) ?\[)))
      (let ((open (point)) (depth 0) (commas nil) (n 0) (close nil))
        (while (and (not close)
                    (re-search-forward
                     "\"\\(?:[^\"\\\\]\\|\\\\.\\)*\"\\|[][{},]" nil t))
          (let ((c (char-after (match-beginning 0))))
            (cond ((= c ?\") nil)
                  ((or (= c ?\[) (= c ?{)) (cl-incf depth))
                  ((or (= c ?\]) (= c ?}))
                   (cl-decf depth)
                   (when (and (= c ?\]) (zerop depth)) (setq close (point))))
                  ((= depth 1) (push (1- (point)) commas))))
          (cl-incf n)
          (when (zerop (mod n egf--scan-yield))
            (thread-yield)))
        (when close
          (list open close (nreverse commas)))))))

(defun egf--parse-chunked (body)
  "Parse BODY, splitting a large top-level result array into chunks.
Falls back to a whole-body parse when the shape does not match."
  (let ((buf (if (and egf--scratch (buffer-live-p egf--scratch))
                 egf--scratch
               (generate-new-buffer " *egf-parse*"))))
    (with-current-buffer buf
      (unless (eq buf egf--scratch)
        (set-buffer-multibyte nil))
      (erase-buffer)
      (insert body)
      (setq egf--last-chunks 0 egf--last-scan 0.0 egf--last-fallback 0)
      (let* ((t0 (float-time))
             (loc (egf--result-array))
             (scan (* 1000.0 (- (float-time) t0))))
        (setq egf--last-scan scan)
        (if (not loc)
            (progn
              (setq egf--last-fallback 1)
              (json-parse-string body :object-type 'plist
                                 :null-object nil :false-object :json-false))
          (let* ((open (nth 0 loc))
                 (close (nth 1 loc))
                 (commas (nth 2 loc))
                 (starts (cons (1+ open) (mapcar #'1+ commas)))
                 (ends (append commas (list (1- close))))
                 (chunks nil)
                 (cur nil))
            ;; Group adjacent elements while a chunk stays under the
            ;; size limit, so a chunk is a complete JSON array.
            (cl-loop for s in starts for e in ends do
                     (if (and cur (<= (- e (car cur)) egf--chunk-size))
                         (setcdr cur e)
                       (when cur (push cur chunks))
                       (setq cur (cons s e))))
            (when cur (push cur chunks))
            (setq chunks (nreverse chunks))
            (setq egf--last-chunks (length chunks))
            (let ((acc nil))
              (dolist (ch chunks)
                (let ((text (concat "["
                                    (buffer-substring-no-properties
                                     (car ch) (cdr ch))
                                    "]")))
                  (setq acc (nconc acc (append
                                        (json-parse-string
                                         text :object-type 'plist
                                         :null-object nil
                                         :false-object :json-false)
                                        nil))))
                (thread-yield))
              (let* ((head (buffer-substring-no-properties
                            (point-min) (1+ open)))
                     (tail (buffer-substring-no-properties close (point-max)))
                     (msg (json-parse-string
                           (concat head "]" tail)
                           :object-type 'plist
                           :null-object nil :false-object :json-false)))
                (plist-put msg :result (vconcat acc))))))))))

(defun egf--parse-chunked-c (body)
  "Parse BODY, splitting with the C helper `json--split-result-array'.
Unlike `egf--parse-chunked', the element scan is not Elisp: it costs
microseconds instead of tens of milliseconds, and it does not touch a
buffer at all."
  (setq egf--last-chunks 0 egf--last-scan 0.0 egf--last-fallback 0)
  (let* ((t0 (float-time))
         (loc (json--split-result-array body egf--chunk-size))
         (scan (* 1000.0 (- (float-time) t0))))
    (setq egf--last-scan scan)
    (if (not loc)
        (progn
          (setq egf--last-fallback 1)
          (json-parse-string body :object-type 'plist
                             :null-object nil :false-object :json-false))
      (let* ((open (nth 0 loc))
             (close (nth 1 loc))
             (chunks (nth 2 loc))
             (acc nil))
        (setq egf--last-chunks (length chunks))
        (dolist (ch chunks)
          (let ((text (concat "["
                              (substring body (car ch) (cdr ch))
                              "]")))
            (setq acc (nconc acc (append
                                  (json-parse-string
                                   text :object-type 'plist
                                   :null-object nil :false-object :json-false)
                                  nil))))
          (when egf--chunk-yield
            (thread-yield)))
        (let* ((head (substring body 0 (1+ open)))
               (tail (substring body close))
               (msg (json-parse-string
                     (concat head "]" tail)
                     :object-type 'plist
                     :null-object nil :false-object :json-false)))
          (plist-put msg :result (vconcat acc)))))))

(defun egf--worker-parse (body)
  (let ((mode (or (getenv "EB_PARSE") "buffer")))
    (cond ((equal mode "chunked") (egf--parse-chunked body))
          ((and (equal mode "c") (fboundp 'json--split-result-array))
           (egf--parse-chunked-c body))
          ((equal mode "string")
           (json-parse-string body :object-type 'plist
                              :null-object nil :false-object :json-false))
          (t
           (with-temp-buffer
             (set-buffer-multibyte nil)
             (insert body)
             (goto-char (point-min))
             (json-parse-buffer :object-type 'plist
                                :null-object nil :false-object :json-false))))))

(defun egf--thread-cpu ()
  "Return this thread's own CPU seconds, or nil if unavailable.

`get-internal-run-time' and `igc--clock' both report process CPU time,
summed over threads.  /proc/thread-self/schedstat names the *calling*
thread and its first field is nanoseconds on a CPU, so the difference
of two samples excludes the UI thread.  That is what tells a real
collector pause apart from process CPU that some other thread burned
inside the same window.  (The `stat' file would work too, but its
utime/stime are in 10 ms ticks.)"
  (when (file-exists-p "/proc/thread-self/schedstat")
    (with-temp-buffer
      (insert-file-contents "/proc/thread-self/schedstat")
      (goto-char (point-min))
      (/ (string-to-number (car (split-string (buffer-string))))
         1e9))))

(defun egf--worker-loop (req rep)
  (let (done)
    (while (not done)
      (let ((item (channel-receive req)))
        (if (eq item 'stop)
            (setq done t)
          (let* ((body (nth 0 item))
                 ;; Section 36: this thread's own CPU, sampled before
                 ;; the timed window so the /proc read is outside it.
                 (tc0 (and (getenv "EB_TCPU") (egf--thread-cpu)))
                 ;; Section 35: CPU-clock stamps in the same domain as
                 ;; the MPS message clock, so a reply's window can be
                 ;; intersected with a collection window exactly.
                 (c0 (and (getenv "EB_IGC")
                          (fboundp 'igc--clock)
                          (igc--clock)))
                 ;; Section 37: scan work the collector did in this
                 ;; window, process-wide.  The worker allocates almost
                 ;; all of it, so the delta is comparable with the
                 ;; synthetic numbers in gc_cost.el.
                 (s0 (and (getenv "EB_IGC")
                          (fboundp 'igc--scan-counts)
                          (igc--scan-counts)))
                 (t0 (float-time))
                 (rt0 (get-internal-run-time))
                 (message (condition-case nil
                              (egf--worker-parse body)
                            (error nil)))
                 (c1 (and c0 (igc--clock)))
                 (s1 (and s0 (igc--scan-counts)))
                 (ms (* 1000.0 (- (float-time) t0)))
                 ;; Section 34: process CPU time spent while the parse
                 ;; ran.  Wall time much larger than this with no MPS
                 ;; collection means the thread was not running.
                 (cpu (* 1000.0 (- (float-time (get-internal-run-time))
                                   (float-time rt0))))
                 ;; Section 36: the same interval, but only this
                 ;; thread, so a UI-thread contribution cannot inflate
                 ;; it.
                 (tcpu (and tc0
                            (* 1000.0 (- (egf--thread-cpu) tc0)))))
            (channel-send rep (list (unless egf--lean body) ms
                                    (if egf--lean
                                        (and (listp message)
                                             (plist-get message :id))
                                      message)
                                    egf--last-chunks
                                    egf--last-scan egf--last-fallback cpu
                                    c0 c1 tcpu s0 s1))
            (thread-yield)))))))

(defun egf--drain ()
  (when egf--conn
    (while (channel-pending-p egf--rep)
      (let* ((item (channel-receive egf--rep))
             (body (nth 0 item))
             (ms (nth 1 item))
             (message (nth 2 item)))
        (push ms egf--parse-times)
        (push (nth 3 item) egf--chunk-counts)
        (push (nth 4 item) egf--scan-times)
        (push (nth 6 item) egf--cpu-times)
        (push (nth 7 item) egf--start-times)
        (push (nth 8 item) egf--end-times)
        (when (nth 9 item)
          (push (nth 9 item) egf--thread-times))
        (when (and (nth 10 item) (nth 11 item))
          (push (cl-loop for i from 0 to 2
                         collect (- (nth i (nth 11 item)) (nth i (nth 10 item))))
                egf--scan-deltas))
        (cl-incf egf--chunked-fallback (nth 5 item))
        (push (float-time) egf--drain-times)
        ;; Do not call `jsonrpc-connection-receive' here: the bench
        ;; only needs to know when a reply was decoded, and a sync
        ;; continuation would have to throw from this timer.  Count
        ;; replies (messages with an id) instead.
        (when (and message (or egf--lean (plist-get message :id)))
          (cl-incf egb--done))))))

(defun egf--process-filter (proc string)
  "Frame messages for PROC and forward bodies to the decode worker."
  (let ((t0 (float-time))
        (reads egf--forwarded))
    (prog1 (egf--filter-body proc string)
      (push (* 1000.0 (- (float-time) t0)) egb--filter-times)
      (push (- egf--forwarded reads) egb--filter-msgs))))

(defun egf--filter-body (proc string)
  ;; Re-entering the filter would inspect a partially framed buffer, so
  ;; defer instead, the way `jsonrpc--process-filter' does.
  (if jsonrpc--in-process-filter
      (run-at-time 0 nil #'egf--process-filter proc string)
    (when (buffer-live-p (process-buffer proc))
    (with-current-buffer (process-buffer proc)
      (let* ((conn (process-get proc 'jsonrpc-connection))
             (expected-bytes (jsonrpc--expected-bytes conn)))
        (setq egf--conn conn)
        (save-excursion
          (goto-char (process-mark proc))
          (let ((inhibit-read-only t)) (insert string))
          (set-marker (process-mark proc) (point)))
        (unwind-protect
            (let (done)
              (while (not done)
                (cond
                 ((not expected-bytes)
                  (setq expected-bytes
                        (and (search-forward-regexp
                              (rx bol "Content-Length: " (group (+ digit))
                                  "\r\n"
                                  (* (* (not (in ":\n"))) ": "
                                     (* (not (in "\r\n"))) "\r\n")
                                  "\r\n")
                              (+ (point) 100)
                              t)
                             (string-to-number (match-string 1))))
                  (unless expected-bytes
                    (setq done :waiting)))
                 (t
                  (let ((available-bytes (- (position-bytes (process-mark proc))
                                            (position-bytes (point)))))
                    (cond
                     ((>= available-bytes expected-bytes)
                      (let* ((message-end
                              (byte-to-position
                               (+ (position-bytes (point)) expected-bytes)))
                             (body (buffer-substring-no-properties
                                    (point) message-end)))
                        (channel-send egf--req (list body))
                        (cl-incf egf--forwarded)
                        (push (float-time) egf--forward-times)
                        (goto-char message-end)
                        (let ((inhibit-read-only t))
                          (delete-region (point-min) (point)))
                        (setq expected-bytes nil)))
                     (t (setq done :waiting))))))))
          (setf (jsonrpc--expected-bytes conn) expected-bytes)))
      ;; Do not wait for the next timer tick to collect what the worker
      ;; may already have decoded.
      (run-at-time 0 nil #'egf--drain)))))

(defun egf--start ()
  (setq egf--req (make-channel)
        egf--rep (make-channel)
        ;; The chunked decoder runs here.  A fresh buffer has an empty
        ;; `local_var_alist', so the `set_buffer_internal_2' that runs
        ;; at every thread switch finds no forwarded local to
        ;; re-reference and cannot move the shared buffer-local cache.
        egf--scratch (generate-new-buffer " *egf-parse*")
        egf--worker nil)
  (with-current-buffer egf--scratch
    (set-buffer-multibyte nil))
  (let ((buf (current-buffer)))
    (unwind-protect
        (progn
          (set-buffer egf--scratch)
          (setq egf--worker
                (make-thread
                 (lambda () (egf--worker-loop egf--req egf--rep))
                 "egf-worker" nil t)))
      (set-buffer buf)))
  (setq egf--timer (run-at-time 0 0.005 #'egf--drain))
  (advice-add 'jsonrpc--process-filter :override #'egf--process-filter))

(defun egf--stop ()
  (when egf--timer (cancel-timer egf--timer))
  (advice-remove 'jsonrpc--process-filter #'egf--process-filter)
  (when egf--worker
    (channel-send egf--req 'stop)
    (thread-join egf--worker)))

(defun egf--report (tag)
  (let* ((raw (copy-sequence egf--parse-times))
         (rawcpu (copy-sequence egf--cpu-times))
         (times (sort (copy-sequence raw) #'<))
         (chunks (sort (copy-sequence egf--chunk-counts) #'<))
         (scans (sort (copy-sequence egf--scan-times) #'<))
         (slack (sort (cl-loop for w in raw for c in rawcpu
                               collect (- w c))
                      #'<))
         (cpus (sort (copy-sequence rawcpu) #'<))
         (maxw (cl-loop for w in raw maximize w))
         ;; The CPU time of the reply with the largest wall time.  p99
         ;; wall and p99 CPU are quantiles of different replies, so the
         ;; pair below is the one that actually decomposes the tail.
         (cpumax (cl-loop for w in raw for c in rawcpu
                          when (= w maxw) return c))
         (n (length times)))
    (when (> n 0)
      (princ (format (concat "EGW|%s|worker-parse|mode=%s|n=%d|p50=%.2f|"
                             "p99=%.2f|max=%.2f|forwarded=%d|"
                             "chunks-max=%d|scan-p99=%.2f|fallback=%d|"
                             "cpu-p99=%.2f|cpu-max=%.2f|"
                             "slack-p99=%.2f|slack-max=%.2f|"
                             "cpu-at-max=%.2f|slack-at-max=%.2f\n")
                     tag (or (getenv "EB_PARSE") "buffer")
                     n
                     (egb--percentile times 0.5)
                     (egb--percentile times 0.99)
                     (car (last times))
                     egf--forwarded
                     (if chunks (car (last chunks)) 0)
                     (if scans (egb--percentile scans 0.99) 0.0)
                     egf--chunked-fallback
                     (if cpus (egb--percentile cpus 0.99) 0.0)
                     (if cpus (car (last cpus)) 0.0)
                     (if slack (egb--percentile slack 0.99) 0.0)
                     (if slack (car (last slack)) 0.0)
                     (or cpumax 0.0)
                     (- maxw (or cpumax 0.0)))))
    (let* ((fwd (nreverse (copy-sequence egf--forward-times)))
           (drn (nreverse (copy-sequence egf--drain-times))))
      (when fwd
        (let* ((gaps (let (out (l fwd))
                       (while (cdr l)
                         (push (- (cadr l) (car l)) out)
                         (setq l (cdr l)))
                       (nreverse out)))
               (gs (sort (copy-sequence gaps) #'<))
               (lags (cl-loop for f in fwd for d in drn
                              collect (- d f)))
               (ls (sort (copy-sequence lags) #'<)))
          (princ (format
                  (concat "EGW|%s|flow|n=%d|fwd-span=%.1f|fwd-gap-p99=%.2f|"
                          "fwd-gap-max=%.2f|drain-span=%.1f|lag-p99=%.2f|lag-max=%.2f\n")
                  tag (length fwd)
                  (* 1000.0 (- (car (last fwd)) (car fwd)))
                  (* 1000.0 (if gs (egb--percentile gs 0.99) 0.0))
                  (* 1000.0 (if gs (car (last gs)) 0.0))
                  (* 1000.0 (- (car (last drn)) (car drn)))
                  (* 1000.0 (if ls (egb--percentile ls 0.99) 0.0))
                  (* 1000.0 (if ls (car (last ls)) 0.0)))))))))

(defun egb--report (tag k logging drain)
  "Print one burst report for TAG, K requests, LOGGING on or off, DRAIN ms."
  (let* ((ftimes (sort (copy-sequence egb--filter-times) #'<))
         (fmsgs (copy-sequence egb--filter-msgs))
         (gaps (egb--gaps egb--ticks))
         (gsorted (sort (copy-sequence gaps) #'<))
         (fn (length ftimes))
         (gn (length gsorted))
         (p (lambda (list p) (if list (egb--percentile list p) 0.0)))
         (over16 (cl-count-if (lambda (g) (> g 0.016)) gaps))
         (over5 (cl-count-if (lambda (g) (> g 0.005)) gaps))
         (fsum (cl-reduce #'+ ftimes :initial-value 0.0))
         (fmax (if ftimes (car (last ftimes)) 0.0))
         (mmax (if fmsgs (apply #'max fmsgs) 0))
         (rtimes (sort (copy-sequence egb--read-times) #'<))
         (rp99 (if rtimes (funcall p rtimes 0.99) 0.0))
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

;; Section 34: does the worker's mid-parse tail come with arena commit
;; (page faults) or not?  EB_IGC prints committed memory and the
;; process minor-fault count around each burst.
(defun egb--igc (name)
  (let ((entry (assoc name (igc-info))))
    (and entry (nth 2 entry))))

(defun egb--minflt ()
  (ignore-errors
    (with-temp-buffer
      (insert-file-contents "/proc/self/stat")
      (let* ((line (buffer-substring-no-properties
                    (point-min) (line-end-position)))
             (tail (and (string-match "\\`[^(]*([^)]*) " line)
                        (substring line (match-end 0)))))
        (and tail (string-to-number (nth 7 (split-string tail " "))))))))

;; Section 32: a worker VM that switches buffers rewrites the shared
;; buffer-local value cache (bench/worker_vm/blv_corrupt.el).  The
;; symptom in this bench was a fundamental-mode stderr buffer dying in
;; `c-before-change', because the *default* value of
;; `before-change-functions' had been replaced by a c-mode local value.
;; EB_BCDEBUG prints the default and the current buffer's value after
;; every burst so a run can show it stayed nil.
(defun egb--dump-hooks (tag)
  (let ((clean (lambda (l)
                 (mapcar (lambda (f) (cond ((symbolp f) f)
                                           ((consp f) (car f))
                                           (t (type-of f))))
                         l))))
    (princ (format "BH|%s|cur=%s|loc=%S|val=%S|default=%S\n"
                   tag (buffer-name)
                   (local-variable-p 'before-change-functions)
                   (funcall clean (symbol-value 'before-change-functions))
                   (funcall clean (default-value
                                   'before-change-functions))))))

(defun egb--burst (server k logging tag)
  "Send K documentSymbol requests at once and drain, reporting as TAG.
LOGGING selects the JSONRPC events log."
  (setq egb--filter-times nil
        egb--read-times nil
        egb--filter-msgs nil
        egb--json-reads 0
        egb--ticks nil
        egb--done 0
        egf--parse-times nil
        egf--chunk-counts nil
        egf--scan-times nil
        egf--cpu-times nil
        egf--start-times nil
        egf--end-times nil
        egf--thread-times nil
        egf--scan-deltas nil
        egf--gc-events nil
        egf--chunked-fallback 0
        egf--forwarded 0
        egf--forward-times nil
        egf--drain-times nil)
  ;; Section 40: per-collection samples, before the requests go out.
  (when egb--evdist
    (egb--evsample-reset))
  ;; Section 36: emulate a per-arena heap budget.  Set before the
  ;; requests so the burst allocates and collects under this limit.
  (when (and (getenv "EB_COMMIT") (fboundp 'igc--set-commit-limit))
    (igc--set-commit-limit (string-to-number (getenv "EB_COMMIT"))))
  (egb--set-logging server logging)
  (let* ((params (egb--doc-symbol-params))
         (timer (run-at-time 0 0.005 #'egb--tick))
         (t0 (float-time))
         (deadline (+ t0 60))
         ;; Section 37: optional cap on outstanding requests, to test
         ;; whether flow control alone keeps the channel backlog (and
         ;; with it the traced live graph) from growing.
         (max-flight (and (getenv "EB_MAXINFLIGHT")
                          (string-to-number (getenv "EB_MAXINFLIGHT"))))
         (sent 0)
         (gc-fn (and (getenv "EB_IGC") (fboundp 'igc--gc-events)))
         ;; Drain old messages first so the count starts from a known
         ;; point and the queue holds only collections from this burst.
         (gc0 (and gc-fn (car (igc--gc-events))))
         (igc0 (and (getenv "EB_IGC") (egb--igc "committed")))
         (mf0 (and (getenv "EB_IGC") (egb--minflt)))
         (drain 0.0))
    (unwind-protect
        (progn
          (while (and (< egb--done k) (< (float-time) deadline))
            (while (and (< sent k)
                        (or (null max-flight)
                            (< (- sent egb--done) max-flight)))
              ;; Call the generic async path directly:
              ;; `eglot--async-request' cancels earlier same-hint
              ;; requests and drops callbacks when no hint is given,
              ;; which would not model a queued burst.
              (jsonrpc-async-request
               server :textDocument/documentSymbol params
               :success-fn (lambda (_result) (cl-incf egb--done))
               :error-fn (lambda (&rest _) (cl-incf egb--done))
               :timeout-fn (lambda () (cl-incf egb--done)))
              (cl-incf sent))
            (accept-process-output nil 0.001))
          (setq drain (* 1000.0 (- (float-time) t0))))
      (cancel-timer timer))
    (when gc-fn
      (let* ((stats (igc--gc-events))
             (total (car stats))
             (events (cdr stats))
             ;; Per-reply CPU windows, oldest first.  Both windows and
             ;; collection spans are process CPU seconds, so overlap is
             ;; the collection CPU a reply actually paid for.
             (ws (cl-loop for w in (reverse egf--parse-times)
                          for c0 in (reverse egf--start-times)
                          for c1 in (reverse egf--end-times)
                          when (and c0 c1) collect (list w c0 c1)))
             (burst-lo (if ws (apply #'min (mapcar #'cadr ws)) 0.0))
             (burst-hi (if ws (apply #'max (mapcar (lambda (r) (nth 2 r)) ws))
                          0.0))
             ;; Section 40: in a plain JSON burst nothing fills
             ;; `egf--start-times', so WS is nil and there is no
             ;; per-reply window to intersect.  Use the whole ring
             ;; then; the evdist sample is the per-collection account.
             (win (if ws
                      (cl-remove-if-not
                       (lambda (e) (and (>= (nth 1 e) burst-lo)
                                        (<= (nth 0 e) burst-hi)))
                       events)
                    events))
             (cdurs (sort (mapcar (lambda (e)
                                    (* 1000.0 (- (nth 1 e) (nth 0 e))))
                                  win)
                          #'<))
             (cpu-total (cl-loop for e in win
                                 sum (* 1000.0 (- (nth 1 e) (nth 0 e)))))
             (con (cl-loop for e in win sum (nth 2 e)))
             (live (cl-loop for e in win maximize (nth 3 e)))
             (nnc (cl-loop for e in win maximize (nth 4 e)))
             (slow 0) (ov 0) (so 0) (sn 0) (fo 0)
             (fracs nil)
             (maxw 0.0) (maxcpu 0.0) (overlap 0.0) (maxtcpu nil)
             (srefs (cl-loop for d in egf--scan-deltas sum (nth 0 d)))
             (sobjs (cl-loop for d in egf--scan-deltas sum (nth 1 d)))
             (sbytes (cl-loop for d in egf--scan-deltas sum (nth 2 d)))
             (nevt (length win))
             (tc-rest (reverse egf--thread-times)))
        (setq egf--gc-events events)
        (dolist (r ws)
          (let* ((w (nth 0 r))
                 (c0 (nth 1 r))
                 (c1 (nth 2 r))
                 (tc (pop tc-rest))
                 (ocpu (cl-loop for e in events
                                for lo = (max c0 (nth 0 e))
                                for hi = (min c1 (nth 1 e))
                                when (> hi lo)
                                sum (* 1000.0 (- hi lo))))
                 (sl (>= w 10.0)))
            (when (> w maxw)
              (setq maxw w maxcpu (* 1000.0 (- c1 c0)) maxtcpu tc))
            (when sl (cl-incf slow))
            (when (> ocpu 0.0) (cl-incf ov))
            (when (and sl (> ocpu 0.0))
              (cl-incf so)
              (setq overlap (max overlap ocpu)))
            (when (and sl (= ocpu 0.0)) (cl-incf sn))
            (when (and (not sl) (> ocpu 0.0)) (cl-incf fo))
            ;; Share of a slow reply's own CPU that a collection owned.
            (when (and sl (> ocpu 0.0) (> c1 c0))
              (push (/ ocpu (* 1000.0 (- c1 c0))) fracs))))
        (princ (format (concat "EGB|%s|gc|k=%d|total=%d..%d|"
                               "events=%d|cpu=%.1f|dur=%.1f..%.1f|dur-p50=%.2f|"
                               "con=%.1f|live=%.1f|nnc=%.1f|"
                               "slow=%d|ov=%d|so=%d|sn=%d|fo=%d|"
                               "slow-overlap=%.2f|slow-cpu=%.2f|"
                               "nfrac=%d|frac=%.0f..%.0f%%|"
                               "refs=%.1f|objs=%.1f|bytes=%.1f|"
                               "refs-evt=%.0f|objs-evt=%.0f|bytes-evt=%.2f"
                               "%s\n")
                       tag k gc0 total (length win) cpu-total
                       (if cdurs (car cdurs) 0.0)
                       (if cdurs (car (last cdurs)) 0.0)
                       (if cdurs (egb--percentile cdurs 0.5) 0.0)
                       (/ con 1048576.0)
                       (/ (or live 0) 1048576.0)
                       (/ (or nnc 0) 1048576.0)
                       slow ov so sn fo overlap maxcpu
                       (length fracs)
                       (if fracs (* 100.0 (apply #'min fracs)) 0.0)
                       (if fracs (* 100.0 (apply #'max fracs)) 0.0)
                       (/ srefs 1e6) (/ sobjs 1e6) (/ sbytes 1048576.0)
                       (/ srefs (max nevt 1)) (/ sobjs (max nevt 1))
                       (/ sbytes (max nevt 1) 1048576.0)
                       (if maxtcpu
                           (let ((ts (sort (delq nil (reverse egf--thread-times))
                                           #'<)))
                             (format "|wrk=%.1f..%.1f|wrk-at-max=%.1f"
                                     (car ts) (car (last ts)) maxtcpu))
                         "")))))
    (when egb--evdist
      (egb--evsample-report tag))
    (when igc0
      (princ (format "EGB|%s|igc|k=%d|committed=%s..%s|minflt=%s..%s\n"
                     tag k igc0 (egb--igc "committed") mf0 (egb--minflt))))
    (egb--report tag k logging drain)
    (when egf--req
      (egf--report tag))
    (when (getenv "EB_BCDEBUG")
      (egb--dump-hooks tag))))

(defvar egb--json-doc
  (let ((items nil))
    (dotimes (i 40)
      (push (format "{\"k%d\":{\"name\":\"symbol-%d\",\"kind\":%d,\"detail\":\"%s\"}}"
                    i i (+ i 5) (make-string 60 ?d))
            items))
    (concat "[" (mapconcat #'identity (nreverse items) ",") "]")))
;; Section 37: the same ~4.9 KB document gc_cost.el decodes.

(defun egb--churn-json (mb)
  "Decode MB megabytes of `egb--json-doc', as the worker does."
  (let ((n (/ (* mb 1048576) (string-bytes egb--json-doc))))
    (dotimes (_ n)
      (json-parse-string egb--json-doc :object-type 'plist
                         :null-object nil :false-object :json-false))))

(defun egb--churn ()
  "Measure collections caused by decoding in this process.

Run after eglot is connected but before the worker VM exists, to tell
whether the cost of a collection is a property of the eglot process or
of the worker VM."
  (let ((mb (string-to-number (or (getenv "EB_CHURN") "32")))
        (rounds (string-to-number (or (getenv "EB_CHURN_ROUNDS") "2")))
        (tag (or (getenv "EB_CHURN_TAG") "churn")))
    (dotimes (i rounds)
      (let* ((e0 (car (igc--gc-events)))
             (s0 (igc--scan-counts)))
        (egb--churn-json mb)
        (let* ((stats (igc--gc-events))
               (n (- (car stats) e0))
               (evs (last (cdr stats) (min n (length (cdr stats)))))
               (now (igc--scan-counts))
               (drefs (- (nth 0 now) (nth 0 s0)))
               (dobjs (- (nth 1 now) (nth 1 s0)))
               (dbytes (- (nth 2 now) (nth 2 s0))))
          (dolist (e evs)
            (princ (format (concat "EGB|%s|churn-ev|round=%d|dur=%.2f|"
                                   "con=%.1f|live=%.1f|nnc=%.1f\n")
                           tag i
                           (* 1000.0 (- (nth 1 e) (nth 0 e)))
                           (/ (nth 2 e) 1048576.0)
                           (/ (nth 3 e) 1048576.0)
                           (/ (nth 4 e) 1048576.0))))
          (princ (format (concat "EGB|%s|churn|round=%d|mb=%d|events=%d|"
                                 "refs=%.1f|objs=%.1f|bytes=%.1f|"
                                 "refs-evt=%.0f|objs-evt=%.0f|"
                                 "bytes-evt=%.2f\n")
                         tag i mb n
                         (/ drefs 1e6) (/ dobjs 1e6) (/ dbytes 1048576.0)
                         (/ drefs (max n 1)) (/ dobjs (max n 1))
                         (/ dbytes (max n 1) 1048576.0))))))))

;; Section 38: an arm that has loaded eglot's Elisp (the `require'
;; above) but never started a server or opened a buffer, to separate
;; the library graph from the session graph.  `EB_CHURN_PRELOAD' takes
;; the place of the whole session.

(when (getenv "EB_CHURN_PRELOAD")
  (egb--churn)
  (kill-emacs 0))

(let* ((dir (file-name-as-directory (make-temp-file "eglot-burst-" t)))
       (file (expand-file-name "main.c" dir))
       (default-directory dir)
       (jsonrpc-default-request-timeout
        (if (equal (getenv "EB_DECODE") "worker") 3600 30)))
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
      ;; Section 37: measure the same decode in this process, before the
      ;; worker VM exists.
      (when (getenv "EB_CHURN")
        (egb--churn))
      ;; Switch to frame-and-forward only after the handshake and warm-up,
      ;; which were synchronous `jsonrpc-request' calls.
      (when (equal (getenv "EB_DECODE") "worker")
        (egf--start))
      (when (and (getenv "EB_CHURN") (getenv "EB_CHURN_AFTER"))
        (egb--churn))
      (dotimes (round egb--rounds)
        (dolist (k egb--burst-sizes)
          (dolist (logging '(nil t))
            (egb--burst server k logging
                        (format "round%d-%s" round
                                (if logging "log" "nolog"))))))
      ;; Go back to the inline filter before the synchronous shutdown
      ;; handshake, whose reply the forward path would not dispatch.
      (when egf--worker
        (egf--stop))
      (eglot-shutdown server nil 3)
      (accept-process-output nil 1)))
  (delete-directory dir t))

(princ "EGB BURST done\n")
