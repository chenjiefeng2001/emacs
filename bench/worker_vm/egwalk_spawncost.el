;;; egwalk_spawncost.el --- isolation spawn costs -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 150.  Startup cost of the three
;; isolation units on the roadmap: a plain thread
;; (shared VM), an isolated-VM thread (private globals
;; copy + capability copies, sections 106/132), and a
;; subprocess (fresh Emacs, the sections 113-117
;; boundary).  Each spawn runs a trivial body and joins
;; / waits.  Threads: 200 iterations.  Subprocess: 20
;; (each is a full Emacs startup).  Reports median and
;; max per spawn; checks every spawn completed.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--iters (string-to-number (or (getenv "CRDT_ITERS") "200")))
(defvar egr--procs (string-to-number (or (getenv "CRDT_PROCS") "20")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun sp--stats (vals label iters)
  (let* ((sorted (sort (copy-sequence vals) #'<))
         (n (length vals)))
    (princ (format "CRDT|spawn-%s|iters=%d|min-us=%.1f|p50-us=%.1f|p95-us=%.1f|max-us=%.1f|bad=%d\n"
                   label iters
                   (nth 0 sorted) (nth (/ n 2) sorted)
                   (nth (min (1- n) (floor (* 0.95 n))) sorted)
                   (nth (1- n) sorted) egr--bad))))

(let ((ok t))
  ;; Plain threads.
  (let ((times nil))
    (dotimes (_ egr--iters)
      (let ((t0 (float-time)))
        (thread-join (make-thread (lambda () 42)))
        (push (* 1e6 (- (float-time) t0)) times)))
    (sp--stats times "thread" egr--iters))
  ;; Isolated-VM threads.
  (let ((times nil))
    (dotimes (_ egr--iters)
      (let ((t0 (float-time)))
        (thread-join (make-thread (lambda () 42) nil nil t))
        (push (* 1e6 (- (float-time) t0)) times)))
    (sp--stats times "isolated" egr--iters))
  ;; Subprocesses: trivial batch Emacs that exits.
  (let ((times nil)
        (emacs (expand-file-name invocation-name invocation-directory)))
    (dotimes (_ egr--procs)
      (let* ((t0 (float-time))
             (proc (make-process
                    :name "spawncost" :noquery t
                    :buffer (generate-new-buffer " spawncost")
                    :command (list emacs "-Q" "--batch" "--eval" "nil"))))
        (while (process-live-p proc)
          (accept-process-output proc 0.05))
        (push (* 1e6 (- (float-time) t0)) times)
        (unless (eq (process-status proc) 'exit)
          (setq ok nil))))
    (sp--stats times "subprocess" egr--procs))
  (egr--check "spawn-subprocess-exited" t ok)
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
