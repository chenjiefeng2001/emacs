;;; egwalk_bfiberguard.el --- bfiber yield guard matrix -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 197.  Behavior matrix for the
;; section 182 yield guard (handlerlist must equal the
;; segment-entry handlerlist at yield time):
;;   * plain yield: suspends normally;
;;   * yield inside unwind-protect: suspends, cleanup
;;     runs on completion (specpdl-only fence);
;;   * yield inside condition-case: guard signals an
;;     ordinary `error', which that same condition-case
;;     catches in-fiber; the fiber then yields legally
;;     after the fence and completes;
;;   * yield inside catch: guard error is not caught by
;;     catch, propagates via section 193 recovery to
;;     main, fiber is marked done, a further resume
;;     signals "bfiber already done".

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;; Plain.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 1)
              'plain-done)))))
  (egr--check "bfiberguard-plain-y" '(yield 1) (crdt--bfiber-resume f))
  (egr--check "bfiberguard-plain-d" '(done plain-done)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Unwind-protect fence: suspends legally, cleanup runs.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((cleaned nil))
                (unwind-protect
                    (crdt--bfiber-yield 'in-up)
                  (setq cleaned t))
                (crdt--bfiber-yield (list 'cleaned cleaned))
                cleaned))))))
  (egr--check "bfiberguard-up-y1" '(yield in-up) (crdt--bfiber-resume f))
  (egr--check "bfiberguard-up-y2" '(yield (cleaned t))
              (crdt--bfiber-resume f))
  (egr--check "bfiberguard-up-d" '(done t) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Condition-case fence: guard error caught in-fiber.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (crdt--bfiber-yield 'never)
                  (error (setq caught 'guard-caught)))
                (crdt--bfiber-yield (list 'caught caught))
                caught))))))
  (egr--check "bfiberguard-cc-y" '(yield (caught guard-caught))
              (crdt--bfiber-resume f))
  (egr--check "bfiberguard-cc-d" '(done guard-caught)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Catch fence: guard error escapes; fiber done.
(let* ((f (crdt--bfiber-new
           (byte-compile
            '(lambda ()
               (catch 'tag
                 (crdt--bfiber-yield 'never))
               'unreached))))
       (caught nil)
       (caught2 nil))
  (condition-case nil
      (crdt--bfiber-resume f)
    (error (setq caught t)))
  (egr--check "bfiberguard-catch-caught" t caught)
  (condition-case nil
      (crdt--bfiber-resume f)
    (error (setq caught2 t)))
  (egr--check "bfiberguard-catch-done" t caught2)
  (garbage-collect)
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
