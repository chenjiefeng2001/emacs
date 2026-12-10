;;; snapshot_opaque.el --- opacity and O(1) accessors for buffer snapshots. -*- lexical-binding: t; -*-
;;
;; The opaque-snapshot increment replaces the plain vector with a
;; pseudovector so `aref'/`aset' cannot reach the immutable rope root.
;; This harness proves the opacity and times the new accessors:
;;
;;   SNAP|type|...        -- (buffer-snapshot-p snap)=t, (vectorp snap)=nil,
;;                           and `aref' signals.
;;   SNAP|<accessor>|...  -- per-call cost in SO_BLOCKS blocks of SO_CALLS
;;                           calls; the accessors read counts stored in the
;;                           rope, so the number should not grow with size.
;;   SNAP|buffer-snapshot-text|... -- flat copy, for contrast (O(chars)).
;;
;; Knobs: SO_CHARS (default 1000000), SO_BLOCKS (100), SO_CALLS (200),
;; SO_TEXT_BLOCKS (5), SO_TEXT_CALLS (20).  Batch mode is enough; there is
;; no UI metric.  Run it at several SO_CHARS values to see the accessors
;; stay flat while text copying grows.

(require 'cl-lib)

(defconst so--chars (string-to-number (or (getenv "SO_CHARS") "1000000")))
(defconst so--blocks (string-to-number (or (getenv "SO_BLOCKS") "100")))
(defconst so--calls (string-to-number (or (getenv "SO_CALLS") "200")))
(defconst so--text-blocks (string-to-number (or (getenv "SO_TEXT_BLOCKS") "5")))
(defconst so--text-calls (string-to-number (or (getenv "SO_TEXT_CALLS") "20")))

(defun so--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)))
    (let* ((n (length s))
           (i (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
      (nth i s))))

(defun so--emit (name fmt &rest args)
  (princ (concat "SNAP|" name "|" (apply #'format fmt args) "\n")))

(defun so--time (fn blocks calls)
  "Return (P50 P99 MAX) usec per call for BLOCKS blocks of CALLS calls of FN."
  (let ((acc 0) (per nil))
    (dotimes (_ blocks)
      (let ((t1 (float-time)))
        (dotimes (_ calls)
          (let ((v (funcall fn)))
            (setq acc (+ acc (if (numberp v) v 1)))))
        (push (* 1e6 (/ (- (float-time) t1) (float calls))) per)))
    (list (so--pct per 50) (so--pct per 99) (apply #'max per) acc)))

(defun so--build (chars)
  (let ((lines (/ chars 40)))
    (dotimes (_ lines)
      (insert (make-string 39 ?a) "\n"))
    lines))

(message "snapshot-opaque: chars=%d blocks=%d calls=%d"
         so--chars so--blocks so--calls)

(with-temp-buffer
  (let* ((lines (so--build so--chars))
         (t0 (float-time))
         (snap (buffer-snapshot))
         (first-ms (* 1000 (- (float-time) t0)))
         (chars (buffer-snapshot-chars snap))
         (bytes (buffer-snapshot-bytes snap))
         (newlines (buffer-snapshot-newlines snap))
         (modiff (buffer-snapshot-modiff snap))
         (source (buffer-snapshot-buffer snap)))
    (so--emit "build" "lines=%d chars=%d bytes=%d newlines=%d first_ms=%.3f"
              lines chars bytes newlines first-ms)
    (so--emit "type" "snapshot_p=%s vectorp=%s"
              (buffer-snapshot-p snap) (vectorp snap))
    (so--emit "aref" "signal=%s aset_signal=%s"
              (condition-case e (progn (aref snap 1) nil)
                (error (car e)))
              (condition-case e (progn (aset snap 1 nil) nil)
                (error (car e))))
    (so--emit "buffer" "eq_source=%s live=%s"
              (eq source (current-buffer))
              (buffer-live-p source))
    (dolist (spec
             (list
              (cons "buffer-snapshot" (lambda () (buffer-snapshot)))
              (cons "buffer-snapshot-p" (lambda () (buffer-snapshot-p snap)))
              (cons "buffer-snapshot-valid-p"
                    (lambda () (buffer-snapshot-valid-p snap)))
              (cons "buffer-snapshot-chars"
                    (lambda () (buffer-snapshot-chars snap)))
              (cons "buffer-snapshot-bytes"
                    (lambda () (buffer-snapshot-bytes snap)))
              (cons "buffer-snapshot-newlines"
                    (lambda () (buffer-snapshot-newlines snap)))
              (cons "buffer-snapshot-modiff"
                    (lambda () (buffer-snapshot-modiff snap)))
              (cons "buffer-snapshot-buffer"
                    (lambda () (buffer-snapshot-buffer snap)))))
      (let* ((name (car spec))
             (r (so--time (cdr spec) so--blocks so--calls)))
        (so--emit name "p50_us=%.4f p99_us=%.4f max_us=%.4f acc=%d"
                  (nth 0 r) (nth 1 r) (nth 2 r) (nth 3 r))))
    (let ((r (so--time (lambda () (length (buffer-snapshot-text snap)))
                       so--text-blocks so--text-calls)))
      (so--emit "buffer-snapshot-text"
                "p50_us=%.1f p99_us=%.1f max_us=%.1f calls=%d"
                (nth 0 r) (nth 1 r) (nth 2 r) so--text-calls))
    (so--emit "modiff" "value=%s" modiff)))

(kill-emacs 0)
