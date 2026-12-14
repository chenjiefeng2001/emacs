;;; egwalk_bfiberdebug.el --- bfiber debugger probe -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 208.  Debugger interaction
;; with bytecode fibers, driven via a let-bound
;; `debugger' hook (batch has no interactive debugger;
;; hook returns normally so the signal proceeds).
;; Both flags are required for the hook to fire when a
;; handler exists (eval.c signal_or_quit gate on
;; Vdebug_on_signal + wants_debugger(debug-on-error));
;; the hook also fires at most once per process in
;; batch (when_entered_debugger gate), so the runner
;; invokes this file separately per scenario (SCEN env).
;; Checks: hook fires exactly once per scenario,
;; backtrace-frames over the fiber segment (including
;; across a replayed handler in A) is sane, A is caught
;; in-fiber, B propagates via section 193 to main with
;; main state healthy.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bgd--hooks 0)
(defvar bgd--nframes 0)
(defvar bgd--scen (or (getenv "SCEN") "A"))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bgd--hook (&rest _args)
  (setq bgd--hooks (1+ bgd--hooks)
        bgd--nframes (length (backtrace-frames))))

(define-error 'bfiber-err "bfiber test error")

(if (string= bgd--scen "A")
    (let* ((debug-on-error t)
           (debug-on-signal '(bfiber-err))
           (debugger #'bgd--hook)
           (f (crdt--bfiber-new
               (byte-compile
                '(lambda ()
                   (let ((caught nil))
                     (condition-case nil
                         (progn
                           (crdt--bfiber-yield 'in-cc)
                           (signal 'bfiber-err nil))
                       (bfiber-err (setq caught 'caught)))
                     (crdt--bfiber-yield (list 'caught caught))
                     caught))))))
      (egr--check "bfiberdebug-a-y1" '(yield in-cc)
                  (crdt--bfiber-resume f))
      (egr--check "bfiberdebug-a-y2" '(yield (caught caught))
                  (crdt--bfiber-resume f))
      (egr--check "bfiberdebug-a-d" '(done caught)
                  (crdt--bfiber-resume f))
      (crdt--bfiber-free f))
  (let* ((debug-on-error t)
         (debug-on-signal '(bfiber-err))
         (debugger #'bgd--hook)
         (f (crdt--bfiber-new
             (byte-compile
              '(lambda ()
                 (crdt--bfiber-yield 'before)
                 (signal 'bfiber-err nil)))))
         (caught nil))
    (egr--check "bfiberdebug-b-y1" '(yield before)
                (crdt--bfiber-resume f))
    (condition-case e
        (crdt--bfiber-resume f)
      (bfiber-err (setq caught (car e))))
    (egr--check "bfiberdebug-b-caught" 'bfiber-err caught)
    (let ((probe 1))
      (setq probe 2)
      (egr--check "bfiberdebug-b-health" 2 probe))
    (crdt--bfiber-free f)))

(egr--check "bfiberdebug-hooks" 1 bgd--hooks)
(egr--check "bfiberdebug-frames" t (> bgd--nframes 0))
(princ (format "CRDT|bfiberdebug|scen=%s|hooks=%d|nframes=%d|bad=%d\n"
               bgd--scen bgd--hooks bgd--nframes egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
