;;; egwalk_bfiberreplay.el --- bfiber handler replay -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 201.  Yielding inside
;; condition-case/catch now suspends legally: saved
;; handler chains are spliced above the live catch-all
;; on resume and their jmp buffers refreshed by a
;; loop-head setjmp in the new exec frame (landing
;; emulates the pushhandler landing).  Scenarios:
;;   S1 signal after resume caught in-fiber;
;;   S2 yield in condition-case, no signal: handler
;;      not run, body resumes after the yield;
;;   S3 yield in catch, throw after resume lands;
;;   S4 nested condition-cases: inner catches first,
;;      outer catches a later signal;
;;   S5 unmatched signal after resume: section 193
;;      catch-all below wins, main catches, fiber done;
;;   S6 unwind-protect inside condition-case: cleanup
;;      runs when the replayed handler lands.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")
(define-error 'bfiber-err2 "bfiber second error")

;; S1.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (progn
                      (crdt--bfiber-yield 'suspended-in-cc)
                      (signal 'bfiber-err nil))
                  (bfiber-err (setq caught 'caught-in-fiber)))
                (crdt--bfiber-yield (list 'caught caught))
                caught))))))
  (egr--check "bfiberreplay-s1-y1" '(yield suspended-in-cc)
              (crdt--bfiber-resume f))
  (garbage-collect)
  (egr--check "bfiberreplay-s1-y2" '(yield (caught caught-in-fiber))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s1-d" '(done caught-in-fiber)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; S2.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (crdt--bfiber-yield 'in-cc)
                  (error (setq caught 'bad)))
                (crdt--bfiber-yield (list 'caught caught))
                caught))))))
  (egr--check "bfiberreplay-s2-y1" '(yield in-cc) (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s2-y2" '(yield (caught nil))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s2-d" '(done nil) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; S3.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((v (catch 'tag
                         (progn
                           (crdt--bfiber-yield 'in-catch)
                           (throw 'tag 'thrown-val)))))
                (crdt--bfiber-yield (list 'v v))
                v))))))
  (egr--check "bfiberreplay-s3-y1" '(yield in-catch)
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s3-y2" '(yield (v thrown-val))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s3-d" '(done thrown-val)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; S4.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((inner-caught nil) (outer-caught nil))
                (condition-case nil
                    (progn
                      (condition-case nil
                          (progn
                            (crdt--bfiber-yield 'level1)
                            (signal 'bfiber-err nil))
                        (bfiber-err (setq inner-caught t)))
                      (crdt--bfiber-yield (list 'inner inner-caught))
                      (signal 'bfiber-err2 nil))
                  (bfiber-err2 (setq outer-caught t)))
                (crdt--bfiber-yield (list 'outer outer-caught))
                (list inner-caught outer-caught)))))))
  (egr--check "bfiberreplay-s4-y1" '(yield level1) (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s4-y2" '(yield (inner t))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s4-y3" '(yield (outer t))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s4-d" '(done (t t)) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; S5.
(let* ((f (crdt--bfiber-new
           (byte-compile
            '(lambda ()
               (condition-case nil
                   (progn
                     (crdt--bfiber-yield 'in-cc2)
                     (signal 'bfiber-err2 nil))
                 (bfiber-err 'wrong))
               'unreached))))
       (caught nil)
       (caught2 nil))
  (egr--check "bfiberreplay-s5-y1" '(yield in-cc2) (crdt--bfiber-resume f))
  (condition-case e
      (crdt--bfiber-resume f)
    (error (setq caught (car e))))
  (egr--check "bfiberreplay-s5-caught" 'bfiber-err2 caught)
  (condition-case nil
      (crdt--bfiber-resume f)
    (error (setq caught2 t)))
  (egr--check "bfiberreplay-s5-done" t caught2)
  (crdt--bfiber-free f))

;; S6.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((cleaned nil) (caught nil))
                (condition-case nil
                    (unwind-protect
                        (progn
                          (crdt--bfiber-yield 'in-up-cc)
                          (signal 'bfiber-err nil))
                      (setq cleaned t))
                  (bfiber-err (setq caught t)))
                (crdt--bfiber-yield (list cleaned caught))
                (list cleaned caught)))))))
  (egr--check "bfiberreplay-s6-y1" '(yield in-up-cc)
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s6-y2" '(yield (t t)) (crdt--bfiber-resume f))
  (egr--check "bfiberreplay-s6-d" '(done (t t)) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
