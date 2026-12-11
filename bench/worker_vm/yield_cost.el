;;; yield_cost.el --- what does the spin loop's gap actually measure? -*- lexical-binding: t; -*-
;;
;;   YA_ARM=yield taskset -c 4 ./src/emacs -Q --batch \
;;     -l bench/worker_vm/yield_cost.el
;;
;; Sections 27 and 29 measured a "UI work gap" between iterations of a
;; loop that did a tiny edit and then thread-yield.  Before blaming that
;; gap on GC or the process, measure the loop itself with no worker and
;; different wait primitives:
;;
;;   plain  -- no wait at all
;;   yield  -- thread-yield
;;   sleep  -- sleep-for 0.0001
;;   acpo   -- accept-process-output nil 0.001
;;
;; YA_PAUSE sets the MPS pause target through `igc--set-pause-time`
;; before the loop: 0.001 for 1 ms, 0.0005 for 0.5 ms, or "inf" for
;; unbounded.  Section 30 uses this sweep to show that the gap is the
;; incremental collector pausing, not the wait primitive.
;;
;; Each arm runs in a fresh process.  A gap that only appears in the
;; yield arm belongs to the yield primitive, not to the UI.

(require 'cl-lib)

(defvar ya--gaps nil)
(defvar ya--seconds (string-to-number (or (getenv "YA_SECONDS") "0.6")))

(defun ya--igc (name)
  "Return the NBYTES field of IGC-INFO entry NAME, or nil."
  (let ((entry (assoc name (igc-info))))
    (and entry (nth 2 entry))))

(when (getenv "YA_PAUSE")
  (let* ((text (getenv "YA_PAUSE"))
         (pause (if (equal text "inf")
                    1.0e+INF
                  (string-to-number text)))
         (before (ya--igc "committed")))
    (igc--set-pause-time pause)
    (princ (format "YA|pause|text=%s|seconds=%S|committed-before=%S\n"
                   text pause before))))

(defun ya--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun ya--spin (mode)
  (setq ya--gaps nil)
  (let ((end (+ (float-time) ya--seconds))
        (last (float-time)))
    (with-temp-buffer
      (while (< (float-time) end)
        (insert "x")
        (delete-char -1)
        (pcase mode
          ('plain nil)
          ('yield (thread-yield))
          ('sleep (sleep-for 0.0001))
          ('acpo (accept-process-output nil 0.001))
          (_ (error "Unknown mode %s" mode)))
        (let ((now (float-time)))
          (push (- now last) ya--gaps)
          (setq last now)))))
  (let* ((sorted (sort (copy-sequence ya--gaps) #'<))
         (n (length sorted))
         (over5 (cl-count-if (lambda (x) (> x 0.005)) ya--gaps))
         (over16 (cl-count-if (lambda (x) (> x 0.016)) ya--gaps)))
    (princ (format
            "YA|%s|n=%d|p50=%.2f|p99=%.2f|max=%.2f|over5=%d|over16=%d|committed=%S\n"
            mode n
            (* 1000 (ya--percentile sorted 0.5))
            (* 1000 (ya--percentile sorted 0.99))
            (* 1000 (car (last sorted)))
            over5 over16 (ya--igc "committed")))))

(let ((mode (intern (or (getenv "YA_ARM") "yield"))))
  (ya--spin mode)
  (princ "YIELD COST done\n"))

;;; yield_cost.el ends here
