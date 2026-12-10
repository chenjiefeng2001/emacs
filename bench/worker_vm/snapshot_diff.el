;;; snapshot_diff.el --- rope diff and incremental worker-cache refresh. -*- lexical-binding: t; -*-
;;
;; The opaque-snapshot increment made the snapshot itself O(1), but a
;; worker that needs the *text* still had to copy it whole with
;; `buffer-snapshot-text'.  This harness times the rope-level diff:
;;
;;   (buffer-snapshot-diff OLD NEW) => nil | [BEG END REPLACEMENT]
;;
;; with BEG/END as 0-based character offsets into OLD.  The diff walks
;; the two leaf sequences, skipping leaves shared by identity, and only
;; materializes the changed span.
;;
;; Output lines, all prefixed `DIFF|':
;;
;;   build            -- text size, first snapshot (rope build) cost.
;;   noop-same        -- diff of a snapshot against itself (BASE_EQ path).
;;   noop-fresh       -- diff of two snapshot objects over one rope.
;;   text-full        -- `buffer-snapshot-text' on the 1M-line text.
;;   substring-tail   -- copy of the last 1000 characters only.
;;   edit1-diff       -- diff cost after one character is typed.
;;   edit1-text       -- flat copy for contrast, same snapshot.
;;   edits100-diff    -- diff from the baseline to 100 scattered edits;
;;                       the replacement spans first..last edit, so this
;;                       line shows the torn-apart worst case.
;;   edits100-text    -- flat copy for contrast, same snapshot.
;;   refresh-full     -- worker cache: erase + insert whole text.
;;   refresh-patch    -- worker cache: delete/insert each consecutive diff.
;;   burst100-diff    -- diff after 100 consecutive inserts at one point;
;;                       the span should be just the burst.
;;   burst100-text    -- flat copy for contrast, same snapshot.
;;   verify           -- both caches match the source at the end.
;;   rope-rebuilds    -- snapshot rebuild counter before/after/delta.
;;
;; Knobs: SD_LINES (default 1000000), SD_EDITS (100), SD_BLOCKS (30),
;; SD_CALLS (10), SD_REFRESH (20).  Batch mode is enough; there is no UI
;; metric here.  Run with fewer lines to make it quick.

(require 'cl-lib)

(defconst sd--lines (string-to-number (or (getenv "SD_LINES") "1000000")))
(defconst sd--edits (string-to-number (or (getenv "SD_EDITS") "100")))
(defconst sd--blocks (string-to-number (or (getenv "SD_BLOCKS") "30")))
(defconst sd--calls (string-to-number (or (getenv "SD_CALLS") "10")))
(defconst sd--refresh (string-to-number (or (getenv "SD_REFRESH") "20")))

(defun sd--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)))
    (let* ((n (length s))
           (i (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
      (nth i s))))

(defun sd--emit (name fmt &rest args)
  (princ (concat "DIFF|" name "|" (apply #'format fmt args) "\n")))

(defun sd--time (fn blocks calls)
  "Return (P50 P99 MAX) usec per call for BLOCKS blocks of CALLS calls of FN."
  (let ((per nil))
    (dotimes (_ blocks)
      (let ((t1 (float-time)))
        (dotimes (_ calls)
          (funcall fn))
        (push (* 1e6 (/ (- (float-time) t1) (float calls))) per)))
    (list (sd--pct per 50) (sd--pct per 99) (apply #'max per))))

(defun sd--report (name r &optional extra)
  (sd--emit name "p50_us=%.3f p99_us=%.3f max_us=%.3f%s"
            (nth 0 r) (nth 1 r) (nth 2 r) (or extra "")))

(defun sd--cache-text (buf)
  (with-current-buffer buf
    (buffer-substring-no-properties (point-min) (point-max))))

(defun sd--refresh-full (buf text)
  (with-current-buffer buf
    (erase-buffer)
    (insert text)
    (set-buffer-modified-p nil)))

(defun sd--refresh-patch (buf diff)
  (with-current-buffer buf
    (when diff
      (let ((beg (1+ (aref diff 0)))
            (end (1+ (aref diff 1))))
        (delete-region beg end)
        (goto-char beg)
        (insert (aref diff 2))))
    (set-buffer-modified-p nil)))

(defun sd--build-text (lines)
  "Insert LINES 40-character lines into the current buffer."
  (let* ((line (concat (make-string 39 ?a) "\n"))
         (chunk (apply #'concat (make-list 1000 line)))
         (chunks (/ lines 1000)))
    (dotimes (_ chunks)
      (insert chunk))
    (dotimes (_ (- lines (* chunks 1000)))
      (insert line))))

(defun sd--phase-basics (s0 chars text0)
  "No-op diffs, flat copy, range copy."
  (sd--report "noop-same"
              (sd--time (lambda () (buffer-snapshot-diff s0 s0))
                        sd--blocks sd--calls))
  (sd--report "noop-fresh"
              (sd--time (lambda ()
                          (buffer-snapshot-diff s0 (buffer-snapshot)))
                        sd--blocks sd--calls))
  ;; Warm the allocator once so the first 38MB string allocation does
  ;; not inflate the copy number.
  (buffer-snapshot-text s0)
  (sd--report "text-full"
              (sd--time (lambda () (length (buffer-snapshot-text s0)))
                        (max 3 (/ sd--blocks 10)) 1))
  (sd--report "substring-tail"
              (sd--time (lambda ()
                          (buffer-snapshot-substring s0 (- chars 1000) chars))
                        sd--blocks sd--calls)))

(defun sd--phase-edit1 (s0 text0 half patch-cache full-cache)
  "Type one character at HALF and compare diff against a flat copy."
  (sd--refresh-full patch-cache text0)
  (sd--refresh-full full-cache text0)
  (goto-char (+ 1 half))
  (insert "X")
  (let* ((s1 (buffer-snapshot))
         (d1 (buffer-snapshot-diff s0 s1)))
    (unless (and d1 (= (aref d1 0) half) (= (aref d1 1) half)
                 (equal (aref d1 2) "X"))
      (error "edit1 diff wrong: %S" d1))
    (sd--report "edit1-diff"
                (sd--time (lambda () (buffer-snapshot-diff s0 s1))
                          sd--blocks sd--calls)
                (format " beg=%d end=%d repl_chars=%d"
                        (aref d1 0) (aref d1 1)
                        (length (aref d1 2))))
    (sd--report "edit1-text"
                (sd--time (lambda () (length (buffer-snapshot-text s1)))
                          (max 3 (/ sd--blocks 10)) 1))
    (sd--refresh-patch patch-cache d1)
    (sd--refresh-patch full-cache d1)))

(defun sd--phase-scattered (chars patch-cache full-cache)
  "Scatter edits, refresh both caches, report the torn-apart diff."
  (let* ((sbase (buffer-snapshot))
         (prev sbase)
         (base-chars (buffer-size))
         (last-diff nil)
         (full-times nil)
         (patch-times nil)
         (i 0))
    (dotimes (k sd--edits)
      (setq i (1+ i))
      ;; Recompute the point from the current size: earlier insertions
      ;; shift the later positions.
      (let ((pos (/ (* (buffer-size) i) (1+ sd--edits))))
        (goto-char (+ 1 pos))
        (insert (if (zerop (% i 2)) "y" "z")))
      (let* ((cur (buffer-snapshot))
             (diff (buffer-snapshot-diff prev cur))
             (text (buffer-snapshot-text cur)))
        (let ((t1 (float-time)))
          (sd--refresh-full full-cache text)
          (when (< k sd--refresh)
            (push (* 1e6 (- (float-time) t1)) full-times)))
        (let ((t1 (float-time)))
          (sd--refresh-patch patch-cache diff)
          (when (< k sd--refresh)
            (push (* 1e6 (- (float-time) t1)) patch-times)))
        (setq prev cur
              last-diff diff)))
    ;; The diff from the baseline to the final text is one contiguous
    ;; span.  With scattered edits it covers nearly the whole text.
    (let* ((s100 prev)
           (d100 (buffer-snapshot-diff sbase s100)))
      (sd--report "edits100-diff"
                  (sd--time (lambda () (buffer-snapshot-diff sbase s100))
                            (max 3 (/ sd--blocks 5)) 1)
                  (format " beg=%d end=%d torn_repl_chars=%d last_repl_chars=%d"
                          (if d100 (aref d100 0) -1)
                          (if d100 (aref d100 1) -1)
                          (if d100 (length (aref d100 2)) 0)
                          (if last-diff (length (aref last-diff 2)) 0)))
      (sd--report "edits100-text"
                  (sd--time (lambda () (length (buffer-snapshot-text s100)))
                            (max 3 (/ sd--blocks 10)) 1))
      (sd--report "refresh-full"
                  (list (sd--pct full-times 50)
                        (sd--pct full-times 99)
                        (apply #'max full-times))
                  (format " n=%d chars=%d"
                          (length full-times)
                          (buffer-snapshot-chars s100)))
      (sd--report "refresh-patch"
                  (list (sd--pct patch-times 50)
                        (sd--pct patch-times 99)
                        (apply #'max patch-times))
                  (format " n=%d per_edit_repl_max=%d"
                          (length patch-times)
                          (if last-diff (length (aref last-diff 2)) 0)))
      (let ((want (buffer-snapshot-text s100)))
        (sd--emit "verify"
                  "cache_patch_ok=%s cache_full_ok=%s chars=%d base_chars=%d"
                  (equal (sd--cache-text patch-cache) want)
                  (equal (sd--cache-text full-cache) want)
                  (length want) base-chars)))))

(defun sd--phase-burst ()
  "100 consecutive inserts at one point: the diff span is just the burst."
  (let* ((pos (/ (buffer-size) 2))
         (sbase (buffer-snapshot)))
    (dotimes (_ sd--edits)
      (goto-char (+ 1 pos))
      (insert "q"))
    (let* ((s2 (buffer-snapshot))
           (d (buffer-snapshot-diff sbase s2)))
      (sd--report "burst100-diff"
                  (sd--time (lambda () (buffer-snapshot-diff sbase s2))
                            sd--blocks sd--calls)
                  (format " beg=%d end=%d repl_chars=%d"
                          (if d (aref d 0) -1)
                          (if d (aref d 1) -1)
                          (if d (length (aref d 2)) 0)))
      (sd--report "burst100-text"
                  (sd--time (lambda () (length (buffer-snapshot-text s2)))
                            (max 3 (/ sd--blocks 10)) 1)))))

(defun sd--run ()
  (with-temp-buffer
    (sd--build-text sd--lines)
    (let* ((rebuilds-before (buffer-snapshot-rope-rebuilds))
           (chars (buffer-size))
           (t0 (float-time))
           (s0 (buffer-snapshot))
           (build-ms (* 1000 (- (float-time) t0)))
           (text0 (buffer-snapshot-text s0)))
      (sd--emit "build" "lines=%d chars=%d first_snap_ms=%.3f text_mb=%.1f"
                sd--lines chars build-ms (/ (length text0) 1048576.0))
      (sd--phase-basics s0 chars text0)
      (let ((patch-cache (generate-new-buffer " *sd patch*"))
            (full-cache (generate-new-buffer " *sd full*")))
        (unwind-protect
            (progn
              (sd--phase-edit1 s0 text0 (/ chars 2) patch-cache full-cache)
              (sd--phase-scattered chars patch-cache full-cache))
          (when (buffer-live-p patch-cache) (kill-buffer patch-cache))
          (when (buffer-live-p full-cache) (kill-buffer full-cache))))
      (sd--phase-burst)
      (sd--emit "rope-rebuilds" "before=%d after=%d delta=%d"
                rebuilds-before (buffer-snapshot-rope-rebuilds)
                (- (buffer-snapshot-rope-rebuilds) rebuilds-before)))))

(message "snapshot-diff: lines=%d edits=%d blocks=%d calls=%d"
         sd--lines sd--edits sd--blocks sd--calls)
(sd--run)
(kill-emacs 0)
