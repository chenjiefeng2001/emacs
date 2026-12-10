;;; rope_frag.el --- keep the snapshot rope compact across many edits. -*- lexical-binding: t; -*-
;;
;; Every incremental edit splits leaves at the change and joins the
;; pieces again.  Without coalescing, each edit leaves one small leaf
;; behind: the tree's leaf count grows with the edit history and both
;; `buffer-snapshot-diff' and `buffer-snapshot-text' walk the leaves.
;; `rope_join' now merges the two leaves on the seam when the result
;; stays within two nominal leaves, and `buffer_rope_after_change'
;; checks the leaf count every `max (1024, chars / 4096)' edits as a
;; fallback.
;;
;; Output lines, all prefixed `FRAG|':
;;   clean       -- leaves, one-char diff and full text copy before edits.
;;   dirty       -- the same after RF_EDITS scattered edits, plus the
;;                  cost of the next snapshot (O(1) when coalescing worked).
;;   fresh       -- the same text in a new buffer, i.e. an ideal rope.
;;   ratio       -- dirty / fresh diff and text times.
;;   rebuilds    -- snapshot rebuild counter before/after/delta; the base
;;                  and fresh-buffer snapshots build once each, and the
;;                  edited buffer should not rebuild.
;;
;; Knobs: RF_CHARS (default 1000000), RF_EDITS (default 20000),
;; RF_CALLS (default 10).

(require 'cl-lib)

(defconst rf--chars (string-to-number (or (getenv "RF_CHARS") "1000000")))
(defconst rf--edits (string-to-number (or (getenv "RF_EDITS") "20000")))
(defconst rf--calls (string-to-number (or (getenv "RF_CALLS") "10")))

(defun rf--pct (l p)
  (let* ((s (sort (copy-sequence l) #'<))
         (n (length s))
         (i (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
    (nth i s)))

(defun rf--one-diff ()
  "Time one-character diffs in the current buffer; return (P50 MAX)."
  (let ((prev (buffer-snapshot))
        (times nil))
    (dotimes (i rf--calls)
      (goto-char (+ 1 (/ (buffer-size) 2)))
      (insert (if (zerop (% i 2)) "y" "z"))
      (let ((cur (buffer-snapshot))
            (t1 (float-time)))
        (buffer-snapshot-diff prev cur)
        (push (* 1e6 (- (float-time) t1)) times)
        (setq prev cur)))
    (list (rf--pct times 50) (apply #'max times))))

(defun rf--text ()
  (let ((snap (buffer-snapshot))
        (t1 (float-time)))
    (length (buffer-snapshot-text snap))
    (* 1e6 (- (float-time) t1))))

(defun rf--emit (name &rest args)
  (princ (concat "FRAG|" name "|" (apply #'format args) "\n")))

(with-temp-buffer
  (insert (make-string rf--chars ?a))
  (let* ((base (buffer-snapshot))
         (clean-diff (rf--one-diff))
         (clean-text (rf--text))
         ;; Captured after the base snapshot and the clean probes, all of
         ;; which reuse the rope.  Any increase below is the edited
         ;; buffer rebuilding.
         (reb0 (buffer-snapshot-rope-rebuilds)))
    (rf--emit "clean"
              "chars=%d leaves=%d diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
              rf--chars (buffer-snapshot-rope-leaves base)
              (nth 0 clean-diff) (nth 1 clean-diff) clean-text)

    ;; Scattered small edits with no snapshot in between.  The joins
    ;; coalesce the seam leaves, so the tree should stay near the
    ;; compact shape.
    (dotimes (i rf--edits)
      (goto-char (+ 1 (mod (* i 7919) (buffer-size))))
      (insert "x"))

    (let ((t1 (float-time))
          (snap nil))
      (setq snap (buffer-snapshot))
      (let ((snapshot-us (* 1e6 (- (float-time) t1)))
            (leaves (buffer-snapshot-rope-leaves snap))
            (after (buffer-snapshot-rope-rebuilds)))
        (rf--emit "dirty" "chars=%d edits=%d leaves=%d snapshot_us=%.1f"
                  (buffer-size) rf--edits leaves snapshot-us)
        (rf--emit "rebuilds" "before=%d after=%d delta=%d"
                  reb0 after (- after reb0)))
      (let* ((dirty-diff (rf--one-diff))
             (dirty-text (rf--text))
             (final (buffer-snapshot-text snap)))
        (rf--emit "dirty_diff"
                  "diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
                  (nth 0 dirty-diff) (nth 1 dirty-diff) dirty-text)
        (with-temp-buffer
          (insert final)
          (let* ((fresh (buffer-snapshot))
                 (fresh-diff (rf--one-diff))
                 (fresh-text (rf--text)))
            (rf--emit "fresh"
                      "chars=%d leaves=%d diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
                      (buffer-size) (buffer-snapshot-rope-leaves fresh)
                      (nth 0 fresh-diff) (nth 1 fresh-diff) fresh-text)
            (rf--emit "ratio"
                      "dirty_vs_fresh_diff=%.1f dirty_vs_fresh_text=%.1f"
                      (/ (nth 0 dirty-diff) (max 0.001 (nth 0 fresh-diff)))
                      (/ dirty-text (max 0.001 fresh-text)))))))))

(princ "FRAG done\n")
(kill-emacs 0)
