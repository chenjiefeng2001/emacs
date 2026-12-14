;;; egwalk_fiberstep.el --- fiber step cost decomposition -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 147.  Where does a work-bearing
;; fiber step's overhead go (section 142: ~39 us over
;; sequential)?  Four generators stepped identically
;; (10000 steps each, Elisp scheduler): empty yield
;; loop; yield + counter; yield + one snapshot-replace
;; per step (the section 140 work unit); and the same
;; plus branch aset + progress aset (full bench step).
;; Sequential equivalents of the work-only variants give
;; the subtractive baseline.  No correctness risk: texts
;; asserted at the end of the work variants.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)
(defvar egr--steps (string-to-number (or (getenv "CRDT_STEPS") "10000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun fs--run-fiber (label iter)
  (let ((t0 (float-time)) (n 0))
    (condition-case nil
        (while t (iter-next iter) (setq n (1+ n)))
      (iter-end-of-sequence nil))
    (egr--check (format "fs-%s-count" label) egr--steps n)
    (* 1000.0 (- (float-time) t0))))

(let* ((buf (get-buffer-create "fiberstep-main"))
       (snap0 nil)
       (branches (make-vector 1 nil))
       (progress (make-vector 1 0)))
  (with-current-buffer buf
    (erase-buffer)
    (insert (apply #'concat
                   (make-list 200 "static int helper(void) { return old_func_name(0); }\n"))))
  (setq snap0 (buffer-snapshot buf))
  (aset branches 0 (buffer-snapshot-fork snap0))
  ;; A: empty yield loop.
  (let ((ms (fs--run-fiber
             "empty"
             (funcall (iter-lambda ()
                        (let ((i 0))
                          (while (< i egr--steps)
                            (iter-yield i)
                            (setq i (1+ i)))
                          'done))))))
    (princ (format "CRDT|fiberstep-empty|steps=%d|us-per=%.3f|bad=%d\n"
                   egr--steps (/ (* 1000.0 ms) egr--steps) egr--bad)))
  ;; B: yield + counter increments (2 per step).
  (let ((ms (fs--run-fiber
             "counter"
             (funcall (iter-lambda ()
                        (let ((i 0) (x 0))
                          (while (< i egr--steps)
                            (setq x (+ x i))
                            (iter-yield x)
                            (setq i (1+ i)))
                          x))))))
    (princ (format "CRDT|fiberstep-counter|steps=%d|us-per=%.3f|bad=%d\n"
                   egr--steps (/ (* 1000.0 ms) egr--steps) egr--bad)))
  ;; C: yield + one snapshot-replace per step (append at end).
  (let ((ms (fs--run-fiber
             "work"
             (funcall (iter-lambda ()
                        (let ((snap (aref branches 0))
                              (end (buffer-snapshot-chars
                                    (aref branches 0))))
                          (dotimes (i egr--steps)
                            (setq snap (buffer-snapshot-replace
                                        snap end end "x"))
                            (setq end (1+ end))
                            (iter-yield i)
                            (aset branches 0 snap))
                          'done))))))
    (princ (format "CRDT|fiberstep-work|steps=%d|us-per=%.3f|bad=%d\n"
                   egr--steps (/ (* 1000.0 ms) egr--steps) egr--bad)))
  ;; Sequential equivalent of C (same replaces, no yields).
  (let* ((snap (buffer-snapshot-fork snap0))
         (end (buffer-snapshot-chars snap))
         (t0 (float-time)))
    (dotimes (_ egr--steps)
      (setq snap (buffer-snapshot-replace snap end end "x"))
      (setq end (1+ end)))
    (princ (format "CRDT|fiberstep-seqwork|steps=%d|us-per=%.3f|bad=%d\n"
                   egr--steps
                   (/ (* 1000000.0 (- (float-time) t0)) egr--steps) egr--bad))
    (egr--check "fs-seqwork-text" (buffer-snapshot-text (aref branches 0))
                (buffer-snapshot-text snap)))
  ;; D: full bench step = C + progress aset per step.
  (let ((ms (fs--run-fiber
             "full"
             (funcall (iter-lambda ()
                        (let ((snap (aref branches 0))
                              (end (buffer-snapshot-chars
                                    (aref branches 0))))
                          (dotimes (i egr--steps)
                            (setq snap (buffer-snapshot-replace
                                        snap end end "y"))
                            (setq end (1+ end))
                            (aset branches 0 snap)
                            (aset progress 0 (1+ (aref progress 0)))
                            (iter-yield i))
                          'done))))))
    (princ (format "CRDT|fiberstep-full|steps=%d|us-per=%.3f|bad=%d\n"
                   egr--steps (/ (* 1000.0 ms) egr--steps) egr--bad)))
  (egr--check "fs-full-progress" egr--steps (aref progress 0))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
