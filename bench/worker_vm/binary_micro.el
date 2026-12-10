;; -*- lexical-binding: t; -*-
;; Microbenchmark for the binary parser-side carrier (WORKER_VM.md
;; section 20).  It builds the heavy consumer text, captures the raw
;; table once, and times only `buffer-snapshot--encode-syntax-table' and
;; `buffer-snapshot--decode-syntax-table', plus the printed wire from
;; section 19 for comparison.  It deliberately does not start a worker or
;; a UI timer, so these are codec costs, not the end-to-end harness.
;;
;;   BM_LINES=20000,100000 BM_REPS=3 \
;;     emacs -Q --batch -l bench/worker_vm/binary_micro.el
;;
;; Output is one BUILD line per size and one BINARY/PRINTED line per
;; round.  It checks that each decoded table equals the direct capture.
(require 'syntax)

(defun bm-build (n)
  (dotimes (i n)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun bm-run (n reps)
  (with-temp-buffer
    (emacs-lisp-mode)
    (bm-build n)
    (car (syntax-ppss (point-max)))
    (let* ((snap (buffer-snapshot))
           (raw (buffer-snapshot-syntax-properties snap t))
           (table (plist-get raw :table))
           (nseg (/ (length table) 3)))
      (princ (format "BUILD lines=%d segs=%d chars=%d\n"
                     n nseg (point-max)))
      (dotimes (_ reps)
        (let* ((t0 (float-time))
               (wire (buffer-snapshot--encode-syntax-table table))
               (enc (* 1000 (- (float-time) t0)))
               (t1 (float-time))
               (dec (buffer-snapshot--decode-syntax-table wire))
               (dms (* 1000 (- (float-time) t1))))
          (princ (format "BINARY bytes=%d encode_ms=%.2f decode_ms=%.2f equal=%s\n"
                         (string-bytes wire) enc dms (equal dec table))))
        (let* ((t0 (float-time))
               (wire (buffer-snapshot--encode-syntax-wire table))
               (enc (* 1000 (- (float-time) t0)))
               (t1 (float-time))
               (dec (buffer-snapshot--decode-syntax-wire wire))
               (dms (* 1000 (- (float-time) t1))))
          (princ (format "PRINTED chars=%d encode_ms=%.2f decode_ms=%.2f equal=%s\n"
                         (length wire) enc dms (equal dec table))))))))

(defun bm-lines ()
  (mapcar #'string-to-number
          (split-string (or (getenv "BM_LINES") "20000,100000") "," t)))

(let ((reps (string-to-number (or (getenv "BM_REPS") "3"))))
  (dolist (n (bm-lines))
    (bm-run n reps)))

;; binary_micro.el ends here
