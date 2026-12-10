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
;; SS_TEXT selects the generated text: "plain" is 100k uniform defuns and
;; carries no syntax properties; "heavy" has constructs that
;; `elisp-mode-syntax-propertize' marks, so property carry actually moves
;; properties (and the worker's parse sees a non-empty property set).
(defconst ss--text (or (getenv "SS_TEXT") "plain"))
(defconst ss--lines (string-to-number (or (getenv "SS_LINES") "100000")))
(defconst ss--mode (or (getenv "SS_MODE") "consumer"))
(defconst ss--period (string-to-number (or (getenv "SS_PERIOD") "0.05")))
(defconst ss--insert-chunk
  (string-to-number (or (getenv "SS_INSERT_CHUNK") "10000")))
(defconst ss--parse-chunk
  (string-to-number (or (getenv "SS_PARSE_CHUNK") "2000")))
(defconst ss--yield-gap
  (string-to-number (or (getenv "SS_YIELD_GAP") "0")))
;; SS_UI_TIMER=0 runs the same worker with no repeating timer, so the
;; reported worker chunk maxima are not affected by main-thread lock
;; contention.  Used to tell an intrinsic stall (GC / deschedule) from a
;; chunk that only looks long because the worker had to reacquire the
;; lock inside it.
(defconst ss--ui-timer (not (equal (getenv "SS_UI_TIMER") "0")))
;; Attribution variants for the parse loop.
(defconst ss--no-propertize (equal (getenv "SS_NO_PROPERTIZE") "1"))
(defconst ss--plain-parse (equal (getenv "SS_PLAIN_PARSE") "1"))
;; SS_CARRY_PROPS=1 carries the syntax-table/syntax-multiline text
;; properties computed by the main thread to the worker, so the worker's
;; chunk loop never runs `syntax-propertize' (it only scans with
;; `syntax-ppss').  This is the allocation-free hot loop from
;; WORKER_VM.md section 11.3 option A.  The capture/apply pair lives in
;; lisp/emacs-lisp/syntax.el; this file only wires it into the bench.
(defconst ss--carry-props (equal (getenv "SS_CARRY_PROPS") "1"))
;; SS_RAW_TABLE=1 hands the worker the compact parser-side vector instead
;; of [START END PROPERTY VALUE] entries, so the worker installs the
;; vector the main VM built instead of rebuilding it (WORKER_VM.md
;; section 18).
(defconst ss--raw-table (equal (getenv "SS_RAW_TABLE") "1"))
;; SS_WIRE selects a serialized carrier.  SS_WIRE=1 (or print) serializes
;; the raw table to the printable string of section 19; SS_WIRE=binary
;; uses the compact binary wire of section 20.  Either is the carrier a
;; worker in a separate process would use; the in-process channel needs
;; no such conversion.
(defconst ss--wire
  (let ((v (getenv "SS_WIRE")))
    (cond ((equal v "binary") 'binary)
          ((member v '("1" "print" "wire")) 'print)
          (t nil))))
;; SS_APPLY_BATCH controls cooperative yielding while the worker applies
;; carried properties: 0 disables it.  A large property set costs
;; O(#properties) `add-text-properties' calls, and the worker holds the
;; global lock while they run, so small batches keep UI latency bounded.
(defconst ss--apply-batch
  (string-to-number (or (getenv "SS_APPLY_BATCH") "100")))
;; Attribution knobs for where the carry path's remaining latency comes
;; from.  SS_SKIP_PARSE applies the carried properties and then skips the
;; parse loop entirely (it measured apply cost, so `match' is meaningless).
;; SS_LOOKUP_OFF applies the properties but turns
;; `parse-sexp-lookup-properties' off before parsing, isolating the C
;; parser's property lookup from the property values themselves.
(defconst ss--skip-parse (equal (getenv "SS_SKIP_PARSE") "1"))
(defconst ss--lookup-off (equal (getenv "SS_LOOKUP_OFF") "1"))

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

(defun ss--emit-raw (metric text)
  (let ((row (format "WVM|%s|syntax-snapshot|%s|%s\n"
                     ss--build metric text)))
    (with-temp-buffer
      (insert row)
      (append-to-file (point-min) (point-max) ss--log))))

(defun ss--committed ()
  (if (fboundp 'igc-info)
      (let ((e (assoc "committed" (igc-info))))
        (or (and e (nth 2 e)) 0))
    0))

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
  (if (equal ss--text "heavy")
      (dotimes (i n)
        (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
        (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
        (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
        (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n"
                        i i))
        (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
        (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n"
                        i i i)))
    (dotimes (i n)
      (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i)))))

(defun ss--ms-since (t0)
  (* 1000.0 (- (float-time) t0)))

;; Process-wide CPU time, from getrusage.  With SS_UI_TIMER=0 the main
;; thread sleeps, so a worker chunk's CPU delta is the worker's own CPU.
(defun ss--cpu-us ()
  (* 1e6 (float-time (get-internal-run-time))))

(defun ss--worker (req out)
  (condition-case err
      (let* ((msg (channel-receive req))
             (snap (nth 0 msg))
             (carrier (nth 1 msg))
             (flatten-ms nil)
             (insert-ms nil)
             (parse-ms 0.0)
             (car nil)
             (total-ms nil)
            (insert-max-ms 0.0)
            (parse-max-ms 0.0)
            (insert-chunks 0)
            (parse-chunks 0)
            (parse-gt1 0)
            (parse-gt5 0)
            (parse-gt20 0)
            (insert-gt5 0)
            (parse-slow nil)
            (insert-slow nil)
            (apply-ms 0.0)
            (wire-decode-ms 0.0)
            (wire-bytes 0)
            (t-all (float-time)))
        (with-temp-buffer
          (emacs-lisp-mode)
          (when ss--no-propertize
            (setq-local syntax-propertize-function nil))
          (let* ((tf (float-time))
                 (text (buffer-snapshot-text snap))
                 (n (length text))
                 (i 0)
                 (ti (float-time)))
            (setq flatten-ms (ss--ms-since tf))
            (while (< i n)
              (let* ((end (min n (+ i ss--insert-chunk)))
                     (t0 (float-time))
                     (c0 (ss--cpu-us))
                     (ms (progn (insert (substring text i end))
                                (ss--ms-since t0)))
                     (cpu-ms (/ (- (ss--cpu-us) c0) 1000.0)))
                (setq insert-max-ms (max insert-max-ms ms))
                (when (> ms 5.0)
                  (setq insert-gt5 (1+ insert-gt5))
                  (push (list insert-chunks i ms cpu-ms) insert-slow)
                  (when (> (length insert-slow) 8)
                    (setq insert-slow
                          (cl-subseq
                           (sort insert-slow
                                 (lambda (a b) (> (nth 2 a) (nth 2 b))))
                           0 5))))
                (setq i end)
                (setq insert-chunks (1+ insert-chunks)))
              (ss--yield))
            (setq insert-ms (ss--ms-since ti))
            (when carrier
              ;; A serialized carrier arrives as bytes (a string here);
              ;; decoding allocates the table this VM will own.  Measure
              ;; it apart from the install so the process-boundary cost is
              ;; visible.
              (let ((wire (plist-get carrier :wire))
                    (binary (plist-get carrier :binary)))
                (cond
                 ((stringp binary)
                  (let ((td (float-time)))
                    (setq carrier
                          (list :complete t
                                :table (buffer-snapshot--decode-syntax-binary
                                        binary))
                          wire-decode-ms (ss--ms-since td)
                          wire-bytes (string-bytes binary))))
                 ((stringp wire)
                  (let ((td (float-time)))
                    (setq carrier
                          (list :complete t
                                :table (buffer-snapshot--decode-syntax-wire
                                        wire))
                          wire-decode-ms (ss--ms-since td)
                          wire-bytes (string-bytes wire))))))
              (let ((ta (float-time)))
                (buffer-snapshot-apply-syntax-properties carrier ss--apply-batch)
                (when ss--lookup-off
                  (setq-local parse-sexp-lookup-properties nil))
                (setq apply-ms (ss--ms-since ta))
                (ss--yield)))
            (let ((tp (float-time))
                  (pos 1)
                  (prev 1)
                  (ppss nil)
                  (end (point-max)))
              (unless ss--skip-parse
                (while (< pos end)
                  (setq pos (min end (+ pos ss--parse-chunk)))
                  (let* ((t0 (float-time))
                         (c0 (ss--cpu-us))
                         (ms (progn (if ss--plain-parse
                                        (setq ppss (parse-partial-sexp
                                                    prev pos nil nil ppss))
                                      (syntax-ppss pos))
                                    (ss--ms-since t0)))
                         (cpu-ms (/ (- (ss--cpu-us) c0) 1000.0)))
                    (setq parse-max-ms (max parse-max-ms ms))
                    (when (> ms 1.0) (setq parse-gt1 (1+ parse-gt1)))
                    (when (> ms 5.0)
                      (setq parse-gt5 (1+ parse-gt5))
                      (push (list parse-chunks pos ms cpu-ms) parse-slow)
                      (when (> (length parse-slow) 8)
                        (setq parse-slow
                              (cl-subseq
                               (sort parse-slow
                                     (lambda (a b) (> (nth 2 a) (nth 2 b))))
                               0 5))))
                    (when (> ms 20.0) (setq parse-gt20 (1+ parse-gt20)))
                    (setq parse-chunks (1+ parse-chunks))
                    (setq prev pos))
                  (ss--yield))
                (setq parse-ms (ss--ms-since tp))
                (setq car (if ss--plain-parse
                              (car ppss)
                            (car (syntax-ppss (point-max)))))))))
        (setq total-ms (ss--ms-since t-all))
        (channel-send out (list car insert-ms parse-ms total-ms
                                flatten-ms insert-max-ms parse-max-ms
                                insert-chunks parse-chunks
                                parse-gt1 parse-gt5 parse-gt20 insert-gt5
                                (prin1-to-string parse-slow)
                                (prin1-to-string insert-slow)
                                apply-ms
                                wire-decode-ms wire-bytes)))
    (error (channel-send out
                         (list 'error err nil nil nil nil nil nil nil
                               nil nil nil nil nil nil nil nil nil)))))

(message "syntax-snapshot: start")
;; Attribution knob: MPS treats pause-time as a target for collector
;; pauses.  Setting it very small or very large is a discriminating test
;; for whether the worker's chunk outliers are GC pauses.
(when (and (getenv "SS_IGC_PAUSE") (fboundp 'igc--set-pause-time))
  (igc--set-pause-time (string-to-number (getenv "SS_IGC_PAUSE"))))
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
         ;; The capture helper returns nil unless the snapshot's buffer
         ;; is unchanged and propertized through its end; otherwise the
         ;; worker must propertize itself.
         (tc (float-time))
         (carrier (when ss--carry-props
                    (cond ((eq ss--wire 'binary)
                           (buffer-snapshot-syntax-properties-binary snap))
                          ((eq ss--wire 'print)
                           (buffer-snapshot-syntax-properties-wire snap))
                          (t
                           (buffer-snapshot-syntax-properties
                            snap ss--raw-table)))))
         (capture-ms (* 1000 (- (float-time) tc)))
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
    (unless control (channel-send req (list snap carrier)))
    (setq ss--next-due (+ (float-time) ss--period))
    (setq ss--last-lock-wait-us (worker-ui-lock-wait-us))
    (ss--emit "committed_start" (float (ss--committed)))
    (when ss--ui-timer
      (setq ss--timer (run-at-time ss--period nil #'ss--tick)))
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
    (ss--emit "carry_props" (if ss--carry-props 1.0 0.0))
    (ss--emit "props_carried" (if carrier 1.0 0.0))
    (ss--emit "props_count"
              (if ss--wire
                  -1.0
                (float (let ((v (or (plist-get carrier :properties)
                                    (plist-get carrier :table))))
                         (if (plist-get carrier :table)
                             ;; A raw table is three slots per segment.
                             (/ (length v) 3)
                           (length v))))))
    (ss--emit "raw_table" (if (or ss--raw-table ss--wire) 1.0 0.0))
    (ss--emit "wire" (if ss--wire 1.0 0.0))
    (ss--emit "binary" (if (eq ss--wire 'binary) 1.0 0.0))
    (ss--emit "wire_encode_ms" (if ss--wire capture-ms 0.0))
    (ss--emit "capture_props_ms" capture-ms)
    (ss--emit "igc_pause" (string-to-number (or (getenv "SS_IGC_PAUSE") "0.01")))
    (ss--emit "no_propertize" (if ss--no-propertize 1.0 0.0))
    (ss--emit "plain_parse" (if ss--plain-parse 1.0 0.0))
    (ss--emit "skip_parse" (if ss--skip-parse 1.0 0.0))
    (ss--emit "lookup_off" (if ss--lookup-off 1.0 0.0))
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
    (ss--emit "ui_lock_wait_max_ms"
              (/ (worker-ui-lock-wait-max-us) 1000.0))
    (ss--emit "ui_lock_block_max_ms"
              (/ (worker-ui-lock-block-max-us) 1000.0))
    (unless control
      (let ((result (channel-receive out)))
        (thread-join th)
        (ss--emit "committed_end" (float (ss--committed)))
        (if (eq (nth 0 result) 'error)
            (ss--emit "worker_error" 1.0)
          (ss--emit "worker_error" 0.0)
          (ss--emit "insert_ms" (float (nth 1 result)))
          (ss--emit "parse_ms" (float (nth 2 result)))
          (ss--emit "worker_total_ms" (float (nth 3 result)))
          (ss--emit "worker_flatten_ms" (float (nth 4 result)))
          (ss--emit "insert_chunk_max_ms" (float (nth 5 result)))
          (ss--emit "parse_chunk_max_ms" (float (nth 6 result)))
          (ss--emit "insert_chunks" (float (nth 7 result)))
          (ss--emit "parse_chunks" (float (nth 8 result)))
          (ss--emit "parse_gt1" (float (nth 9 result)))
          (ss--emit "parse_gt5" (float (nth 10 result)))
          (ss--emit "parse_gt20" (float (nth 11 result)))
          (ss--emit "insert_gt5" (float (nth 12 result)))
          (ss--emit-raw "parse_slow" (nth 13 result))
          (ss--emit-raw "insert_slow" (nth 14 result))
          (ss--emit "apply_props_ms" (float (or (nth 15 result) 0.0)))
          (ss--emit "wire_decode_ms" (float (or (nth 16 result) 0.0)))
          (ss--emit "wire_bytes" (float (or (nth 17 result) 0.0)))
          (ss--emit "apply_batch" (float ss--apply-batch))
          (ss--emit "match" (if (and (numberp (nth 0 result))
                                     (= (nth 0 result) main-car)) 1.0 0.0)))))
    (ss--report-ui ss--samples)))
(message "syntax-snapshot: done")
(kill-emacs 0)
