;;; egwalk_bfibernewval.el --- bfiber-new input validation -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 226.  `crdt--bfiber-new' must
;; reject non-byte-code functions at creation instead
;; of storing them for resume to misread as closure
;; slots (interpreted lambda previously created a
;; fiber whose resume died with garbage "Bytecode
;; stack overflow").  Checks: interpreted lambda,
;; subr, symbol, string and nil inputs all signal an
;; error mentioning byte-code; a compiled closure
;; still works end to end.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bnv--try-new (fun)
  (condition-case e
      (progn (crdt--bfiber-new fun) 'created)
    (error (if (string-match-p "byte-code" (error-message-string e))
               'rejected-bytecode
             'rejected-other))))

(egr--check "bfibernewval-interpreted" 'rejected-bytecode
            (bnv--try-new '(lambda () 1)))
(egr--check "bfibernewval-subr" 'rejected-bytecode
            (bnv--try-new #'car))
(egr--check "bfibernewval-symbol" 'rejected-bytecode
            (bnv--try-new 'car))
(egr--check "bfibernewval-string" 'rejected-bytecode
            (bnv--try-new "lambda"))
(egr--check "bfibernewval-nil" 'rejected-bytecode
            (bnv--try-new nil))

(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 9)
              'ok)))))
  (egr--check "bfibernewval-valid-y" '(yield 9) (crdt--bfiber-resume f))
  (egr--check "bfibernewval-valid-d" '(done ok) (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
