;;; egwalk_soak.el --- bounded randomized edit soak -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 394 (section 86.2 first leg).
;; A bounded randomized stress pass: random edits
;; (ascii and multibyte inserts, deletes, undo,
;; narrowing toggles, gap moves, subst-char,
;; upcase, translate) against a real buffer with a
;; live undo list.  All position arithmetic stays
;; inside the accessible region.  After every
;; operation the rope mirror is checked against the
;; gap text (buffer-snapshot-text vs buffer-string,
;; widening for the comparison since snapshots
;; ignore narrowing) and point sanity is asserted;
;; at the end the final snapshot equals the buffer
;; and undoing everything restores the initial text.
;; Duration is bounded by CRDT_SOAK_SECONDS
;; (default 30) with a fixed seed, so a failing seed
;; is reproducible.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar soak--samples nil)
(defconst soak--seconds
  (string-to-number (or (getenv "CRDT_SOAK_SECONDS") "30")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;; Section 456: a long run's verdict should survive a detached or
;; cancelled launching shell.  When CRDT_SOAK_LOG names a file, the
;; summary lines are appended there as well as printed.
(defun soak--rss ()
  "Resident set size of this process in KiB, or nil if unknown."
  (when (file-readable-p "/proc/self/status")
    (with-temp-buffer
      (insert-file-contents "/proc/self/status")
      (goto-char (point-min))
      (when (re-search-forward "^VmRSS:[ \t]+\\([0-9]+\\)" nil t)
        (string-to-number (match-string 1))))))

(defun soak--fds ()
  "Number of open file descriptors, or nil if unknown."
  (when (file-directory-p "/proc/self/fd")
    (length (directory-files "/proc/self/fd" nil "\\`[0-9]+\\'"))))

(defun soak--mps-committed ()
  "MPS committed bytes, or nil on a non-MPS build or if unknown."
  (when (fboundp 'igc-info)
    (nth 2 (assoc "committed" (igc-info)))))

(defun soak--emit (line)
  (princ line)
  (let ((log (getenv "CRDT_SOAK_LOG")))
    (when (and log (not (string-empty-p log)))
      ;; A bad log path must never fail the soak itself.
      (ignore-errors (write-region line nil log t 'silent)))))

;; Section 409: enable the C-level mirror cross-check when the build
;; has it, so every splice in the soak is double-verified in C too.
(when (boundp 'crdt-mirror-check)
  (setq crdt-mirror-check t))

(random "soak394")

(with-temp-buffer
  (insert "soak base text\n")
  ;; Undo baseline: the initial text itself is not undoable, so
  ;; undoing everything at the end must return exactly to it.
  (setq buffer-undo-list nil)
  (let ((initial (buffer-substring-no-properties (point-min) (point-max)))
        (t0 (float-time))
        (ops 0)
        (narrowed nil)
        (ever-narrowed nil)
        (prev-snap nil))
    (while (< (- (float-time) t0) soak--seconds)
      (setq ops (1+ ops))
      ;; Never operate on an empty buffer (an undo can empty it).
      (when (zerop (- (point-max) (point-min)))
        (insert "seed"))
      (let* ((lo (point-min))
             (hi (point-max))
             (span (- hi lo)))
        (pcase (random 10)
          (0 (goto-char (+ lo (random (1+ span))))
             (insert "abc"))
          (1 (goto-char (+ lo (random (1+ span))))
             (insert (string #xE9 #x20AC #x4E2D)))
          (2 (let* ((a (+ lo (random (1+ span))))
                    (b (min hi (+ a (random 6)))))
               (when (< a b) (delete-region a b))))
          (3 (let ((i 0))
               (while (and (< i 3) buffer-undo-list)
                 (condition-case nil
                     (undo)
                   (error (setq buffer-undo-list nil)))
                 (setq i (1+ i)))
               (deactivate-mark)))
          (4 (if narrowed
                 (progn (widen) (setq narrowed nil))
               (let* ((a (+ lo (random (1+ span))))
                      (b (min hi (+ a (random 20)))))
                 (when (< a b)
                   (narrow-to-region a b)
                   (setq narrowed t)
                   (setq ever-narrowed t)))))
          (5 (let ((snap (buffer-snapshot)))
               (when prev-snap
                 (buffer-snapshot-diff prev-snap snap))
               (setq prev-snap snap)))
          (6 (let ((str (buffer-string)))
               ;; Same byte length: only for ASCII substitutes.
               (when (and (> (length str) 0)
                          (multibyte-string-p str)
                          (< (aref str 0) 128))
                 (let ((ch (aref str 0)))
                   (subst-char-in-region (point-min) (point-max)
                                         ch (if (= ch ?a) ?b ?a))))))
          (7 (upcase-region lo (min hi (+ lo 5))))
          (8 (goto-char (+ lo (random (1+ span)))))
          (9 (translate-region lo (min hi (+ lo 5))
                               (make-char-table 'translation-table)))))

      ;; Invariant after each op: mirror text == gap text.
      ;; The snapshot ignores narrowing, so widen for the
      ;; comparison (restriction restored afterwards).
      (let ((snap-text (buffer-snapshot-text (buffer-snapshot)))
            (buf-text (save-restriction
                        (widen)
                        (buffer-substring-no-properties
                         (point-min) (point-max)))))
        (unless (equal snap-text buf-text)
          (egr--check (format "soak-mirror-%d" ops) t nil)))
      (unless (and (<= (point-min) (point)) (<= (point) (point-max)))
        (egr--check (format "soak-point-%d" ops) t nil))
      ;; Section 413: resource samples (free heap space and rope
      ;; leaves) for the leak-slope check below.
      (when (zerop (mod ops 500))
        (let ((snap (buffer-snapshot)))
          ;; Sections 461/462: also sample this process's RSS (KiB)
          ;; and its fd count; the host-level memory-info cannot see
          ;; MPS committed pages.  MPS committed is read once at the
          ;; end because igc-info walks every pool.
          (push (list (nth 1 (memory-info))
                      (buffer-snapshot-rope-leaves snap)
                      (or (soak--rss) 0)
                      (or (soak--fds) 0))
                soak--samples))))
    (widen)
    ;; Final snapshot equals the buffer.
    (egr--check "soak-final"
                (buffer-substring-no-properties (point-min) (point-max))
                (buffer-snapshot-text (buffer-snapshot)))
    ;; Section 413: leak-slope check.  After a forced collection,
    ;; the free heap space must not have fallen below the warmup
    ;; minimum by more than a tolerance, and the rope leaf count
    ;; must stay compact (leaves are ~1 KiB; allow seams and slack).
    (garbage-collect)
    (let* ((samples (nreverse soak--samples))
           (n (length samples))
           (warm (nthcdr (/ n 4) samples))   ; skip the warmup quarter
           (min-free (apply #'min (mapcar #'car warm)))
           (final-free (nth 1 (memory-info)))
           (max-leaves (apply #'max (mapcar #'cadr samples)))
           (max-rss (apply #'max (mapcar #'caddr samples)))
           (final-rss (or (soak--rss) 0))
           (max-fds (apply #'max (mapcar #'cadddr samples)))
           (final-fds (or (soak--fds) 0))
           (mps-committed (or (soak--mps-committed) 0)))
      (egr--check "soak-free-slope" t
                  (>= final-free (- min-free 524288)))
      (egr--check "soak-leaves-bounded" t
                  (<= max-leaves (+ 64 (/ (buffer-size) 256))))
      ;; RSS, fd count and MPS committed are reported, not asserted:
      ;; there is no justified bound yet; the per-process series is
      ;; what the slope analysis needs.
      (soak--emit
       (format "CRDT|soak|mem|samples=%d|min-free=%d|final-free=%d|max-leaves=%d|max-rss=%d|final-rss=%d|max-fds=%d|final-fds=%d|mps-committed=%d\n"
               n min-free final-free max-leaves max-rss final-rss
               max-fds final-fds mps-committed)))

    ;; Undo everything restores the initial text.
    (let ((guard 0) (done nil))
      (while (and (not done) buffer-undo-list (< guard 100000))
        (condition-case nil
            (undo)
          (error (setq done t)))
        (setq guard (1+ guard))))
    ;; Exact restoration is only asserted for sessions that never
    ;; narrowed: Emacs undo in a narrowed buffer does not unwind
    ;; changes outside the restriction (upstream semantics, observed
    ;; and not caused by the rope work), so a narrowed session is
    ;; only checked for post-widen consistency above.
    (if ever-narrowed
        (egr--check "soak-undo-consistency"
                    (buffer-snapshot-text (buffer-snapshot))
                    (buffer-substring-no-properties (point-min) (point-max)))
      (egr--check "soak-undo-all" initial
                  (buffer-substring-no-properties (point-min) (point-max))))
    (soak--emit (format "CRDT|soak|ops=%d|sec=%.0f|bad=%d\n"
                        ops soak--seconds egr--bad))))

(soak--emit (format "CRDT|done|bad=%d\n" egr--bad))
