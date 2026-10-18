;;; eipb_soak_core.el --- EIPB Phase 4.1 SOAK mixed-load drift -*- lexical-binding: t; -*-
;;
;; SOAK-30M (default): replay atlas paths continuously; measure
;; LONG-RUN STATE DRIFT.  Observation layer only.
;;
;; Windows (default 10 x 180 s): per-window op percentiles
;; (overall AND per class -- drift series for closed/stall row
;; stability), gcs-delta, memory-limit.  Whole-run per-class
;; distributions + TAIL AMPLIFICATION = p99(last 10 min) /
;; p99(first 10 min), wall-clock buckets, overall and per major
;; class -- HARD Go/No-Go gate (EIPB.md T4 frozen definition).
;;
;; ENCA internal counters (scheduler/snapshot/cache): NOT
;; elisp-observable in current builds => PENDING-API, excluded
;; from gates (doctrine: recorded, never guessed).
;;
;; Output: EIPB4|<build>|<cell>|<metric>|<value>

(require 'cl-lib)
(require 'imenu)
(require 'xref)
(require 'org)

(defconst eipb4--build (or (getenv "EIPB_BUILD") "UNKNOWN"))
(defconst eipb4--secs  (string-to-number (or (getenv "EIPB_SOAK_SECS") "1800")))
(defconst eipb4--win-s (string-to-number (or (getenv "EIPB_SOAK_WIN") "180")))

(defun eipb4--log ()
  (or (getenv "EIPB_LOG") "/tmp/eipb_t41_out.txt"))

(defun eipb4--append-line (line)
  (with-temp-buffer
    (insert line)
    (append-to-file (point-min) (point-max) (eipb4--log))))

(defun eipb4--emit (cell metric value)
  (eipb4--append-line
   (format "EIPB4|%s|%s|%s|%.4f\n" eipb4--build cell metric value)))

(defun eipb4--emit-raw (cell metric value)
  "Non-numeric metric (declared labels, consistency verdicts).
One metric per (cell, metric) pair, always."
  (eipb4--append-line
   (format "EIPB4|%s|%s|%s|%s\n" eipb4--build cell metric value)))

(defun eipb4--note (cell text)
  (eipb4--append-line
   (format "EIPB4|%s|%s|msg|%s\n" eipb4--build cell text)))

(defun eipb4--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)) (n (length l)))
    (nth (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n))))) s)))

;; ---------------- content ----------------

(defun eipb4--unit-for (kind i)
  (pcase kind
    ("c"      (format "/* u%d */\nstatic int fn_%d(int a, int b)\n{\n    return a + b + %d;\n}\n\n" i i i))
    ("elisp"  (format "(defun fn-%d (a b)\n  \"Doc %d.\"\n  (+ a b %d))\n" i i i))
    ("python" (format "def fn_%d(a, b):\n    return a + b + %d\n\n" i i))
    ("org"    (format "* H%d\nbody *bold* [[https://ex][l]]\n- item\n\n" i))
    (_        (format "printf_value_%04d payload line %d\n" i i))))

(defvar eipb4--project-spec
  '(("elisp" 6 30000) ("c" 4 20000) ("python" 3 15000)
    ("org" 3 15000) (nil 4 15000)))

(defun eipb4--make-project (dir)
  (let ((files nil) (idx 0))
    (dolist (spec eipb4--project-spec)
      (let ((kind (nth 0 spec)) (count (nth 1 spec)) (bytes (nth 2 spec)))
        (dotimes (f count)
          (let* ((ext (pcase kind ("c" "c") ("elisp" "el")
                              ("python" "py") ("org" "org") (_ "txt")))
                 (path (expand-file-name
                        (if kind (format "mod-%s-%02d.%s" kind f ext)
                          (format "data-%02d.txt" f))
                        dir)))
            (with-temp-file path
              (while (< (buffer-size) bytes)
                (insert (eipb4--unit-for kind idx))
                (setq idx (1+ idx))))
            (push path files)))))
    (nreverse files)))

(defun eipb4--find-mode-buffer (buffers mode)
  (cl-find-if (lambda (b) (with-current-buffer b (derived-mode-p mode)))
              buffers))

;; ---------------- observation state ----------------

(defvar eipb4--buffers nil)
(defvar eipb4--dir nil)
(defvar eipb4--win-ms nil)     ; this window's op durations
(defvar eipb4--win-cls nil)    ; hash: class -> this window's ms
(defvar eipb4--all-cls nil)    ; hash: class -> whole-run ms
(defvar eipb4--head-all nil)   ; ms during first wall-clock bucket
(defvar eipb4--tail-all nil)   ; ms during last wall-clock bucket
(defvar eipb4--head-cls nil)   ; hash: class -> head-bucket ms
(defvar eipb4--tail-cls nil)   ; hash: class -> tail-bucket ms
(defvar eipb4--t0 0.0)         ; load-loop wall-clock origin
(defvar eipb4--bucket 600.0)   ; contract: first/last 10 minutes
(defvar eipb4--ops 0)
(defvar eipb4--wins-done 0)
(defvar eipb4--t-cycle-start 0.0)

;; ---- P5 drift-plan instrumentation (G-a, G-b, G-d) ---------------
;; Added 2026-09-17 after phase4/report/T4_AUDIT.md.  RECORDING ONLY:
;; the workload, the op sequence and the pacing floor below are
;; unchanged, so a T4-shaped run is still comparable to the T4 corpus.
;;
;; G-a  per-window epoch + session age, and a per-op row for every
;;      timed op, so a window's aggregate can be re-derived and every
;;      op can be shown to belong to exactly one window.
;; G-b  gc-cons-threshold per window (never emitted by T4, and the one
;;      GC field a threshold-growth story would need).
;; G-d  achieved duty cycle per window: cycles, busy seconds, idle
;;      padding seconds, and an explicit pacing-limited / load-limited
;;      label.  T4 silently changed effective load late in a session
;;      because of the 4 s floor; this makes that visible per window.

(defvar eipb4--seq 0)                 ; per-op sequence, whole session
(defvar eipb4--widx-now 1)            ; window the next op belongs to
(defvar eipb4--ops-recorded 0)        ; ops emitted for the open window
(defvar eipb4--ops-total-recorded 0)  ; ops emitted, whole session
(defvar eipb4--win-busy 0.0)          ; summed work seconds, open window
(defvar eipb4--win-idle 0.0)          ; summed padding seconds
(defvar eipb4--win-cycles 0)          ; cycles completed in open window
(defvar eipb4--floor-s 4.0)           ; the harness pacing floor
(defvar eipb4--win-start 0.0)         ; epoch when the open window began
(defvar eipb4--consistency-fails 0)   ; windows whose op count mismatched

;; ---- G1 (paired load gate) and G2 (undo observation) ------------
;; Both added 2026-09-17 for the frozen H3 pre-registration
;; (../phase5/report/H3_PREREGISTRATION.md).  READ-ONLY in the Control
;; arm: nothing here touches buffer-undo-list, and the only place that
;; variable is set is the Treatment arm's between-cycle step.
;;
;; load1 alone cannot gate a pair -- it is a 1-minute EWMA sampled once
;; at the window boundary, so it describes the minute BEFORE the
;; measurement (see the contract section 3.2 for the measured
;; distribution).  The gating quantities are therefore the ones that
;; cover the measurement window itself: host CPU busy fraction from
;; /proc/stat, this process's own CPU from /proc/self/stat, and the
;; difference, which is the foreign load that can perturb a
;; single-threaded measurement.

(defconst eipb4--clk-tck (string-to-number (or (getenv "CLK_TCK") "100")))
(defconst eipb4--undo-arm (or (getenv "EIPB_UNDO_ARM") "control"))
(defvar eipb4--prev-cpu nil)         ; (busy total self-ticks wall)
(defvar eipb4--prev-load 0.0)
(defvar eipb4--cpu-samples 0)
(defvar eipb4--nproc 1)      ; whole-host capacity, for the G1 scale

(defun eipb4--err-str (err)
  "Bounded, printable rendering of an error object.
An error can embed arbitrarily large data, so the message string is
used and truncated; the object is never printed with %S."
  (let ((s (condition-case nil (error-message-string err)
              (error "<unprintable error object>"))))
    (substring s 0 (min 200 (length s)))))

(defun eipb4--stat-cpu ()
  "Return (busy-jiffies total-jiffies) from the aggregate /proc/stat
line, with busy = total - idle - iowait."
  (with-temp-buffer
    (condition-case nil
        (progn
          (insert-file-contents "/proc/stat")
          (goto-char (point-min))
          (when (looking-at "cpu ")
            (let* ((f (mapcar #'string-to-number
                               (split-string (buffer-substring
                                              (point) (line-end-position))
                                              " " t)))
                   (total (apply #'+ f)))
              (list (- total (+ (nth 3 f) (nth 4 f))) total))))
      (error nil))))

(defun eipb4--stat-self ()
  "This process's utime+stime in clock ticks.
Fields 14 and 15, counted after the LAST ')' so a comm containing
spaces or parentheses cannot shift the offset."
  (with-temp-buffer
    (condition-case nil
        (progn
          (insert-file-contents "/proc/self/stat")
          (goto-char (point-max))
          (skip-chars-backward "^\n")
          (when (search-backward ")" nil t)
            (let ((rest (split-string
                         (buffer-substring (point) (line-end-position))
                         " " t)))
              (+ (string-to-number (nth 11 rest))
                 (string-to-number (nth 12 rest))))))
      (error nil))))

(defun eipb4--read-load1 ()
  "First field of /proc/loadavg, or 0.0 with a note if unreadable."
  (with-temp-buffer
    (condition-case err
        (progn (insert-file-contents "/proc/loadavg")
               (float (string-to-number (buffer-string))))
      (error (eipb4--note "meta" (format "loadavg unreadable: %s"
                                         (eipb4--err-str err)))
             0.0))))

(defun eipb4--read-nproc ()
  "Number of online CPUs: count the `processor' lines of /proc/cpuinfo.
Counting all lines is wrong -- /proc/cpuinfo carries ~25 lines per CPU,
which inflated nproc to ~550 on a 20-core host and made every G1
self_cpu_frac ~27x too small."
  (with-temp-buffer
    (condition-case nil
        (progn (insert-file-contents "/proc/cpuinfo")
               (goto-char (point-min))
               (let ((count 0))
                 (while (re-search-forward "^processor[ \t]*:" nil t)
                   (setq count (1+ count)))
                 (if (> count 0) count 1)))
      (error 1))))

(defun eipb4--cpu-fractions (wall)
  "Return (host_busy_frac self_cpu_frac foreign_cpu_frac) over the
window that just closed, or nil when /proc is unreadable.

ALL THREE ARE ON ONE SCALE: fraction of whole-host CPU capacity.

  host_busy_frac = d(host busy) / d(host total), where /proc/stat's
    total already sums every core, so one fully busy core on a 20-core
    host reads as ~0.05.
  self_cpu_frac  = this process's cores used, divided by nproc, i.e.
    the SAME whole-host scale.
  foreign_cpu_frac = max(0, host_busy_frac - self_cpu_frac): CPU the
    host spent that this emacs did not.

CORRECTED 2026-09-17 after the acceptance smoke: self CPU was first
divided by wall time alone, giving cores-per-second (0.93) while host
busy was whole-host (0.047).  Those two cannot be subtracted, and the
result clamped to 0.000 in every window -- a gate that can never fire.
self_cpu_frac is now normalized by nproc like the host figure.
`self_cores` is still emitted separately so the reader can see the
cores-used quantity the old (wrong-scale) number came from."
  (let* ((now (eipb4--stat-cpu))
         (self (eipb4--stat-self))
         (prev eipb4--prev-cpu))
    (setq eipb4--prev-cpu (list (nth 0 now) (nth 1 now) self wall))
    (when (and prev now self (> wall (nth 3 prev)) (> eipb4--nproc 0))
      (let* ((dbusy (- (nth 0 now) (nth 0 prev)))
             (dtotal (- (nth 1 now) (nth 1 prev)))
             (dself (- self (nth 2 prev)))
             (wall2 (- wall (nth 3 prev)))
             (host (if (> dtotal 0) (/ (float dbusy) dtotal) 0.0))
             (cores (/ (/ (float dself) eipb4--clk-tck) wall2))
             (mine (/ cores (float eipb4--nproc)))
             (foreign (max 0.0 (- host mine))))
        (cl-incf eipb4--cpu-samples)
        (list host mine foreign cores)))))

(defun eipb4--undo-measure ()
  "Read undo-list length on the touched file buffers.
PURE READ: length and the state test are the only operations used, so
the measured buffers' undo state is untouched.  Returns
(LENGTH STATE MEASURE-MS)."
  (let ((t0 (float-time)) (total 0) (state "NIL"))
    (dolist (b eipb4--buffers)
      (when (buffer-live-p b)
        (with-current-buffer b
          (cond ((eq buffer-undo-list t)
                 (setq state "DISABLED"))
                ((null buffer-undo-list) nil)
                (t (setq state "LIST")
                   (setq total (+ total (length buffer-undo-list))))))))
    (list total state (* (- (float-time) t0) 1000.0))))
(defconst eipb4--clock-source
  "float-time-wallclock;monotonic-time-NOT-AVAILABLE-IN-THIS-BUILD")

(defun eipb4--record (class ms)
  (push ms eipb4--win-ms)
  (push ms (gethash class eipb4--win-cls))
  (push ms (gethash class eipb4--all-cls))
  (let ((dt (- (float-time) eipb4--t0)))
    (when (< dt eipb4--bucket)
      (push ms eipb4--head-all)
      (push ms (gethash class eipb4--head-cls)))
    (when (>= dt (- eipb4--secs eipb4--bucket))
      (push ms eipb4--tail-all)
      (push ms (gethash class eipb4--tail-cls))))
  (cl-incf eipb4--ops)
  ;; G-a: one durable row per timed op, tagged with the window it
  ;; belongs to.  Append-only; nothing is rewritten or re-sorted.
  (cl-incf eipb4--seq)
  (cl-incf eipb4--ops-recorded)
  (cl-incf eipb4--ops-total-recorded)
  (eipb4--append-line
   (format "EIPB4|%s|win%02d/%s/op/%06d|d_ms|%.4f\n"
           eipb4--build eipb4--widx-now class eipb4--seq ms)))

(defun eipb4--op (class fn)
  (let* ((t0 (float-time)))
    (funcall fn)
    (redisplay t)
    (undo-boundary)
    (eipb4--record class (* (- (float-time) t0) 1000.0))))

(defun eipb4--window-close (widx g0 m0)
  (when eipb4--win-ms
    (setq eipb4--wins-done (1+ eipb4--wins-done))
    (eipb4--emit (format "win%02d" widx) "n"
                 (float (length eipb4--win-ms)))
    (dolist (p '(50 95 99))
      (eipb4--emit (format "win%02d" widx) (format "p%d" p)
                   (eipb4--pct eipb4--win-ms p)))
    (eipb4--emit (format "win%02d" widx) "max"
                 (car (last (sort (copy-sequence eipb4--win-ms) #'<))))
    (eipb4--emit (format "win%02d" widx) "gcs_delta"
                 (float (max 0 (- (or gcs-done 0) (or g0 0)))))
    (eipb4--emit (format "win%02d" widx) "memlimit_kb" (float (or m0 0)))
    ;; ---- G-a: window epoch, session age, per-op bookkeeping ----
    (eipb4--emit (format "win%02d" widx) "epoch" (float-time))
    (eipb4--emit (format "win%02d" widx) "session_age_s"
                 (- (float-time) eipb4--t0))
    (eipb4--emit (format "win%02d" widx) "win_duration_s"
                 (- (float-time) (or eipb4--win-start (float-time))))
    (eipb4--emit (format "win%02d" widx) "ops_recorded"
                 (float eipb4--ops-recorded))
    ;; every recorded op must belong to exactly this window, and the
    ;; recorded count must equal the aggregated count
    (eipb4--emit-raw (format "win%02d" widx) "consistency"
                     (if (= (float eipb4--ops-recorded)
                            (float (length eipb4--win-ms)))
                         "PASS_OPS_MATCH"
                       "FAIL_OPS_MISMATCH"))
    ;; ---- G1: load and CPU over the window that just closed ----
    (let ((fracs (eipb4--cpu-fractions (float-time)))
          (load (eipb4--read-load1)))
      (eipb4--emit (format "win%02d" widx) "load1" load)
      (when fracs
        (eipb4--emit (format "win%02d" widx) "host_busy_frac" (nth 0 fracs))
        (eipb4--emit (format "win%02d" widx) "self_cpu_frac" (nth 1 fracs))
        (eipb4--emit (format "win%02d" widx) "foreign_cpu_frac" (nth 2 fracs))
        (eipb4--emit (format "win%02d" widx) "self_cores" (nth 3 fracs)))
      (setq eipb4--prev-load load))
    ;; ---- G2: undo-list observation on the touched buffers ----
    (let ((u (eipb4--undo-measure)))
      (eipb4--emit (format "win%02d" widx) "undo_len" (float (nth 0 u)))
      (eipb4--emit-raw (format "win%02d" widx) "undo_len_state" (nth 1 u))
      (eipb4--emit (format "win%02d" widx) "undo_len_measure_ms" (nth 2 u)))
    ;; ---- G-b: the GC field T4 never emitted ----
    (eipb4--emit (format "win%02d" widx) "gc_cons_threshold"
                 (float (or gc-cons-threshold 0)))
    (eipb4--emit (format "win%02d" widx) "gcs_done"
                 (float (or gcs-done 0)))
    (eipb4--emit (format "win%02d" widx) "memory_limit"
                 (float (memory-limit)))
    (eipb4--emit-raw (format "win%02d" widx) "gc_pacing" "NATURAL")
    ;; ---- G-d: achieved duty cycle for this window ----
    (eipb4--emit (format "win%02d" widx) "cycles"
                 (float eipb4--win-cycles))
    (eipb4--emit (format "win%02d" widx) "busy_s" eipb4--win-busy)
    (eipb4--emit (format "win%02d" widx) "idle_s" eipb4--win-idle)
    (eipb4--emit (format "win%02d" widx) "pacing_floor_s"
                 (float eipb4--floor-s))
    (eipb4--emit-raw (format "win%02d" widx) "duty"
                     (if (> eipb4--win-idle 0.0)
                         "PACING_LIMITED"
                       "LOAD_LIMITED"))
    (eipb4--emit (format "win%02d" widx) "ops_per_cycle"
                 (if (> eipb4--win-cycles 0)
                     (/ (float (length eipb4--win-ms))
                        (float eipb4--win-cycles))
                   0.0))
    ;; per-class drift series (closed/stall row stability over time)
    (maphash
     (lambda (class ms)
       (let ((cell (format "win%02d/%s" widx class)))
         (dolist (p '(50 99))
           (eipb4--emit cell (format "p%d" p) (eipb4--pct ms p)))
         (eipb4--emit cell "max"
                      (car (last (sort (copy-sequence ms) #'<))))))
     eipb4--win-cls))
  (setq eipb4--win-ms nil
        eipb4--win-cls (make-hash-table :test 'equal)
        eipb4--ops-recorded 0
        eipb4--win-busy 0.0
        eipb4--win-idle 0.0
        eipb4--win-cycles 0))

(defun eipb4--ta-one (cell head tail)
  "Emit TA = p99(tail)/p99(head) for one series pair.  HARD GATE."
  (when (and (> (length head) 24) (> (length tail) 24))
    (let* ((ph (eipb4--pct head 99))
           (pt (eipb4--pct tail 99)))
      (when (> ph 0)
        (eipb4--emit cell "ta_ratio" (/ pt ph))
        (eipb4--emit cell "head_p99" ph)
        (eipb4--emit cell "tail_p99" pt)
        (eipb4--emit cell "head_n" (float (length head)))
        (eipb4--emit cell "tail_n" (float (length tail)))))))

(defun eipb4--emit-tail-amplification ()
  "TA = p99(last 10 min)/p99(first 10 min), overall + per class.
Frozen T4 metric definition (EIPB.md section T4).  HARD GATE."
  (eipb4--ta-one "ta/overall" eipb4--head-all eipb4--tail-all)
  (maphash
   (lambda (class _ignored)
     (eipb4--ta-one (concat "ta/" class)
                    (gethash class eipb4--head-cls)
                    (gethash class eipb4--tail-cls)))
   eipb4--all-cls))

;; ---------------- workload ----------------

(defun eipb4--cycle (cyc)
  (let ((cb (eipb4--find-mode-buffer eipb4--buffers 'c-mode))
        (eb (eipb4--find-mode-buffer eipb4--buffers 'emacs-lisp-mode))
        (ob (eipb4--find-mode-buffer eipb4--buffers 'org-mode)))
    ;; typing bursts (jit engaged)
    (switch-to-buffer cb)
    (goto-char (/ (+ (point-min) (point-max)) 2))
    (dotimes (_ 10)
      (eipb4--op "type-c" (lambda () (insert "x"))))
    (switch-to-buffer eb)
    (goto-char (/ (+ (point-min) (point-max)) 2))
    (dotimes (_ 10)
      (eipb4--op "type-el" (lambda () (insert "y"))))
    ;; completion round (native capf, self-scrubbing)
    (goto-char (- (point-max) 500))
    (let ((beg (point)))
      (insert "fn-")
      (eipb4--op "capf"
        (lambda ()
          (condition-case nil (completion-at-point) (error nil))))
      (let ((cw (get-buffer-window "*Completions*")))
        (when cw (delete-window cw)))
      (delete-region beg (point))
      (undo-boundary))
    ;; imenu refresh after edits
    (with-current-buffer eb
      (eipb4--op "imenu"
        (lambda () (ignore-errors (imenu--make-index-alist)))))
    ;; xref scan (real grep subprocess)
    (eipb4--op "xref"
      (lambda ()
        (ignore-errors
          (xref-matches-in-directory "fn_[0-9]+" "*" eipb4--dir nil))))
    ;; dired fresh small-dir listing
    (eipb4--op "dired"
      (lambda ()
        (let ((d (file-name-as-directory
                  (expand-file-name "small" eipb4--dir))))
          (unless (file-directory-p d)
            (make-directory d t)
            (dotimes (i 20)
              (write-region "" nil
                            (expand-file-name
                             (format "f-%02d.txt" i) d))))
          (let ((buf (dired d)))
            (with-current-buffer buf (revert-buffer))
            (kill-buffer buf)))))
    ;; org subtree cycles (+periodic global sweep)
    (when ob
      (switch-to-buffer ob)
      (goto-char (/ (+ (point-min) (point-max)) 4))
      (outline-next-heading)
      (dotimes (_ 2)
        (eipb4--op "orgcycle"
          (lambda () (condition-case nil (org-cycle) (error nil)))))
      (when (= (% cyc 25) 0)
        (dotimes (_ 2)
          (eipb4--op "orgglobal"
            (lambda ()
              (condition-case nil (org-global-cycle) (error nil)))))))
    ;; window edit cycling
    (dotimes (_ 4)
      (eipb4--op "winedit"
        (lambda ()
          (other-window 1)
          (insert "w"))))
    ;; forced-GC pause sample (pause-drift series)
    (eipb4--op "gcpause" (lambda () (garbage-collect)))
    ;; G-d: duty-cycle accounting, measured around the unchanged
    ;; pacing loop below.  Work time is everything up to the pacing
    ;; loop; idle time is the padding the floor forces.  T4 recorded
    ;; neither, which is how a late-session change of effective load
    ;; stayed invisible.
    (let ((t-work-done (float-time)))
      (setq eipb4--win-busy (+ eipb4--win-busy
                              (- t-work-done eipb4--t-cycle-start)))
      (cl-incf eipb4--win-cycles))
    ;; idle pacing: force a >=4 s cycle floor.  Plain sit-for can
    ;; return early on spurious pending-input, collapsing cycles to
    ;; ~1.2 s (smoke evidence); loop until the floor really elapsed.
    (while (< (float-time) (+ eipb4--t-cycle-start 4.0))
      (sit-for 0.5))
    (setq eipb4--win-idle
          (+ eipb4--win-idle
             (max 0.0 (- (float-time) eipb4--t-cycle-start 4.0))))
    ;; ---- Treatment arm ONLY (H3): suppress undo accumulation ----
    ;; This is the single place in the harness that sets
    ;; buffer-undo-list, it runs between cycles rather than inside a
    ;; measured op, and it is reached only when the run declares
    ;; EIPB_UNDO_ARM=treatment.  It destroys undo history and is an
    ;; attribution manipulation, never a recommended configuration.
    (when (equal eipb4--undo-arm "treatment")
      (dolist (b eipb4--buffers)
        (when (buffer-live-p b)
          (with-current-buffer b
            (setq buffer-undo-list nil)))))))

;; ---------------- main ----------------

(message "=== EIPB P41 SOAK BEGIN (%s) ===" eipb4--build)
(ignore-errors (set-frame-height (selected-frame) 50))
(ignore-errors (set-frame-width  (selected-frame) 170))
(eipb4--append-line
 (format "EIPB4|%s|meta|emacs_pid|%d\n" eipb4--build (emacs-pid)))

(condition-case err
    (let* ((dir (file-name-as-directory (make-temp-file "eipb-soak" t)))
           (files (eipb4--make-project dir))
           (t-end (+ (float-time) eipb4--secs))
           (t-session (float-time))
           (widx 1) (w-start (float-time))
           (g-win0 gcs-done) (m-win0 (memory-limit))
           (cyc 1))
      (setq eipb4--dir dir
            eipb4--nproc (eipb4--read-nproc)
            eipb4--win-ms nil
            eipb4--win-cls (make-hash-table :test 'equal)
            eipb4--all-cls (make-hash-table :test 'equal)
            eipb4--head-all nil
            eipb4--tail-all nil
            eipb4--head-cls (make-hash-table :test 'equal)
            eipb4--tail-cls (make-hash-table :test 'equal)
            eipb4--bucket (min 600.0 (/ eipb4--secs 3.0))
            eipb4--ops 0
            eipb4--wins-done 0)
      (dolist (f files)
        (find-file f)
        (push (current-buffer) eipb4--buffers))
      (setq eipb4--buffers (nreverse eipb4--buffers)
            eipb4--t0 (float-time)
            ;; window start tracks the LOOP's own window clock (w-start),
            ;; not the load origin: T4 set those two apart by the fixture
            ;; load time, and win_duration_s must describe the window.
            eipb4--win-start w-start
            eipb4--widx-now widx
            eipb4--seq 0
            eipb4--ops-recorded 0
            eipb4--ops-total-recorded 0
            eipb4--win-busy 0.0
            eipb4--win-idle 0.0
            eipb4--win-cycles 0
            eipb4--consistency-fails 0)
      ;; G-a/G-b/G-d session declarations, emitted once so a reader
      ;; never has to infer the clock or the pacing discipline
      (eipb4--emit-raw "meta" "clock_source" eipb4--clock-source)
      (eipb4--emit-raw "meta" "instrumentation"
                       "G-a_per-op+window-epoch__G-b_gc-cons-threshold__G-d_duty-cycle")
      (eipb4--emit "meta" "gc_cons_threshold" (float (or gc-cons-threshold 0)))
      (eipb4--emit "meta" "pacing_floor_s" (float eipb4--floor-s))
      (eipb4--emit "meta" "epoch" (float-time))
      (split-window-below)
      (other-window 1)
      (while (< (float-time) t-end)
        (setq eipb4--t-cycle-start (float-time))
        (condition-case ce
            (eipb4--cycle cyc)
          (error (eipb4--note "cycle" (format "err %S" ce))))
        (setq cyc (1+ cyc))
        (when (>= (- (float-time) w-start) eipb4--win-s)
          (eipb4--window-close widx g-win0 m-win0)
          (setq widx (1+ widx)
                w-start (float-time)
                eipb4--win-start w-start
                eipb4--widx-now widx
                g-win0 gcs-done
                m-win0 (memory-limit))))
      (eipb4--window-close widx g-win0 m-win0)
      ;; whole-run per-class dists
      (maphash
       (lambda (class ms)
         (let ((cell (concat "cls/" class)))
           (eipb4--emit cell "n" (float (length ms)))
           (dolist (p '(50 95 99))
             (eipb4--emit cell (format "p%d" p) (eipb4--pct ms p)))
           (eipb4--emit cell "max"
                        (car (last (sort (copy-sequence ms) #'<))))))
       eipb4--all-cls)
      ;; tail amplification -- HARD GATE metric
      (eipb4--emit-tail-amplification)
      ;; summary
      (eipb4--emit "meta" "wall_ms" (* (- (float-time) t-session) 1000.0))
      (eipb4--emit "meta" "ops" (float eipb4--ops))
      (eipb4--emit "meta" "ops_recorded" (float eipb4--ops-total-recorded))
      (eipb4--emit "meta" "ops_consistency"
                   (if (= eipb4--ops eipb4--ops-total-recorded) 1.0 0.0))
      (eipb4--emit "meta" "cycles" (float (1- cyc)))
      (eipb4--emit "meta" "windows_completed" (float eipb4--wins-done))
      ;; ---- G1 run-level CPU accounting over the whole run ----
      (let ((fracs (eipb4--cpu-fractions (float-time))))
        (when fracs
          (eipb4--emit "meta" "host_busy_frac_run" (nth 0 fracs))
          (eipb4--emit "meta" "self_cpu_frac_run" (nth 1 fracs))
          (eipb4--emit "meta" "foreign_cpu_frac_run" (nth 2 fracs))))
      (eipb4--emit "meta" "load1_run_end" (eipb4--read-load1))
      (eipb4--emit-raw "meta" "undo_arm" eipb4--undo-arm)
      (eipb4--emit "meta" "clk_tck" (float eipb4--clk-tck))
      (eipb4--emit "meta" "nproc" (float eipb4--nproc))
      ;; teardown (instrumented; runner classifies exit)
      (eipb4--note "teardown" "killing-buffers")
      (switch-to-buffer (get-buffer-create "*scratch*"))
      (let (kill-buffer-query-functions)
        (dolist (b eipb4--buffers)
          (with-current-buffer b (set-buffer-modified-p nil))
          (ignore-errors (kill-buffer b))))
      (eipb4--note "teardown" "deleting-tree")
      (ignore-errors (delete-directory dir t))
      (eipb4--note "teardown" "done")
      (dolist (p (process-list))
        (eipb4--note "teardown"
                     (format "live-process %s %s"
                             (process-name p) (process-status p))))
      (eipb4--note "teardown" "exit-clean")
      (let ((confirm-kill-processes nil))
        (kill-emacs 0)))
  (error
   (eipb4--append-line
    (format "EIPB4|%s|FATAL|msg|SOAK ERROR: %S\n" eipb4--build err))
   (let ((confirm-kill-processes nil))
     (kill-emacs 1))))
