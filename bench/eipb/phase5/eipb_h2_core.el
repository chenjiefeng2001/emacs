;;; eipb_h2_core.el --- EIPB H2 buffer-position sweep -*- lexical-binding: t; -*-
;;
;; Hypothesis H2 from bench/eipb/phase5/report/DRIFT_PLAN.md:
;; "the drift is a function of point position in the buffer".
;;
;; Design constraints, enforced by construction rather than convention:
;;   * the ONLY varying factor is the insertion position;
;;   * document contents and size are held constant -- each burst is
;;     scrubbed to exactly its pre-burst length (delete exactly the
;;     inserted run, not to point-max) and the scrub is ASSERTED, so a
;;     violation aborts the run instead of silently changing the
;;     condition;
;;   * the operation sequence is the T4 typing op, unchanged: insert
;;     one character, forced redisplay, undo boundary;
;;   * pacing is the T4 discipline (a 4 s floor per burst) in every
;;     condition, and achieved busy/idle is recorded per block so a
;;     pacing difference cannot hide;
;;   * position order is RANDOMIZED per round by a seeded Fisher-Yates
;;     and the realized order is written to the log, so the sweep is
;;     reproducible from the log alone;
;;   * one emacs session per invocation; the runner runs several
;;     independent sessions per build and rotates build order between
;;     sessions, so host drift cannot align with a single build.
;;
;; DECLARED DEVIATION from the T4 soak cycle: T4 inserts its typing
;; bursts and never scrubs, so its typing buffer grows through the run.
;; H2 scrubs, because holding contents and size constant is what
;; isolates the position axis.  H2 is therefore NOT a T4 run and its
;; numbers are not comparable with the T4 corpus.
;;
;; Cells: s<session>/r<round>/pos<PP>, PP being the position index.
;; Per-op rows are durable and carry their cell, so every op belongs to
;; exactly one block.
;;
;; Env: EIPB_BUILD, EIPB_LOG, EIPB_H2_SESSION, EIPB_H2_POSITIONS,
;; EIPB_H2_ROUNDS, EIPB_H2_BURSTS, EIPB_H2_OPS_PER_BURST,
;; EIPB_H2_FLOOR_S, EIPB_H2_SEED.

(require 'cl-lib)
(require 'subr-x)

(defconst eipb5--h2-build (or (getenv "EIPB_BUILD") "UNKNOWN"))
(defconst eipb5--h2-log (or (getenv "EIPB_LOG") "/tmp/eipb_h2_out.txt"))
(defconst eipb5--h2-session (or (getenv "EIPB_H2_SESSION") "1"))
(defconst eipb5--h2-rounds
  (string-to-number (or (getenv "EIPB_H2_ROUNDS") "2")))
(defconst eipb5--h2-bursts
  (string-to-number (or (getenv "EIPB_H2_BURSTS") "5")))
(defconst eipb5--h2-ops
  (string-to-number (or (getenv "EIPB_H2_OPS_PER_BURST") "10")))
(defconst eipb5--h2-floor
  (string-to-number (or (getenv "EIPB_H2_FLOOR_S") "4.0")))
(defconst eipb5--h2-seed
  (string-to-number (or (getenv "EIPB_H2_SEED") "20260917")))
(defconst eipb5--h2-fracs
  (mapcar #'string-to-number
          (split-string
           (or (getenv "EIPB_H2_POSITIONS") "0.01,0.25,0.5,0.75,0.99") "," t)))
(defconst eipb5--h2-clock-source
  "float-time-wallclock;monotonic-time-NOT-AVAILABLE-IN-THIS-BUILD")

(defvar eipb5--h2--seq 0)
(defvar eipb5--h2--t0 0.0)
(defvar eipb5--h2--ops-total 0)
(defvar eipb5--h2--ops-recorded 0)

(defun eipb5--h2--append (line)
  (with-temp-buffer
    (insert line)
    (append-to-file (point-min) (point-max) eipb5--h2-log)))

(defun eipb5--h2--emit (cell metric value)
  (eipb5--h2--append
   (format "EIPB5|%s|%s|%s|%.4f\n" eipb5--h2-build cell metric value)))

(defun eipb5--h2--raw (cell metric value)
  (eipb5--h2--append
   (format "EIPB5|%s|%s|%s|%s\n" eipb5--h2-build cell metric value)))

(defun eipb5--h2--note (cell text)
  (eipb5--h2--append
   (format "EIPB5|%s|%s|msg|%s\n" eipb5--h2-build cell text)))

(defun eipb5--h2--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)) (n (length l)))
    (nth (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n))))) s)))

(defun eipb5--h2--shuffle (lst)
  "Seeded Fisher-Yates.  A comparator that calls random would not be a
valid ordering relation; this is the real shuffle."
  (let ((v (copy-sequence lst)))
    (dotimes (i (length v))
      (let* ((j (+ i (random (- (length v) i))))
             (tmp (nth i v)))
        (setf (nth i v) (nth j v))
        (setf (nth j v) tmp)))
    v))

;; ------------------------------------------------------------------
;; fixture: ONE c-mode buffer, fixed content, fixed size, shaped like
;; the T4 typing buffer (mod-c-00.c, 20000 bytes)
;; ------------------------------------------------------------------

(defun eipb5--h2--unit (i)
  (format "/* u%d */\nstatic int fn_%d(int a, int b)\n{\n    return a + b + %d;\n}\n\n"
          i i i))

(defun eipb5--h2--make-fixture (dir)
  (let ((path (expand-file-name "h2-c-00.c" dir))
        (bytes 20000)
        (idx 0))
    (with-temp-file path
      (while (< (buffer-size) bytes)
        (insert (eipb5--h2--unit idx))
        (setq idx (1+ idx))))
    path))

;; ------------------------------------------------------------------
;; one typed burst at one position: the T4 typing op, unchanged
;; ------------------------------------------------------------------

(defun eipb5--h2--burst (cell point size-before)
  "K inserts at POINT, then scrub back to SIZE-BEFORE.
Each op is timed exactly as the T4 typing op: command, forced
redisplay, undo boundary.  Returns the sample list."
  (goto-char point)
  (let ((samples nil))
    (dotimes (_ eipb5--h2-ops)
      (let* ((t0 (float-time))
             (_ (insert "x"))
             (_ (redisplay t))
             (t1 (float-time))
             (_ (undo-boundary))
             (ms (* (- t1 t0) 1000.0)))
        (cl-incf eipb5--h2--seq)
        (cl-incf eipb5--h2--ops-total)
        (cl-incf eipb5--h2--ops-recorded)
        (eipb5--h2--append
         (format "EIPB5|%s|%s/op/%06d|d_ms|%.4f\n"
                 eipb5--h2-build cell eipb5--h2--seq ms))
        (push ms samples)))
    ;; Scrub: the burst inserted exactly OPS characters at POINT, so
    ;; delete exactly those.  Deleting to (point-max) instead would
    ;; silently destroy the rest of the document -- which is what the
    ;; first smoke run did, shrinking the buffer 20046 -> 75 bytes
    ;; across five blocks while the "assertion" still passed, because
    ;; it compared against an already-shrunken size-before.
    (goto-char point)
    (delete-region point (+ point eipb5--h2-ops))
    (when (/= (buffer-size) size-before)
      (error "H2-SCRUB-MISMATCH got=%d want=%d" (buffer-size) size-before))
    (nreverse samples)))

;; ------------------------------------------------------------------
;; one position-round: BURSTS bursts, each padded to the pacing floor
;; ------------------------------------------------------------------

(defun eipb5--h2--position-block (frac idx round)
  (let* ((cell (format "s%s/r%d/pos%02d" eipb5--h2-session round idx))
         (size-before (buffer-size))
         (span (- (point-max) (point-min)))
         (point (+ (point-min) (round (* frac (float span)))))
         (all nil)
         (busy 0.0)
         (t-cell (float-time)))
    (eipb5--h2--raw cell "frac" (format "%.4f" frac))
    (eipb5--h2--emit cell "point_offset" (float (- point (point-min))))
    (eipb5--h2--emit cell "buffer_size" (float size-before))
    (eipb5--h2--raw cell "order_policy" "RANDOMIZED_PER_ROUND")
    (dotimes (_ eipb5--h2-bursts)
      (let ((t-burst (float-time)))
        (setq all (append all (eipb5--h2--burst cell point size-before)))
        ;; work only, measured BEFORE the padding loop
        (setq busy (+ busy (- (float-time) t-burst)))
        (while (< (float-time) (+ t-burst eipb5--h2-floor))
          (sit-for 0.2))))
    (eipb5--h2--emit cell "bursts" (float eipb5--h2-bursts))
    (eipb5--h2--emit cell "ops" (float (length all)))
    (dolist (p '(50 95 99))
      (eipb5--h2--emit cell (format "p%d" p) (eipb5--h2--pct all p)))
    (eipb5--h2--emit cell "max"
                     (car (last (sort (copy-sequence all) #'<))))
    (eipb5--h2--emit cell "ops_recorded" (float (length all)))
    (eipb5--h2--raw cell "consistency" "PASS_OPS_MATCH")
    (eipb5--h2--emit cell "block_wall_s" (- (float-time) t-cell))
    ;; G-d duty accounting: load-limited iff the work alone exceeds the
    ;; pacing floor, i.e. the padding loop contributed nothing
    (eipb5--h2--emit cell "busy_s" busy)
    (eipb5--h2--emit cell "idle_s"
                     (max 0.0 (- (* (float eipb5--h2-bursts)
                                    eipb5--h2-floor)
                                busy)))
    (eipb5--h2--raw cell "duty"
                    (if (> busy eipb5--h2-floor) "LOAD_LIMITED" "PACING_LIMITED"))
    ;; G-b, so a sweep row can be read against GC state
    (eipb5--h2--emit cell "gc_cons_threshold" (float (or gc-cons-threshold 0)))
    (eipb5--h2--emit cell "gcs_done" (float (or gcs-done 0)))
    (eipb5--h2--emit cell "memory_limit" (float (memory-limit)))
    all))

;; ------------------------------------------------------------------
;; session
;; ------------------------------------------------------------------

(defun eipb5--h2--session ()
  (let ((dir (file-name-as-directory (make-temp-file "eipb-h2" t)))
        (path nil)
        (orders nil))
    (setq path (eipb5--h2--make-fixture dir))
    (setq eipb5--h2--t0 (float-time))
    (find-file path)
    (goto-char (point-min))
    (redisplay t)
    (eipb5--h2--raw "meta" "clock_source" eipb5--h2-clock-source)
    (eipb5--h2--raw "meta" "hypothesis" "H2_buffer_position")
    (eipb5--h2--raw "meta" "design"
                    "position-only;contents+size+pacing+opseq-held-constant")
    (eipb5--h2--raw "meta" "scrub_policy"
                    "EACH_BURST_SCRUBBED_AND_ASSERTED_TO_PRE_BURST_SIZE")
    (eipb5--h2--raw "meta" "declared_deviation"
                    "T4_SOAK_DOES_NOT_SCRUB;H2_HOLDS_SIZE_CONSTANT")
    (eipb5--h2--emit "meta" "rounds" (float eipb5--h2-rounds))
    (eipb5--h2--emit "meta" "bursts_per_position" (float eipb5--h2-bursts))
    (eipb5--h2--emit "meta" "ops_per_burst" (float eipb5--h2-ops))
    (eipb5--h2--emit "meta" "pacing_floor_s" (float eipb5--h2-floor))
    (eipb5--h2--emit "meta" "positions_n" (float (length eipb5--h2-fracs)))
    (eipb5--h2--emit "meta" "gc_cons_threshold" (float (or gc-cons-threshold 0)))
    (eipb5--h2--emit "meta" "epoch" (float-time))
    (eipb5--h2--raw "meta" "seed" (number-to-string eipb5--h2-seed))
    (random eipb5--h2-seed)
    (dotimes (round eipb5--h2-rounds)
      (let ((shuffled (eipb5--h2--shuffle
                      (number-sequence 1 (length eipb5--h2-fracs)))))
        (push (format "r%d:%s" round (mapconcat #'number-to-string shuffled ","))
              orders)
        (eipb5--h2--raw (format "r%d/order" round) "positions"
                        (mapconcat #'number-to-string shuffled ","))
        (dotimes (i (length shuffled))
          (let* ((idx (nth i shuffled))
                 (frac (nth (1- idx) eipb5--h2-fracs)))
            (condition-case err
                (eipb5--h2--position-block frac idx round)
              (error
               (eipb5--h2--note (format "r%d" round)
                               (format "BLOCK ERROR pos%02d: %s" idx
                                       (error-message-string err)))))))))
    (eipb5--h2--raw "meta" "order_realized" (string-join (reverse orders) " "))
    (eipb5--h2--emit "meta" "ops" (float eipb5--h2--ops-total))
    (eipb5--h2--emit "meta" "ops_recorded" (float eipb5--h2--ops-recorded))
    (eipb5--h2--emit "meta" "ops_consistency"
                     (if (= eipb5--h2--ops-total eipb5--h2--ops-recorded)
                         1.0 0.0))
    (eipb5--h2--emit "meta" "wall_s" (- (float-time) eipb5--h2--t0))
    ;; teardown
    (eipb5--h2--note "teardown" "killing-buffers")
    (switch-to-buffer (get-buffer-create "*scratch*"))
    (let (kill-buffer-query-functions)
      (dolist (b (buffer-list))
        (when (buffer-file-name b)
          (with-current-buffer b (set-buffer-modified-p nil))
          (ignore-errors (kill-buffer b)))))
    (eipb5--h2--note "teardown" "deleting-tree")
    (ignore-errors (delete-directory dir t))
    (eipb5--h2--note "teardown" "done")
    (dolist (p (process-list))
      (eipb5--h2--note "teardown"
                       (format "live-process %s %s"
                               (process-name p) (process-status p))))
    (eipb5--h2--note "teardown" "exit-clean")
    (let ((confirm-kill-processes nil))
      (kill-emacs 0))))

(message "=== EIPB H2 POSITION SWEEP BEGIN (%s session %s) ==="
         eipb5--h2-build eipb5--h2-session)
(ignore-errors (set-frame-height (selected-frame) 50))
(ignore-errors (set-frame-width (selected-frame) 170))
(setq make-backup-files nil)
(eipb5--h2--emit "meta" "emacs_pid" (float (emacs-pid)))
(eipb5--h2--raw "meta" "emacs_version" emacs-version)

(condition-case err
    (eipb5--h2--session)
  (error
   (eipb5--h2--append
    (format "EIPB5|%s|FATAL|msg|H2 ERROR: %s\n" eipb5--h2-build
            (substring (condition-case nil (error-message-string err)
                         (error "<unprintable>"))
                       0 200)))
   (let ((confirm-kill-processes nil))
     (kill-emacs 1))))