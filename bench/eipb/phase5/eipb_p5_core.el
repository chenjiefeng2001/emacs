;;; eipb_p5_core.el --- EIPB Phase 5 P5-1 same-trace segment harness -*- lexical-binding: t; -*-
;;
;; Contract: ../PHASE5.md section 2 (P5-1), section 3 (P5-2).
;; Runs INSIDE a live tty emacs, same rig shape as P4.1/P4.2:
;;   emacs -nw -Q --no-site-file, frame forced to 170x50.
;; Prohibitions honoured: no redisplay / GC / allocator / ENCA change,
;; no advice and no hook installed on any measured path.  Everything
;; here is bracketing around calls this harness itself makes.
;;
;; Wire format (parent of the P5-0 probe format):
;;   EIPB5|<build>|<cell>|<metric>|<value>
;; Per-op rows are emitted individually so the analyzer can recompute
;; every statistic; per-cell aggregates are emitted too so a log is
;; self-contained.  ONE metric per (cell,metric) pair, always: the
;; P5-0 validator rejected duplicates and this log is held to the same
;; rule.
;;
;; ---- segment mapping: contract chain -> emacs tty boundary -------
;;
;;   contract segment     emacs boundary here                cells
;;   -------------------  ---------------------------------  --------------
;;   input-commit         op entry -> buffer state mutated    W1 W2 W3 W4 W5
;;   request-emit         op entry -> dispatch entered        X1
;;   backend-turnaround   dispatch -> backend returned        X1
;;   result-integrate     backend return -> result installed  X1
;;   display-commit       result in state -> (redisplay t)    all
;;
;; Every op emits FIVE segment rows; each is either a measured value
;; or N/A plus a field-specific reason.  Nothing is guessed and
;; nothing is merged silently (PHASE5.md section 2).  Reasons:
;;   LOCAL_EDIT_NO_DISPATCH          the op never leaves the editor
;;   NO_DISPATCH_AFTER_POPUP         resumed edit after a popup
;;   NO_INPUT_OP_IN_CELL             synthetic request, no input op
;;   SINGLE_CALL_DISPATCH_NOT_SEPARABLE  the whole request->result
;;                                    window is one synchronous call
;;   INLINE_SINGLE_CANDIDATE         no popup => one candidate only
;;   CAPF_SIGNALLED                  completion-at-point signalled
;;
;; backend_kind is DECLARED per cell, never inferred:
;;   LOCAL_EDIT_NO_BACKEND     local buffer edit, no backend exists
;;   LOCAL_CAPF_SYNC           in-process capf, synchronous, local
;;   GREP_SUBPROCESS_XREF      xref-matches-in-directory -> grep
;;   GREP_SUBPROCESS_DIRECT    this harness spawns grep itself
;;
;; Two consequences are load-bearing for P5-2 and are recorded here so
;; they cannot be forgotten at report time:
;;   1. A LOCAL_CAPF_SYNC turnaround can NEVER be compared with a
;;      language-server turnaround: different backend class
;;      (PHASE5.md section 3 trigger/cache/integration license).
;;   2. display_commit here is DISPLAY_COMMIT_TTY_FORCED_REDRAW, a
;;      forced tty repaint including terminal write.  A GUI IDE's
;;      first paint is a PERMANENT mismatch (PHASE5.md section 3).
;;
;; ---- completion evidence, and what it does NOT support ---------
;; Every completion op records prefix, md5 of the candidate set
;; actually OFFERED, candidate count, the integration observed
;; (popup / inline / none), the text capf inserted, and a
;; field-specific reason whenever the set is unavailable.  HIT and MISS
;; are DERIVED BY THE ANALYZER from that evidence; repetition alone
;; never establishes reuse and novelty alone never establishes a miss
;; (the P5-0 probe discipline, applied to the emacs side as well).
;;
;; VERIFIED FINDING, 2026-09-17, build A 32.0.50: stock capf in this
;; core-only -nw -Q rig offers NO candidate set at all -- nil in
;; emacs-lisp-mode, c-mode and fundamental-mode, with
;; completion-display-always forced, for prefixes occurring 50+ times
;; in the buffer.  So W2/W3 measure completion INVOCATION cost, not a
;; candidate event, and every op carries n_cand=0 with reason
;; NO_CANDIDATE_SET_OFFERED.  No HIT/MISS claim is licensed from this
;; rig; forcing a candidate source would mean reconfiguring
;; completion-at-point-functions, i.e. measuring a path no user runs.
;;
;; ---- declared extensions X1 / X2 (NOT frozen W rows) -----------
;; PHASE5.md section 3 nominates backend-turnaround as the segment
;; P5-2 should lean on, and no W row has any backend.  Both X cells
;; are excluded from every W-row statistic and from every W1..W5
;; verdict; they exist to answer one methodological question:
;;   X1/backend-chain  this harness spawns grep itself, so spawn,
;;                     process exit and parse ARE separable: the only
;;                     cell here with a real 5-segment chain.  It
;;                     measures the INSTRUMENTED path, not a user
;;                     command.
;;   X2/xref-userpath  the real user command xref-matches-in-directory
;;                     (grep subprocess inside xref.el).  One
;;                     synchronous call => the request..result window
;;                     is a single envelope, sub-segments N/A.  This
;;                     is the honest contrast to X1 and the reason
;;                     the envelope metric exists at all.
;;
;; ---- modes ------------------------------------------------------
;;   EIPB_P5_MODE=suite    one pass (W1..W5 + X1 + X2)
;;   EIPB_P5_MODE=agepair  pass at t0, idle EIPB_P5_AGE seconds in the
;;                         SAME session, identical pass again labelled
;;                         @age<secs>  (contract row W6)
;;   EIPB_P5_SCALE         float multiplier on op counts.  A scaled
;;                         run is labelled SCALED-RUN-NOT-MATRIX-
;;                         EVIDENCE and is a smoke check only.
;;
;; Rig state (uptime, load, memory-limit, gcs-done) is emitted per
;; pass, never assumed: PHASE5.md section 2 requires it because P4.2
;; showed rig-slot effects are real.

(require 'cl-lib)
(require 'subr-x)

;; Declared here so the completion cells can bind it per integration.
;; The binding is deliberately lexical-in-the-caller / dynamic-in-the
;; callee: the loop in w2/w3 wraps eipb5--completion-op, so capf AND
;; its redisplay both run with the requested integration.  Without this
;; declaration the byte compiler reports the binding as an unused
;; lexical variable (it cannot see the use inside the callee).
(defvar completion-display-always)

(defconst eipb5--build (or (getenv "EIPB_BUILD") "UNKNOWN"))
(defconst eipb5--log-file (or (getenv "EIPB_LOG") "/tmp/eipb_p51_out.txt"))
(defconst eipb5--mode (or (getenv "EIPB_P5_MODE") "suite"))
(defconst eipb5--age-s (string-to-number (or (getenv "EIPB_P5_AGE") "0")))
(defconst eipb5--scale (string-to-number (or (getenv "EIPB_P5_SCALE") "1")))

;; ------------------------------------------------------------------
;; state
;; ------------------------------------------------------------------

(defvar eipb5--seq 0)             ; op sequence, whole session
(defvar eipb5--t-session 0.0)     ; session origin (float-time)
(defvar eipb5--pass "t0")         ; current pass label
(defvar eipb5--pass-acc nil)      ; (cell . segment) -> list of ms
(defvar eipb5--na-counts nil)     ; (cell . seg . reason) -> integer
(defvar eipb5--op-counts nil)     ; cell -> integer
(defvar eipb5--dir nil)           ; fixture directory
(defvar eipb5--big nil)           ; ~1MB fixture file
(defvar eipb5--buffers nil)       ; small-file buffers (touched cells)
(defvar eipb5--candidate-pool nil) ; scratch buffer holding the candidate set
(defvar eipb5--extra nil)         ; buffers opened by W5/X cells

;; ------------------------------------------------------------------
;; emit helpers
;; ------------------------------------------------------------------

(defun eipb5--append-line (line)
  (with-temp-buffer
    (insert line)
    (append-to-file (point-min) (point-max) eipb5--log-file)))

(defun eipb5--emit (cell metric value)
  "Numeric metric, fixed 4 decimals."
  (eipb5--append-line
   (format "EIPB5|%s|%s|%s|%.4f\n" eipb5--build cell metric value)))

(defun eipb5--emit-raw (cell metric value)
  "Non-numeric metric (strings, counts, reasons)."
  (eipb5--append-line
   (format "EIPB5|%s|%s|%s|%s\n" eipb5--build cell metric value)))

(defun eipb5--note (cell text)
  (eipb5--append-line
   (format "EIPB5|%s|%s|msg|%s\n" eipb5--build cell text)))

(defun eipb5--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)) (n (length l)))
    (nth (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n))))) s)))

(defun eipb5--reps (n)
  "N scaled by EIPB5--SCALE, never below 1."
  (max 1 (round (* n eipb5--scale))))

(defun eipb5--bump (table key &optional by)
  (let ((cur (gethash key table)))
    (puthash key (+ (or cur 0) (or by 1)) table)))

;; ------------------------------------------------------------------
;; per-op segment recording
;; ------------------------------------------------------------------

(defun eipb5--op-id (cell)
  (cl-incf eipb5--seq)
  (eipb5--bump eipb5--op-counts cell)
  (format "%s/op/%06d" cell eipb5--seq))

(defun eipb5--seg (cell id seg ms)
  "Record one MEASURED segment: raw row + pass accumulator.
The accumulator maps (cell . segment) -> plain list of samples, the
same shape the P4.1/P4.2 harness used, so the analyzer sees one
convention across the whole corpus."
  (eipb5--emit-raw id seg (format "%.4f" ms))
  (let ((key (cons cell seg)))
    (puthash key (cons ms (gethash key eipb5--pass-acc)) eipb5--pass-acc))
  ms)

(defun eipb5--na (cell id seg reason)
  "Record one UNAVAILABLE segment: N/A + field-specific reason."
  (eipb5--emit-raw id seg "N/A")
  (eipb5--emit-raw id (concat seg "_reason") reason)
  (eipb5--bump eipb5--na-counts (list cell seg reason)))

(defun eipb5--ms (a b)
  "Milliseconds from A to B."
  (* (- b a) 1000.0))

;; ------------------------------------------------------------------
;; rig state (never assumed; emitted per pass)
;; ------------------------------------------------------------------

(defun eipb5--read-leading-number (path)
  "Leading number in PATH, or 0.0 with a recorded note if unreadable.
string-to-number parses the head of the string and ignores the tail,
which is what /proc/loadavg's three fields need."
  (with-temp-buffer
    (condition-case err
        (progn (insert-file-contents path)
               (float (string-to-number (buffer-string))))
      (error (eipb5--note "meta"
                          (format "unreadable %s: %s"
                                  path (eipb5--err-str err)))
             0.0))))

(defun eipb5--err-str (err)
  "Bounded, printable rendering of an error.
An error object can embed arbitrarily large data (an xref match list
once blew a whole log line to megabytes), so the message string is
used and truncated.  Never %S the object."
  (let ((s (condition-case nil (error-message-string err)
              (error "<unprintable error object>"))))
    (substring s 0 (min 200 (length s)))))

(defun eipb5--rig-state (label)
  (eipb5--emit-raw (format "pass/%s" label) "state" "BEGIN")
  (eipb5--emit (format "meta/%s" label) "session_wall_s"
               (- (float-time) eipb5--t-session))
  (eipb5--emit (format "meta/%s" label) "uptime_s"
               (eipb5--read-leading-number "/proc/uptime"))
  (eipb5--emit (format "meta/%s" label) "load1"
               (eipb5--read-leading-number "/proc/loadavg"))
  (eipb5--emit (format "meta/%s" label) "memory_limit" (float (memory-limit)))
  (eipb5--emit (format "meta/%s" label) "gcs_done" (float (or gcs-done 0)))
  (eipb5--emit (format "meta/%s" label) "buffer_count"
               (float (length (buffer-list))))
  (eipb5--emit-raw "meta" "emacs_version" emacs-version)
  (eipb5--emit-raw "meta" "display_meaning"
                   "DISPLAY_COMMIT_TTY_FORCED_REDRAW"))

;; ------------------------------------------------------------------
;; fixture (same generator shape as P4.1; deterministic content)
;; ------------------------------------------------------------------

(defun eipb5--unit-for (kind i)
  (pcase kind
    ("c"      (format "/* u%d */\nstatic int fn_%d(int a, int b)\n{\n    return a + b + %d;\n}\n\n" i i i))
    ("elisp"  (format "(defun fn-%d (a b)\n  \"Doc %d.\"\n  (+ a b %d))\n" i i i))
    ("python" (format "def fn_%d(a, b):\n    return a + b + %d\n\n" i i))
    (_        (format "printf_value_%04d payload line %d\n" i i))))

(defvar eipb5--project-spec
  '(("elisp" 4 30000) ("c" 4 30000) ("python" 2 15000) (nil 3 15000)))

(defun eipb5--ext-for (kind)
  (pcase kind ("c" "c") ("elisp" "el") ("python" "py") (_ "txt")))

(defun eipb5--make-project (dir)
  "Write the P5-1 fixture tree; returns the small-file list.
The ~1MB W5 file is written separately and NOT returned, so no cell
but W5 opens it."
  (let ((files nil) (idx 0))
    (dolist (spec eipb5--project-spec)
      (let ((kind (nth 0 spec)) (count (nth 1 spec)) (bytes (nth 2 spec)))
        (dotimes (f count)
          (let* ((base (if kind
                           (format "mod-%s-%02d.%s" kind f (eipb5--ext-for kind))
                         (format "data-%02d.txt" f)))
                 (path (expand-file-name base dir)))
            (with-temp-file path
              (while (< (buffer-size) bytes)
                (insert (eipb5--unit-for kind idx))
                (setq idx (1+ idx))))
            (push path files)))))
    (setq eipb5--big (expand-file-name "big-01.c" dir))
    (with-temp-file eipb5--big
      (while (< (buffer-size) 1048576)
        (insert (eipb5--unit-for "c" idx))
        (setq idx (1+ idx))))
    (nreverse files)))

(defun eipb5--find-mode-buffer (buffers mode)
  (cl-find-if (lambda (b) (with-current-buffer b (derived-mode-p mode)))
              buffers))

;; ------------------------------------------------------------------
;; W1 -- steady typing (sustained insert burst)
;; ------------------------------------------------------------------

(defun eipb5--w1 ()
  (let ((cell (format "W1/typing@%s" eipb5--pass))
        (buf (eipb5--find-mode-buffer eipb5--buffers 'c-mode))
        (n (eipb5--reps 120))
        (anchor nil))
    (eipb5--emit-raw cell "backend_kind" "LOCAL_EDIT_NO_BACKEND")
    (eipb5--emit-raw cell "op_shape" "insert_1B_at_mid_then_redraw")
    (switch-to-buffer buf)
    (setq anchor (/ (+ (point-min) (point-max)) 2))
    (goto-char anchor)
    (redisplay t)
    (dotimes (_ n)
      (let* ((id (eipb5--op-id cell))
             (t0 (float-time))
             (t1 (progn (insert "x") (float-time)))
             (t2 (progn (redisplay t) (float-time)))
             (t3 (progn (undo-boundary) (float-time))))
        (eipb5--seg cell id "input_commit_ms" (eipb5--ms t0 t1))
        (eipb5--na cell id "request_emit_ms" "LOCAL_EDIT_NO_DISPATCH")
        (eipb5--na cell id "backend_turnaround_ms" "LOCAL_EDIT_NO_DISPATCH")
        (eipb5--na cell id "result_integrate_ms" "LOCAL_EDIT_NO_DISPATCH")
        (eipb5--seg cell id "display_commit_ms" (eipb5--ms t1 t2))
        (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t2)))
        (eipb5--emit-raw id "harness_overhead_ms"
                         (format "%.4f" (eipb5--ms t2 t3)))))
    ;; scrub exactly the inserted run so the next cell sees the same text
    (save-excursion
      (goto-char anchor)
      (delete-region (point) (+ (point) n))
      (undo-boundary))))

;; ------------------------------------------------------------------
;; W2 / W3 -- completion, warm same prefix vs different prefix family
;; ------------------------------------------------------------------

(defun eipb5--candidate-evidence (beg prefix)
  "Return (SIG N INTEGRATION REASON? INSERTED) for the completion just
run, where BEG is where PREFIX was typed.

The inserted text is measured from AFTER the typed prefix.  Measuring
from BEG makes \"capf inserted nothing\" look identical to \"capf
inserted the prefix itself\" -- a false-positive HIT that the first
smoke run produced (inserted_text == prefix, reported as one inline
candidate).  A completion that inserted nothing is now recorded as
N/A candidates / integration none, which is the honest reading.

SIG is the md5 of the candidate set actually OFFERED, so HIT/MISS is
evidence-based rather than repetition-based."
  (let ((cb (get-buffer "*Completions*")))
    (if (and cb (buffer-live-p cb))
        (with-current-buffer cb
          (let* ((lines (split-string (buffer-string) "\n" t))
                 (cands (cl-remove-if (lambda (l) (string-empty-p l)) lines)))
            (list (secure-hash 'md5 (string-join (sort (copy-sequence cands)
                                                  #'string<) "\n"))
                  (length cands) "popup" nil "")))
      (let ((ins (buffer-substring-no-properties
                  (+ beg (length prefix)) (point))))
        (if (string-empty-p ins)
            (list (secure-hash 'md5 "") 0 "none"
                  "NO_CANDIDATE_SET_OFFERED" "")
          (list (secure-hash 'md5 ins) 1 "inline" "INLINE_SINGLE_CANDIDATE"
                (substring ins 0 (min 60 (length ins)))))))))

(defun eipb5--clean-prefix-site ()
  "Put point on a fresh empty line at a deterministic offset and
return that position.

A prefix typed in mid-token is not the prefix capf sees: the smoke run
inserted \"fn-1\" straight after existing text, capf matched a
different (longer) symbol, found ONE candidate and completed inline --
so the popup path was never reachable and the candidate set was never
observable.  A newline first guarantees a clean token boundary."
  (goto-char (- (point-max) 4000))
  (newline 1)
  (point))

(defun eipb5--make-candidate-pool ()
  "Scratch buffer holding a dense pool of fn-NNNN tokens.

Fixture decision forced by measurement, recorded so it is not
rediscovered: with the typed prefix at a clean token boundary, stock
completion-at-point returns NIL and offers no candidate set in ANY
mode tried -- emacs-lisp-mode, c-mode and fundamental-mode -- even with
completion-display-always forced and even though the prefix occurs 50+
times in the buffer (verified 2026-09-17, build A 32.0.50, core-only
-nw -Q rig).  The popup buffer is never created.

Consequence for the contract, stated in the report rather than hidden:
W2 (completion HIT) and W3 (completion MISS) are NOT satisfiable as
candidate-set events in this rig.  They measure completion INVOCATION
cost, and every op records n_cand=0 with reason
NO_CANDIDATE_SET_OFFERED, so no HIT/MISS claim can be licensed from
this rig.  Forcing a candidate source would mean changing
completion-at-point-functions, i.e. measuring something no user runs --
rejected under PHASE5.md section 2 (segments must reflect the subject,
never a reconfigured one).

The pool buffer is still used: it gives W2/W3/W4 a byte-identical,
mode-controlled buffer in all four builds and both integrations, which
is what makes those cells comparable at all."
  (let ((buf (get-buffer-create "*eipb-p5-cands*")))
    (with-current-buffer buf
      (setq buffer-undo-list t)
      (fundamental-mode)
      (erase-buffer)
      (dotimes (i 400)
        (insert (format "fn-%d token line %d\n" i i)))
      (goto-char (point-min))
      (current-buffer))))

(defun eipb5--completion-op (cell prefix)
  "One completion op.  Emits all five contract segments: measured
where this harness can bracket the boundary, N/A + reason where it
cannot.  The synchronous local capf window (dispatch -> result) is
emitted as dispatch_total_ms and its three inner segments are N/A:
splitting them would need advice on a measured path, which is
prohibited."
  (let* ((beg (eipb5--clean-prefix-site))
         (id (eipb5--op-id cell))
         (t0 (float-time)))
    (insert prefix)
    (let ((t1 (float-time)))
      (condition-case err
          (progn
            (completion-at-point)
            (let* ((t2 (float-time))
(ev (eipb5--candidate-evidence beg prefix))
                   (t3 (progn (redisplay t) (float-time)))
                   (t4 (progn (undo-boundary) (float-time))))
              (eipb5--emit-raw id "prefix" prefix)
              (eipb5--emit-raw id "cand_sig" (nth 0 ev))
              (eipb5--emit-raw id "n_cand" (number-to-string (nth 1 ev)))
              (eipb5--emit-raw id "integration" (nth 2 ev))
              (when (nth 3 ev)
                (eipb5--emit-raw id "n_cand_reason" (nth 3 ev)))
              (eipb5--emit-raw id "inserted_text" (nth 4 ev))
              (eipb5--seg cell id "input_commit_ms" (eipb5--ms t0 t1))
              (eipb5--na cell id "request_emit_ms"
                         "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
              (eipb5--na cell id "backend_turnaround_ms"
                         "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
              (eipb5--na cell id "result_integrate_ms"
                         "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
              (eipb5--seg cell id "display_commit_ms" (eipb5--ms t2 t3))
              (eipb5--emit-raw id "dispatch_total_ms"
                               (format "%.4f" (eipb5--ms t1 t2)))
              (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t3)))
              (eipb5--emit-raw id "harness_overhead_ms"
                               (format "%.4f" (eipb5--ms t3 t4)))))
        (error
         (let ((t2 (float-time)))
           (eipb5--note cell (format "capf_error op=%s err=%s" id (eipb5--err-str err)))
           (eipb5--emit-raw id "prefix" prefix)
           (eipb5--emit-raw id "n_cand" "N/A")
           (eipb5--emit-raw id "n_cand_reason" "CAPF_SIGNALLED")
           (eipb5--seg cell id "input_commit_ms" (eipb5--ms t0 t1))
           (eipb5--na cell id "request_emit_ms" "CAPF_SIGNALLED")
           (eipb5--na cell id "backend_turnaround_ms" "CAPF_SIGNALLED")
           (eipb5--na cell id "result_integrate_ms" "CAPF_SIGNALLED")
           (eipb5--na cell id "display_commit_ms" "CAPF_SIGNALLED")
           (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t2))))))
    ;; closing the popup window is part of the real flow, untimed
    (let ((cw (get-buffer-window "*Completions*")))
      (when cw (delete-window cw)))
    ;; scrub exactly this op's insertion; candidate text stays intact
    (save-excursion
      (goto-char beg)
      (delete-region beg (point-max))))))

(defun eipb5--w2 ()
  "W2 -- completion HIT: the SAME prefix on every op.

Run once per integration.  Stock capf completes INLINE for a single
candidate, in which case the candidate set is not observable at all
(n_cand_reason=INLINE_SINGLE_CANDIDATE) and a HIT claim would be
unfalsifiable.  The popup variant binds completion-display-always for
the duration of the loop so the candidate set IS offered in
*Completions* and can be hashed.  The cell label names the requested
integration; the per-op integration row is the evidence of what
actually happened."
  (dolist (mode '(inline popup))
    (let ((completion-display-always (eq mode 'popup))
          (cell (format "W2/capf-hit[%s]@%s" mode eipb5--pass))
          (buf eipb5--candidate-pool)
          (n (eipb5--reps 40)))
      (eipb5--emit-raw cell "backend_kind" "LOCAL_CAPF_SYNC")
      (eipb5--emit-raw cell "prefix_policy" "SAME_PREFIX_EVERY_OP")
      (eipb5--emit-raw cell "integration_requested"
                       (upcase (symbol-name mode)))
      (switch-to-buffer buf)
      (goto-char (- (point-max) 400))
      (dotimes (_ n)
        (eipb5--completion-op cell "fn-1")))))

(defun eipb5--w3 ()
  "W3 -- completion MISS: prefixes from a family W2 never used.

Novelty alone does not establish a miss (PHASE5-PROBE.md); novelty is
recorded and the analyzer checks the candidate signatures actually
differ from W2's before any miss claim is licensed."
  (dolist (mode '(inline popup))
    (let ((completion-display-always (eq mode 'popup))
          (cell (format "W3/capf-miss[%s]@%s" mode eipb5--pass))
          (buf eipb5--candidate-pool)
          (n (eipb5--reps 40)))
      (eipb5--emit-raw cell "backend_kind" "LOCAL_CAPF_SYNC")
      (eipb5--emit-raw cell "prefix_policy"
                       "ROTATE_FOUR_PREFIX_FAMILIES_DIFFERENT_FROM_W2")
      (eipb5--emit-raw cell "integration_requested"
                       (upcase (symbol-name mode)))
      (switch-to-buffer buf)
      (goto-char (- (point-max) 400))
      (dotimes (i n)
        (eipb5--completion-op
         cell (nth (% i 4) '("fn-2" "fn-3" "fn-4" "fn-5")))))))
;; ------------------------------------------------------------------
;; W4 -- edit-after-completion (Stage-D evidence row)
;; The measured chain is the RESUMED-EDIT chain: popup already up,
;; user types again.  No request/backend/result is dispatched.
;; ------------------------------------------------------------------

(defun eipb5--w4 ()
  (let ((cell (format "W4/edit-after-completion@%s" eipb5--pass))
        (buf eipb5--candidate-pool)
        (n (eipb5--reps 40)))
    (eipb5--emit-raw cell "backend_kind" "LOCAL_EDIT_NO_BACKEND")
    (eipb5--emit-raw cell "op_shape"
                     "capf_then_edit_with_popup_state_present")
    (switch-to-buffer buf)
    (goto-char (- (point-max) 400))
    (dotimes (_ n)
      (let* ((beg (eipb5--clean-prefix-site))
             (id (eipb5--op-id cell))
             (t0 (float-time)))
        (insert "fn-1")
        (condition-case nil (completion-at-point) (error nil))
        (let* ((ev (eipb5--candidate-evidence beg "fn-1"))
               (t-popup (progn (redisplay t) (float-time)))
               (t-edit (progn (insert "zz") (float-time)))
               (t-del (progn (delete-char -2) (float-time)))
               (t-after (progn (redisplay t) (float-time)))
               (t-ob (progn (undo-boundary) (float-time))))
          (eipb5--emit-raw id "cand_sig" (nth 0 ev))
          (eipb5--emit-raw id "n_cand" (number-to-string (nth 1 ev)))
          (eipb5--emit-raw id "integration" (nth 2 ev))
          (when (nth 3 ev)
            (eipb5--emit-raw id "n_cand_reason" (nth 3 ev)))
          (eipb5--emit-raw id "inserted_text" (nth 4 ev))
          (eipb5--emit-raw id "popup_display_ms"
                           (format "%.4f" (eipb5--ms t0 t-popup)))
          ;; input-commit == the resumed edit itself
          (eipb5--seg cell id "input_commit_ms"
                      (+ (eipb5--ms t-popup t-edit) (eipb5--ms t-edit t-del)))
          (eipb5--na cell id "request_emit_ms" "NO_DISPATCH_AFTER_POPUP")
          (eipb5--na cell id "backend_turnaround_ms" "NO_DISPATCH_AFTER_POPUP")
          (eipb5--na cell id "result_integrate_ms" "NO_DISPATCH_AFTER_POPUP")
          (eipb5--seg cell id "display_commit_ms" (eipb5--ms t-del t-after))
          (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t-after)))
          (eipb5--emit-raw id "harness_overhead_ms"
                           (format "%.4f" (eipb5--ms t-after t-ob))))
      (let ((cw (get-buffer-window "*Completions*")))
        (when cw (delete-window cw)))
      (save-excursion
        (goto-char beg)
        (delete-region beg (point-max)))))))

;; ------------------------------------------------------------------
;; W5 -- large-file local edit (~1MB buffer, local-region ops)
;; ------------------------------------------------------------------

(defun eipb5--w5 ()
  (let ((cell (format "W5/large-file@%s" eipb5--pass))
        (buf (find-file eipb5--big))
        (n (eipb5--reps 60))
        (mid nil))
    (eipb5--emit-raw cell "backend_kind" "LOCAL_EDIT_NO_BACKEND")
    (eipb5--emit-raw cell "op_shape" "ins_mid_1B|del_mid_1B|ins_eob_1B")
    (push buf eipb5--extra)
    (switch-to-buffer buf)
    (setq mid (/ (point-max) 2))
    (eipb5--emit "meta/W5/size_bytes" "buffer_size" (float (buffer-size)))
    (redisplay t)
    (dotimes (i n)
      (let* ((id (eipb5--op-id cell))
             (shape (cond ((= 0 (% i 3)) "ins_mid_1B")
                          ((= 1 (% i 3)) "del_mid_1B")
                          (t "ins_eob_1B")))
             (t0 (float-time)))
        (pcase shape
          ("ins_mid_1B" (save-excursion (goto-char mid) (insert "x")))
          ("del_mid_1B" (save-excursion (goto-char mid) (delete-char -1)))
          ("ins_eob_1B" (goto-char (point-max)) (insert "y")))
        (let* ((t1 (float-time))
               (t2 (progn (redisplay t) (float-time)))
               (t3 (progn (undo-boundary) (float-time))))
          (eipb5--emit-raw id "op_shape" shape)
          (eipb5--seg cell id "input_commit_ms" (eipb5--ms t0 t1))
          (eipb5--na cell id "request_emit_ms" "LOCAL_EDIT_NO_DISPATCH")
          (eipb5--na cell id "backend_turnaround_ms" "LOCAL_EDIT_NO_DISPATCH")
          (eipb5--na cell id "result_integrate_ms" "LOCAL_EDIT_NO_DISPATCH")
          (eipb5--seg cell id "display_commit_ms" (eipb5--ms t1 t2))
          (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t2)))
          (eipb5--emit-raw id "harness_overhead_ms"
                           (format "%.4f" (eipb5--ms t2 t3))))))
    (with-current-buffer buf
      (set-buffer-modified-p nil))
    (kill-buffer buf)
    (setq eipb5--extra (delq buf eipb5--extra))))

;; ------------------------------------------------------------------
;; X1 -- declared extension: real backend, complete 5-segment chain
;; This harness spawns grep itself, so request-emit (spawn returned),
;; backend-turnaround (process exited) and result-integrate (output
;; parsed) ARE separable.  Measures the INSTRUMENTED path, not a user
;; command.  input-commit is N/A: the cell contains no editor input.
;; ------------------------------------------------------------------

(defun eipb5--x1 ()
  (let ((cell (format "X1/backend-chain@%s" eipb5--pass))
        (n (eipb5--reps 20)))
    (eipb5--emit-raw cell "backend_kind" "GREP_SUBPROCESS_DIRECT")
    (eipb5--emit-raw cell "path" "INSTRUMENTED_NOT_A_USER_COMMAND")
    (eipb5--emit-raw cell "spawn_mode"
                     "ASYNC_PROCESS_SO_SPAWN_AND_EXIT_ARE_SEPARABLE")
    (dotimes (_ n)
      (let* ((id (eipb5--op-id cell))
             (out (generate-new-buffer-name "*eipb-p5-grep*"))
             (t0 (float-time))
             (proc nil))
        ;; ASYNC on purpose: make-process returning IS the request-emit
        ;; boundary, and the wait below IS the backend boundary.  A
        ;; synchronous call-process would collapse both into one span.
        (setq proc (make-process
                   :name "eipb-p5-grep"
                   :command (list "grep" "-rEl" "fn_[0-9]+" eipb5--dir)
                   :buffer out :connection-type 'pipe
                   :noquery t))
        (let ((t1 (float-time)))
          (while (not (memq (process-status proc) '(exit signal)))
            (accept-process-output proc))
          (let* ((status (process-exit-status proc))
                 (t2 (float-time))
                 (lines nil))
            (with-current-buffer out
              (setq lines (split-string (buffer-string) "\n" t)))
            (let ((t3 (float-time)))
              (switch-to-buffer out)
              (goto-char (point-min))
              (let ((t4 (progn (redisplay t) (float-time)))
                    (t5 (progn (undo-boundary) (float-time))))
                (eipb5--emit-raw id "backend_exit_status"
                                 (number-to-string status))
                (eipb5--emit-raw id "n_result_lines"
                                 (number-to-string (length lines)))
                (eipb5--na cell id "input_commit_ms" "NO_INPUT_OP_IN_CELL")
                (eipb5--seg cell id "request_emit_ms" (eipb5--ms t0 t1))
                (eipb5--seg cell id "backend_turnaround_ms" (eipb5--ms t1 t2))
                (eipb5--seg cell id "result_integrate_ms" (eipb5--ms t2 t3))
                (eipb5--seg cell id "display_commit_ms" (eipb5--ms t3 t4))
                (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t4)))
                (eipb5--emit-raw id "harness_overhead_ms"
                                 (format "%.4f" (eipb5--ms t4 t5))))))
            (with-current-buffer out (set-buffer-modified-p nil)))
          (let (kill-buffer-query-functions)
            (kill-buffer out))))))

;; ------------------------------------------------------------------
;; X2 -- declared extension: the real user command, envelope only
;; VERIFIED 2026-09-17 in this build: xref-matches-in-directory with a
;; nil predicate returns a LIST of match groups, not a buffer.  The
;; command also presents nothing by itself -- the user picks a group
;; afterwards -- so display-commit is genuinely N/A here, not merely
;; hard to time.  This cell is the honest contrast to X1: the user path
;; collapses request..result into one span and shows nothing.
;; ------------------------------------------------------------------

(defun eipb5--xref-item-count (res)
  "Total match items across all groups of RES (a list of groups)."
  (let ((n 0))
    (dolist (group res)
      (setq n (+ n (length group))))
    n))

(defun eipb5--xref-op (cell)
  "One xref-matches-in-directory call: envelope only, nothing displayed.

VERIFIED 2026-09-17 in this build: with a nil predicate the command
returns a LIST of match groups, not a buffer, and it presents nothing
by itself -- the user picks a group afterwards.  display-commit is
therefore genuinely N/A here, not merely hard to time."
  (let* ((id (eipb5--op-id cell))
         (t0 (float-time))
         (res (xref-matches-in-directory "fn_[0-9]+" "*" eipb5--dir nil))
         (t1 (float-time)))
    (eipb5--emit-raw id "n_result_groups" (number-to-string (length res)))
    (eipb5--emit-raw id "n_result_items"
                     (number-to-string (eipb5--xref-item-count res)))
    (eipb5--na cell id "input_commit_ms" "NO_INPUT_OP_IN_CELL")
    (eipb5--na cell id "request_emit_ms" "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
    (eipb5--na cell id "backend_turnaround_ms"
               "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
    (eipb5--na cell id "result_integrate_ms"
               "SINGLE_CALL_DISPATCH_NOT_SEPARABLE")
    (eipb5--na cell id "display_commit_ms" "COMMAND_PRESENTS_NO_BUFFER")
    (eipb5--emit-raw id "dispatch_total_ms" (format "%.4f" (eipb5--ms t0 t1)))
    (eipb5--emit-raw id "total_ms" (format "%.4f" (eipb5--ms t0 t1)))))

(defun eipb5--x2 ()
  (let ((cell (format "X2/xref-userpath@%s" eipb5--pass))
        (n (eipb5--reps 20)))
    (eipb5--emit-raw cell "backend_kind" "GREP_SUBPROCESS_XREF")
    (eipb5--emit-raw cell "path" "USER_COMMAND_xref-matches-in-directory")
    (eipb5--emit-raw cell "return_shape" "LIST_OF_GROUPS_VERIFIED_2026-09-17")
    (dotimes (_ n)
      (eipb5--xref-op cell))))
;; ------------------------------------------------------------------
;; pass runner + aggregates
;; ------------------------------------------------------------------

(defun eipb5--aggregate ()
  "Per-cell per-segment aggregates for the current pass.
One metric per (cell, metric): <seg>_n / _p50 / _p95 / _p99 / _max,
plus ops for the op count.  No bare n / p50 keys (collision-free)."
  (maphash
   (lambda (key ms)
     (when (and ms (listp ms))
       (let ((cell (car key)) (seg (cdr key)))
         (eipb5--emit cell (concat seg "_n") (float (length ms)))
         (dolist (p '(50 95 99))
           (eipb5--emit cell (format "%s_p%d" seg p) (eipb5--pct ms p)))
         (eipb5--emit cell (concat seg "_max")
                      (car (last (sort (copy-sequence ms) #'<)))))))
   eipb5--pass-acc)
  (maphash
   (lambda (cell n)
     (eipb5--emit cell "ops" (float n)))
   eipb5--op-counts))

(defun eipb5--na-ledger ()
  "Machine-generated missing-field ledger for the current pass."
  (maphash
   (lambda (key n)
     (let ((cell (nth 0 key)) (seg (nth 1 key)) (reason (nth 2 key)))
       (let ((c (format "na/%s/%s" cell seg)))
         (eipb5--emit-raw c (format "reason_%s" reason) "1")
         (eipb5--emit c "n" (float n)))))
   eipb5--na-counts))

(defun eipb5--pass-run (label)
  (setq eipb5--pass label
        eipb5--pass-acc (make-hash-table :test 'equal)
        eipb5--na-counts (make-hash-table :test 'equal)
        eipb5--op-counts (make-hash-table :test 'equal))
  (eipb5--rig-state label)
  (let ((t-pass (float-time)))
    (dolist (cell '(eipb5--w1 eipb5--w2 eipb5--w3 eipb5--w4 eipb5--w5
                    eipb5--x1 eipb5--x2))
      (condition-case err
          (funcall cell)
        (error (eipb5--note (format "pass/%s" label)
                            (format "CELL ERROR %s: %s" cell (eipb5--err-str err))))))
    (eipb5--emit (format "meta/%s" label) "wall_s"
                 (- (float-time) t-pass))
    (eipb5--aggregate)
    (eipb5--na-ledger)
    (eipb5--emit-raw (format "pass/%s" label) "result" "DONE")))

;; ------------------------------------------------------------------
;; main
;; ------------------------------------------------------------------

(message "=== EIPB P51 SEGMENT HARNESS BEGIN (%s) ===" eipb5--build)
(ignore-errors (set-frame-height (selected-frame) 50))
(ignore-errors (set-frame-width (selected-frame) 170))
(setq make-backup-files nil)
(setq eipb5--t-session (float-time))

(eipb5--emit "meta" "emacs_pid" (float (emacs-pid)))
(eipb5--emit-raw "meta" "mode" eipb5--mode)
(eipb5--emit-raw "meta" "age_secs" (number-to-string eipb5--age-s))
(eipb5--emit "meta" "scale" eipb5--scale)
(eipb5--emit-raw "meta" "emacs_version" emacs-version)
(eipb5--emit-raw "meta" "cell_scope" "W1_W5_CONTRACT_ROWS__X1_X2_DECLARED_EXT")
(when (< eipb5--scale 1.0)
  (eipb5--note "meta" "SCALED-RUN-NOT-MATRIX-EVIDENCE"))

(condition-case err
    (let ((dir (file-name-as-directory (make-temp-file "eipb-p5" t))))
      (setq eipb5--dir dir
            eipb5--extra nil)
      (dolist (f (eipb5--make-project dir))
        (find-file f)
        (push (current-buffer) eipb5--buffers))
      (setq eipb5--buffers (nreverse eipb5--buffers))
      ;; candidate-pool fixture: declared, so no reader can mistake the
      ;; completion cells' buffer for a project file
      (setq eipb5--candidate-pool (eipb5--make-candidate-pool))
      (eipb5--emit "cell/W2-W3-W4" "candidate_pool_bytes"
                   (float (with-current-buffer eipb5--candidate-pool
                             (buffer-size))))
      (eipb5--emit-raw "cell/W2-W3-W4" "candidate_pool_mode" "fundamental-mode")
      (eipb5--emit-raw "cell/W2-W3-W4" "candidate_pool_reason"
                       "STOCK_CAPF_OFFERS_NO_SET_VERIFIED_2026-09-17_ALL_MODES")
      (split-window-below)
      (other-window 1)
      ;; ---- pass 1: session age t0 ----
      (eipb5--pass-run "t0")
      ;; ---- pass 2: contract row W6, SAME session, age +AGE ----
      (when (and (string= eipb5--mode "agepair") (> eipb5--age-s 0))
        (let ((t-idle (float-time)))
          (eipb5--note "pass/age-gap" "idle-wait")
          (while (< (- (float-time) t-idle) eipb5--age-s)
            (sit-for 60))
          (eipb5--emit "pass/age-gap" "idle_s" (- (float-time) t-idle))
          (eipb5--emit-raw "pass/age-gap" "idle_body" "sit-for-60-loop")
          (eipb5--pass-run (format "age%d" (round eipb5--age-s)))))
      ;; ---- session summary ----
      (eipb5--emit "meta" "wall_s" (- (float-time) eipb5--t-session))
      (eipb5--emit "meta" "ops" (float eipb5--seq))
      (eipb5--emit "meta" "gcs_done_end" (float (or gcs-done 0)))
      (eipb5--emit "meta" "memory_limit_end" (float (memory-limit)))
      ;; ---- teardown (instrumented; runner classifies exit) ----
      (eipb5--note "teardown" "killing-buffers")
      (switch-to-buffer (get-buffer-create "*scratch*"))
      (let (kill-buffer-query-functions)
        (dolist (b (append eipb5--buffers eipb5--extra
                           (and eipb5--candidate-pool
                                (list eipb5--candidate-pool))))
          (when (buffer-live-p b)
            (with-current-buffer b (set-buffer-modified-p nil))
            (ignore-errors (kill-buffer b)))))
      (eipb5--note "teardown" "deleting-tree")
      (ignore-errors (delete-directory dir t))
      (eipb5--note "teardown" "done")
      (dolist (p (process-list))
        (eipb5--note "teardown"
                     (format "live-process %s %s"
                             (process-name p) (process-status p))))
      (eipb5--note "teardown" "exit-clean")
      (let ((confirm-kill-processes nil))
        (kill-emacs 0)))
  (error
   (eipb5--append-line
    (format "EIPB5|%s|FATAL|msg|P51 ERROR: %s\n" eipb5--build (eipb5--err-str err)))
   (let ((confirm-kill-processes nil))
     (kill-emacs 1))))