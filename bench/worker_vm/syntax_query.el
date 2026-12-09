;;; syntax_query.el --- per-call `syntax-ppss' latency.  -*- lexical-binding: t; -*-
;;
;; The v2.0 acceptance target says "100k-line `syntax-ppss' < 1 ms".  A
;; cold whole-buffer parse cannot be 1 ms (it scans every character), so
;; this harness separates the two claims:
;;   cold_full_ms  -- first `syntax-ppss' at point-max (the whole scan)
;;   warm_*_us     -- subsequent calls while walking the buffer; this is
;;                    the per-query latency that a caller actually pays
;;                    once the parse cache is warm.
;; Writes WVM| rows to SQ_LOG.  Batch mode is enough; there is no UI
;; metric here.

(require 'cl-lib)

(defconst sq--build (or (getenv "SQ_BUILD") "worker-vm"))
(defconst sq--log (or (getenv "SQ_LOG") "/tmp/wvm_syntax_query.log"))
(defconst sq--lines (string-to-number (or (getenv "SQ_LINES") "100000")))
(defconst sq--samples (string-to-number (or (getenv "SQ_SAMPLES") "1000")))
(defconst sq--span (string-to-number (or (getenv "SQ_SPAN") "4000")))

(defun sq--emit (metric value)
  (with-temp-buffer
    (insert (format "WVM|%s|syntax-query|%s|%.4f\n" sq--build metric value))
    (append-to-file (point-min) (point-max) sq--log)))

(defun sq--pct (l p)
  (let ((s (sort (copy-sequence l) #'<)))
    (let ((n (length s)))
      (let ((i (max 0 (min (1- n) (1- (ceiling (* (/ p 100.0) n)))))))
        (nth i s)))))

(defun sq--build-lines (n)
  (dotimes (i n)
    (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i))))

(message "syntax-query: start")
(with-temp-buffer
  (emacs-lisp-mode)
  (sq--build-lines sq--lines)
  (let* ((chars (point-max))
         (t0 (float-time))
         (cold-ppss (syntax-ppss (point-max)))
         (cold-ms (* 1000 (- (float-time) t0)))
         (times nil)
         (k 0))
    (while (< k sq--samples)
      (let* ((pos (1+ (mod (* k sq--span) chars)))
             (ti (float-time)))
        (syntax-ppss pos)
        (push (* 1e6 (- (float-time) ti)) times))
      (setq k (1+ k)))
    (let ((avg (/ (cl-reduce #'+ times) (float sq--samples))))
      (sq--emit "lines" (float sq--lines))
      (sq--emit "chars" (float chars))
      (sq--emit "cold_full_ms" cold-ms)
      (sq--emit "warm_n" (float sq--samples))
      (sq--emit "warm_avg_us" avg)
      (sq--emit "warm_p50_us" (sq--pct times 50))
      (sq--emit "warm_p99_us" (sq--pct times 99))
      (sq--emit "warm_max_us" (apply #'max times))
      (sq--emit "warm_over1ms"
                (float (cl-count-if (lambda (x) (> x 1000.0)) times)))))
  (message "syntax-query: done"))
(kill-emacs 0)
