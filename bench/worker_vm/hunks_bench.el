;;; hunks_bench.el --- single-span vs bounded multi-hunk diff costs. -*- lexical-binding: t; -*-
;;
;; Run under the worker build:
;;   ./src/emacs -Q --batch -l bench/worker_vm/hunks_bench.el
;;
;; Prints materialized characters and wall time for the same pair of
;; snapshots at LIMIT 1, 4 and 16.  Deterministic.

(require 'cl-lib)

(defun hb--hunks (old new limit)
  (let* ((t0 (float-time))
         (hunks (buffer-snapshot-diff-hunks old new limit))
         (us (/ (- (float-time) t0) 1e-6)))
    (list :limit limit
          :hunks (length hunks)
          :chars (cl-loop for h in hunks sum (length (aref h 2)))
          :us us)))

(defun hb--report (tag results)
  (dolist (r results)
    (princ (format "HUNKS|%s|limit=%d|hunks=%d|repl_chars=%d|us=%.1f\n"
                   tag (plist-get r :limit) (plist-get r :hunks)
                   (plist-get r :chars) (plist-get r :us)))))

;; 1. Three distant edits among shared leaves: the case the bounded
;;    API exists for.  Old text is 10 M characters, eight leaves per
;;    32 Ki; edits sit at three far-apart leaf boundaries.
(dolist (size (list (* 4096 256) (* 4096 2560)))
  (with-temp-buffer
    (insert (make-string size ?a))
    (let* ((s0 (buffer-snapshot))
           (third (/ size 3))
           (a (* 4096 (/ third 4096)))
           (b (* 4096 (/ (* 2 third) 4096)))
           (spots (list a b (- size 8192)))
           (delta 0))
      (dolist (spot spots)
        (goto-char (1+ (+ spot delta)))
        (insert "XYZ")
        (setq delta (+ delta 3)))
      (garbage-collect)
      (let ((s1 (buffer-snapshot)))
        (hb--report (format "three-%d" size)
                    (list (hb--hunks s0 s1 1)
                          (hb--hunks s0 s1 4)
                          (hb--hunks s0 s1 16)))))))

;; 2. Many scattered edits: coalescing may merge them, so this reports
;;    what the rope actually yields rather than an assumed hunk count.
(dolist (size '(100000 1000000))
  (with-temp-buffer
    (insert (make-string size ?a))
    (let* ((s0 (buffer-snapshot))
           (n 1000)
           (delta 0))
      (dotimes (i n)
        (let ((spot (% (* i 977) size)))
          (goto-char (1+ (+ spot delta)))
          (insert "x")
          (setq delta (1+ delta))))
      (garbage-collect)
      (let ((s1 (buffer-snapshot)))
        (hb--report (format "scattered-%d" size)
                    (list (hb--hunks s0 s1 1)
                          (hb--hunks s0 s1 4)
                          (hb--hunks s0 s1 16)))))))
(princ "HUNKS BENCH done\n")
