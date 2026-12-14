;;; egwalk_bfiberinterp.el --- interpreted callee yield boundary -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 224.  Yield inside an
;; *interpreted* (non-byte-compiled) helper called from
;; a compiled fiber body: the yield flag is honored
;; only at bytecode NEXT points, so the interpreted
;; frame runs to completion first -- its post-yield
;; computation happens before the suspend takes
;; effect at the bc caller's next opcode, and the
;; helper's yield *value* (41) is what resume 1
;; delivers.  The body's own yield then executes on
;; resume 2 (delivering (got 42) -- helper return
;; value intact), resume 3 completes.  Side-effect log
;; after resume 1 already shows both helper markers.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bif--log nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bif--helper (x)
  ;; Deliberately interpreted: defined straight, not compiled.
  (push 'entered bif--log)
  (crdt--bfiber-yield x)
  (push 'after-yield bif--log)
  (+ x 1))

(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (bif--helper 41)))
                (crdt--bfiber-yield (list 'got r))
                r))))))
  (egr--check "bfiberinterp-y1" '(yield 41) (crdt--bfiber-resume f))
  (egr--check "bfiberinterp-log" '(entered after-yield)
              (nreverse bif--log))
  (egr--check "bfiberinterp-y2" '(yield (got 42)) (crdt--bfiber-resume f))
  (egr--check "bfiberinterp-done" '(done 42) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
