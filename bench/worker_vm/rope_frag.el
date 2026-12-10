;;; rope_frag.el --- bound rope leaf growth after many small edits. -*- lexical-binding: t; -*-
;;
;; A rope with one leaf per edit grows without bound: diff and text
;; extraction walk the leaves, so a one-character diff can become
;; hundreds of times slower than on a freshly built rope of the same
;; text.  `buffer_rope_after_change' now drops the rope after a budget
;; of edits proportional to the text size, and the next snapshot
;; rebuilds a compact tree.  This harness measures the bound.
;;
;; Output lines, all prefixed `FRAG|':
;;   clean      -- one-char diff and full text copy before any edits.
;;   dirty      -- the same after RF_EDITS scattered edits, plus the
;;                 deferred rebuild cost of the first snapshot.
;;   fresh      -- same text in a new buffer, i.e. an ideal rope.
;;   rebuilds   -- snapshot rope rebuild counter before/after/delta.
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
  (let* ((reb0 (buffer-snapshot-rope-rebuilds))
         (clean-diff (rf--one-diff))
         (clean-text (rf--text))
         (snap nil))
    (rf--emit "clean" "chars=%d diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
              rf--chars (nth 0 clean-diff) (nth 1 clean-diff) clean-text)

    ;; Scattered small edits with no snapshot in between.  The rope is
    ;; maintained until it trips the budget, then dropped; the rest of
    ;; the edits accumulate in the gap buffer.  The first snapshot
    ;; afterwards pays for the compact rebuild.
    (dotimes (i rf--edits)
      (goto-char (+ 1 (mod (* i 7919) (buffer-size))))
      (insert "x"))
    (let ((t1 (float-time)))
      (setq snap (buffer-snapshot))
      (rf--emit "dirty" "chars=%d edits=%d rebuild_us=%.1f"
                (buffer-size) rf--edits (* 1e6 (- (float-time) t1))))

    (let* ((dirty-diff (rf--one-diff))
           (dirty-text (rf--text))
           (final (buffer-snapshot-text snap)))
      (rf--emit "dirty_diff" "diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
                (nth 0 dirty-diff) (nth 1 dirty-diff) dirty-text)
      (with-temp-buffer
        (insert final)
        (let ((fresh-diff (rf--one-diff))
              (fresh-text (rf--text)))
          (rf--emit "fresh"
                    "chars=%d diff_p50_us=%.1f diff_max_us=%.1f text_us=%.1f"
                    (buffer-size) (nth 0 fresh-diff) (nth 1 fresh-diff)
                    fresh-text)
          (rf--emit "ratio" "dirty_vs_fresh_diff=%.1f dirty_vs_fresh_text=%.1f"
                    (/ (nth 0 dirty-diff) (max 0.001 (nth 0 fresh-diff)))
                    (/ dirty-text (max 0.001 fresh-text))))))

    (rf--emit "rebuilds" "before=%d after=%d delta=%d"
              reb0 (buffer-snapshot-rope-rebuilds)
              (- (buffer-snapshot-rope-rebuilds) reb0))))

(princ "FRAG done\n")
(kill-emacs 0)
