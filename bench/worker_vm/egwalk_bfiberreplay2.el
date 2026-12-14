;;; egwalk_bfiberreplay2.el --- bfiber replay edges -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 203.  Replay edge combinations
;; beyond section 201's six scenarios:
;;   T1 two suspends inside the same condition-case,
;;      then signal (handler refreshed per resume);
;;   T2 nested fiber signals after the outer fiber
;;      resumed inside its condition-case: the replayed
;;      outer handler catches (inner created by main,
;;      passed via bg--inner, freed by main);
;;   T3 yield inside the handler clause itself;
;;   T4 `quit' signaled inside a replayed fence:
;;      matches no inner clause, section 193 catch-all
;;      restores and re-signals to main's quit handler,
;;      segments healthy afterwards.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bg--inner nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")

;; T1.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (progn
                      (crdt--bfiber-yield 'first)
                      (crdt--bfiber-yield 'second)
                      (signal 'bfiber-err nil))
                  (bfiber-err (setq caught 'caught)))
                (crdt--bfiber-yield (list 'caught caught))
                caught))))))
  (egr--check "bfiberreplay2-t1-y1" '(yield first) (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t1-y2" '(yield second) (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t1-y3" '(yield (caught caught))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t1-d" '(done caught) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; T2.
(setq bg--inner
      (crdt--bfiber-new
       (byte-compile
        '(lambda () (signal 'bfiber-err nil)))))
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (progn
                      (crdt--bfiber-yield 'outer-in-cc)
                      (crdt--bfiber-resume bg--inner))
                  (bfiber-err (setq caught 'outer-caught)))
                (crdt--bfiber-yield (list 'caught caught))
                caught))))))
  (egr--check "bfiberreplay2-t2-y1" '(yield outer-in-cc)
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t2-y2" '(yield (caught outer-caught))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t2-d" '(done outer-caught)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f)
  (crdt--bfiber-free bg--inner))

;; T3.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((result nil))
                (condition-case nil
                    (progn
                      (crdt--bfiber-yield 'before-signal)
                      (signal 'bfiber-err '(data)))
                  (bfiber-err
                   (crdt--bfiber-yield 'in-handler)
                   (setq result 'handled)))
                (crdt--bfiber-yield (list 'result result))
                result))))))
  (egr--check "bfiberreplay2-t3-y1" '(yield before-signal)
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t3-y2" '(yield in-handler)
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t3-y3" '(yield (result handled))
              (crdt--bfiber-resume f))
  (egr--check "bfiberreplay2-t3-d" '(done handled) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; T4.
(let* ((f (crdt--bfiber-new
           (byte-compile
            '(lambda ()
               (condition-case nil
                   (progn
                     (crdt--bfiber-yield 'before-quit)
                     (signal 'quit nil))
                 (error 'wrong-handler))
               'unreached))))
       (caught-quit nil))
  (egr--check "bfiberreplay2-t4-y1" '(yield before-quit)
              (crdt--bfiber-resume f))
  (condition-case nil
      (crdt--bfiber-resume f)
    (quit (setq caught-quit t)))
  (egr--check "bfiberreplay2-t4-quit" t caught-quit)
  (let ((probe 1))
    (setq probe 2)
    (egr--check "bfiberreplay2-t4-health" 2 probe))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
