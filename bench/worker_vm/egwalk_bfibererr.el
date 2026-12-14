;;; egwalk_bfibererr.el --- uncaught bfiber error recovery -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 193.  An uncaught error inside a
;; bytecode fiber must restore the resumer's segments
;; (bc arena, specpdl, handlerlist, current fiber)
;; before propagating (section 182 left these swapped),
;; and leave the fiber marked done.  Checks:
;;   * main catches `bfiber-err' with its data intact
;;     after one yield;
;;   * post-error health in main: GC, let bindings, a
;;     fresh fiber runs to completion, the C scheduler
;;     works, errored fiber frees cleanly;
;;   * nested: inner fiber errors, outer fiber's own
;;     condition-case catches it in-segment, outer then
;;     yields and returns normally.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")

;; 1. Uncaught error after one yield, caught in main.
(let* ((f1 (crdt--bfiber-new
            (byte-compile
             '(lambda ()
                (crdt--bfiber-yield 'first)
                (signal 'bfiber-err '(payload))))))
       (caught nil)
       (data nil))
  (egr--check "bfibererr-yield1" '(yield first) (crdt--bfiber-resume f1))
  (condition-case errdata
      (crdt--bfiber-resume f1)
    (bfiber-err (setq caught t data errdata)))
  (egr--check "bfibererr-caught" t caught)
  (egr--check "bfibererr-data" '(bfiber-err payload) data)
  ;; 2. Post-error health: specpdl/handler state usable.
  (garbage-collect)
  (let ((probe 1))
    (setq probe 2)
    (egr--check "bfibererr-let" 2 probe))
  (let ((f2 (crdt--bfiber-new
             (byte-compile
              '(lambda ()
                 (dotimes (i 3) (crdt--bfiber-yield (* i 10)))
                 'f2done)))))
    (egr--check "bfibererr-post-y1" '(yield 0) (crdt--bfiber-resume f2))
    (egr--check "bfibererr-post-y2" '(yield 10) (crdt--bfiber-resume f2))
    (egr--check "bfibererr-post-y3" '(yield 20) (crdt--bfiber-resume f2))
    (egr--check "bfibererr-post-done" '(done f2done)
                (crdt--bfiber-resume f2))
    (crdt--bfiber-free f2))
  (let* ((body (byte-compile
                '(lambda ()
                   (dotimes (i 3) (crdt--bfiber-yield i))
                   'sched-done)))
         (idx (vector (crdt--bfiber-new body) (crdt--bfiber-new body)))
         (results (crdt--bfiber-schedule idx 2)))
    (egr--check "bfibererr-post-sched" '(sched-done sched-done)
                (append results nil))
    (crdt--bfiber-free (aref idx 0))
    (crdt--bfiber-free (aref idx 1)))
  (crdt--bfiber-free f1))

;; 3. Nested: inner errors, outer catches in-segment.
(let* ((outer-body
        (byte-compile
         '(lambda ()
            (let* ((inner (crdt--bfiber-new
                           (byte-compile
                            '(lambda ()
                               (crdt--bfiber-yield 'inner-first)
                               (signal 'bfiber-err '(boom))))))
                   (caught nil))
              (crdt--bfiber-yield (list 'saw (crdt--bfiber-resume inner)))
              (condition-case nil
                  (crdt--bfiber-resume inner)
                (bfiber-err (setq caught t)))
              (crdt--bfiber-free inner)
              (crdt--bfiber-yield (list 'caught caught))
              'outer-done))))
       (outer (crdt--bfiber-new outer-body)))
  (egr--check "bfibererr-nested-y1"
              '(yield (saw (yield inner-first)))
              (crdt--bfiber-resume outer))
  (egr--check "bfibererr-nested-y2" '(yield (caught t))
              (crdt--bfiber-resume outer))
  (egr--check "bfibererr-nested-done" '(done outer-done)
              (crdt--bfiber-resume outer))
  (crdt--bfiber-free outer))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
