;;; egwalk_bfiberccall.el --- yield inside C callbacks -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 270.  Yielding from a lambda
;; invoked by C code (mapcar) used to be silently
;; swallowed: the inner exec suspended, mapcar took
;; nil as the element result and ran to completion
;; in one resume.  exec_nesting (counted in
;; exec_byte_code) now lets yield refuse at depth != 1
;; with "bfiber yield inside C callback unsupported";
;; the error propagates through mapcar to the fiber
;; handler path (section 193: fiber done, main
;; catches).  Controls: direct body yield and nested
;; bc-call yield (same exec invocation) still work.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")

(defvar bcc--fn
  (byte-compile
   '(lambda (x)
      (crdt--bfiber-yield (* x 10))
      (+ x 1))))

(defun bcc--try (thunk)
  (condition-case e
      (progn (funcall thunk) 'no-error)
    (error (if (string-match-p "C callback"
                               (error-message-string e))
               'refused-ccallback
             'other-error))))

;; C callback (mapcar) yield refused.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (mapcar bcc--fn '(1 2 3)))))))
  (egr--check "bfiberccall-mapcar" 'refused-ccallback
              (bcc--try (lambda () (crdt--bfiber-resume f))))
  (egr--check "bfiberccall-mapcar-done" 'other-error
              (bcc--try (lambda () (crdt--bfiber-resume f))))
  (crdt--bfiber-free f))

;; Nested bc call yield still works (same exec invocation).
(defvar bcc--helper
  (byte-compile
   '(lambda (x)
      (crdt--bfiber-yield (* x 10))
      (+ x 1))))
(fset 'bcc--helper bcc--helper)
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (bcc--helper 41)))
                (crdt--bfiber-yield (list 'got r))
                r))))))
  (egr--check "bfiberccall-nested-y1" '(yield 410)
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-nested-y2" '(yield (got 42))
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-nested-d" '(done 42)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Funcall form from bc body: still same exec invocation.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (funcall bcc--helper 41)))
                (crdt--bfiber-yield (list 'got r))
                r))))))
  (egr--check "bfiberccall-funcall-y1" '(yield 410)
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-funcall-y2" '(yield (got 42))
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-funcall-d" '(done 42)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Sort comparator: C-invoked nested exec, refused.
;; Apply: Fapply's funcall path stays in the fiber's
;; exec invocation (depth 1), so yield stays legal
;; (section 274).
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (sort '(3 1 2)
                    (lambda (a b)
                      (crdt--bfiber-yield a)
                      (< a b))))))))
  (egr--check "bfiberccall-sort" 'refused-ccallback
              (bcc--try (lambda () (crdt--bfiber-resume f))))
  (crdt--bfiber-free f))

(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (apply bcc--helper '(41))))
                (crdt--bfiber-yield (list 'got r))
                r))))))
  (egr--check "bfiberccall-apply-y1" '(yield 410)
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-apply-y2" '(yield (got 42))
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-apply-d" '(done 42)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Quit signaled from inside a mapcar callback (nested
;; exec depth 2): the section 193 handler resets
;; exec_nesting and re-signals to main's quit handler;
;; the fiber is done and main stays healthy (§276).
(defvar bcc--quit-fn
  (byte-compile
   '(lambda (x)
      (when (= x 2) (signal 'quit nil))
      x)))
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (mapcar bcc--quit-fn '(1 2 3)))))))
  (egr--check "bfiberccall-quit" 'caught-quit
              (condition-case nil
                  (progn (crdt--bfiber-resume f) 'no-error)
                (quit 'caught-quit)
                (error 'other-error)))
  (egr--check "bfiberccall-quit-done" 'other-error
              (bcc--try (lambda () (crdt--bfiber-resume f))))
  (crdt--bfiber-free f))

;; Error caught inside the callback itself (depth 2):
;; nesting unwinds cleanly, mapcar completes, and the
;; body's own yield afterwards is legal again (§278).
(defvar bcc--err-fn
  (byte-compile
   '(lambda (x)
      (condition-case nil
          (progn (signal 'bfiber-err nil) x)
        (bfiber-err (+ x 100))))))
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (mapcar bcc--err-fn '(1 2 3))))
                (crdt--bfiber-yield (list 'mapped r))
                r))))))
  (egr--check "bfiberccall-errcaught-y1" '(yield (mapped (101 102 103)))
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-errcaught-d" '(done (101 102 103))
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

;; Yield refusal caught inside the callback: fallback
;; values flow to mapcar, body yield afterwards legal.
(defvar bcc--yield-fn
  (byte-compile
   '(lambda (x)
      (condition-case nil
          (progn (crdt--bfiber-yield (* x 10)) x)
        (error (+ x 1000))))))
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((r (mapcar bcc--yield-fn '(1 2 3))))
                (crdt--bfiber-yield (list 'mapped r))
                r))))))
  (egr--check "bfiberccall-yieldcaught-y1" '(yield (mapped (1001 1002 1003)))
              (crdt--bfiber-resume f))
  (egr--check "bfiberccall-yieldcaught-d" '(done (1001 1002 1003))
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
