;;; egwalk_bfiber.el --- bytecode fiber prototype -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 180.  Prototype bytecode fibers:
;; private bc arenas, yield honored in the dispatch loop
;; (NEXT macro / loop head), resume by re-entry with
;; saved top/pc.  Checks: two fibers interleave with
;; exact yield sequences, surfaces survive garbage-
;; collect between every resume (arena rooting), finals
;; correct, and an empty-yield step-cost measurement
;; for comparison with section 147's CPS numbers.
;; Limitations (by design, section 179): MPS only;
;; no handler/specpdl segment swap yet -- do not yield
;; inside condition-case/catch bodies (section 182).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--steps (string-to-number (or (getenv "CRDT_STEPS") "10000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let ((f1 (crdt--bfiber-new
           (byte-compile
            (lambda ()
              (let ((acc 0))
                (dotimes (i 5)
                  (setq acc (+ acc i))
                  (crdt--bfiber-yield acc))
                acc)))))
      (f2 (crdt--bfiber-new
           (byte-compile
            (lambda ()
              (dotimes (i 3) (crdt--bfiber-yield (* i 10)))
              'f2done)))))
  (let ((seq1 nil) (seq2 nil) (final1 nil) (final2 nil))
    (dotimes (round 6)
      (let ((r (crdt--bfiber-resume f1)))
        (if (eq (car r) 'yield)
            (push (cadr r) seq1)
          (setq final1 (cadr r))))
      (garbage-collect)
      (when (< round 4)
        (let ((r (crdt--bfiber-resume f2)))
          (if (eq (car r) 'yield)
              (push (cadr r) seq2)
            (setq final2 (cadr r))))
        (garbage-collect)))
      (egr--check "bfiber-f1-yields" '(0 1 3 6 10) (nreverse seq1))
      (egr--check "bfiber-f2-yields" '(0 10 20) (nreverse seq2))
      (egr--check "bfiber-f1-final" 10 final1)
      (egr--check "bfiber-f2-final" 'f2done final2)
      (crdt--bfiber-free f1)
      (crdt--bfiber-free f2)))

;; Segment swap (section 182): yield inside
;; unwind-protect (specpdl only) across suspend;
;; condition-case entered after resume catches in-fiber.
(define-error 'bfiber-err "bfiber test error")
(let* ((f3 (crdt--bfiber-new
            (byte-compile
             (lambda ()
               (let ((cleaned nil)
                     (caught nil))
                 (unwind-protect
                     (progn
                       (crdt--bfiber-yield 'first)
                       (condition-case nil
                           (signal 'bfiber-err nil)
                         (bfiber-err (setq caught 'caught-in-fiber))))
                   (setq cleaned t))
                 (crdt--bfiber-yield (list 'mid cleaned caught))
                 cleaned)))))
       (r1 (crdt--bfiber-resume f3)))
  (egr--check "bfiber-seg-yield1" '(yield first) r1)
  (let ((r2 (crdt--bfiber-resume f3)))
    (egr--check "bfiber-seg-cleanup-ran" '(yield (mid t caught-in-fiber)) r2))
  (let ((r3 (crdt--bfiber-resume f3)))
    (egr--check "bfiber-seg-done" '(done t) r3))
  (garbage-collect)
  (crdt--bfiber-free f3))
;; Step cost: empty-ish yields through a byte-compiled body.
(let* ((f (crdt--bfiber-new
           (byte-compile
            (lambda ()
              (let ((x 0))
                (dotimes (_ egr--steps)
                  (setq x (1+ x))
                  (crdt--bfiber-yield x))
                x)))))
       (t0 (float-time))
       (last nil)
       (done-flag nil))
  (while (not done-flag)
    (let ((r (crdt--bfiber-resume f)))
      (if (eq (car r) 'yield)
          (setq last (cadr r))
        (setq done-flag t
              last (cadr r)))))
  (egr--check "bfiber-step-final" egr--steps last)
  (princ (format "CRDT|bfiber-step|steps=%d|us-per=%.3f|bad=%d\n"
                 egr--steps
                 (* 1000000.0 (/ (- (float-time) t0) egr--steps))
                 egr--bad))
  (crdt--bfiber-free f))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
