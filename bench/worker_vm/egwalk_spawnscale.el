;;; egwalk_spawnscale.el --- spawn cost vs registry size -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 168.  Section 160 replaced the
;; obarray walk with a loaded-cache registry: spawn cost
;; now scales with registered symbols, not all symbols.
;; Measure isolated spawn p50 fresh, then after forcing
;; loads of 500 and 2000 distinct buffer-local variables
;; (make-variable-buffer-local + setq-local each), then
;; spawn again.  Registry size itself is not exposed;
;; the spawn-cost delta bounds it.  Spawns must all
;; complete and thread suite semantics are covered
;; elsewhere (this bench only times creation).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--iters (string-to-number (or (getenv "CRDT_ITERS") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun ss--spawn-loop (label)
  (let ((times nil) (ok t))
    (dotimes (_ egr--iters)
      (let ((t0 (float-time)))
        (let ((th (make-thread (lambda () 42) nil nil t)))
          (thread-join th)
          (push (* 1e6 (- (float-time) t0)) times))))
    (let* ((sorted (sort times #'<))
           (n (length sorted)))
      (princ (format "CRDT|spawnscale-%s|iters=%d|min-us=%.1f|p50-us=%.1f|p95-us=%.1f|max-us=%.1f|bad=%d\n"
                     label egr--iters
                     (nth 0 sorted) (nth (/ n 2) sorted)
                     (nth (min (1- n) (floor (* 0.95 n))) sorted)
                     (nth (1- n) sorted) egr--bad)))))

(defun ss--load-locals (prefix count)
  (dotimes (i count)
    (let ((sym (intern (format "bench-local-%s-%d" prefix i))))
      (make-variable-buffer-local sym)
      (with-temp-buffer
        (set sym i)))))

(ss--spawn-loop "fresh")
(ss--load-locals "a" 500)
(ss--spawn-loop "loaded500")
(ss--load-locals "b" 1500)
(ss--spawn-loop "loaded2000")
(princ (format "CRDT|done|bad=%d\n" egr--bad))
