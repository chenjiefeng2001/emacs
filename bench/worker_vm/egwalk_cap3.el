;;; egwalk_cap3.el --- capability gates on all CRDT entry points  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 96.  Gate matrix over the remaining
;; `crdt--*' entry points (section 94/95 covered publish-
;; edits, pdeliver, snapshot-replace, raw setter):
;;   publish-gated: walk-merge-sorted, publish-runs,
;;                  repair-insert, publish-batch
;;   deliver-gated: deliver, egwalk-replay, egwalk-replay-items
;; Gates sit in the DEFUN wrappers only; internal calls
;; (deliver -> publish-batch impl) are not re-gated.
;; Nil caps (default) leaves every entry point open.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cap3--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((ebuf (get-buffer-create "cap3-empty"))
       (esnap nil)
       (item (vector '("base" . 0) "x"))
       (items-vec (vector item))
       (op-item (vector '("A" . 0) "x" "START" "END" 0 "A" 0 nil)))
  (with-current-buffer ebuf (erase-buffer))
  (setq esnap (buffer-snapshot ebuf))
  (cl-labels ((run-all (label)
                (mapcar
                 (lambda (spec)
                   (cons (car spec)
                         (cap3--try (cdr spec))))
                 (list
                  (cons 'walk-merge
                        (lambda () (crdt--walk-merge-sorted nil nil)))
                  (cons 'publish-runs
                        (lambda ()
                          (crdt--publish-runs items-vec items-vec)))
                  (cons 'repair
                        (lambda () (crdt--repair-insert nil op-item)))
                  (cons 'publish-batch
                        (lambda ()
                          (crdt--publish-batch esnap [] nil nil)))
                  (cons 'deliver
                        (lambda () (crdt--deliver esnap nil nil 200)))
                  (cons 'replay
                        (lambda () (crdt--egwalk-replay nil nil nil)))
                  (cons 'replay-items
                        (lambda ()
                          (crdt--egwalk-replay-items nil nil nil)))))))
    (let ((expect (lambda (name got want)
                    (egr--check name want (cdr (assq got name))))))
      (ignore expect)
      ;; nil caps: everything allowed.
      (setq crdt-vm-capabilities nil)
      (dolist (r (run-all "nil"))
        (egr--check (format "cap3-nil-%s" (car r)) 'ok (cdr r)))
      ;; publish-only whitelist.
      (setq crdt-vm-capabilities '((publish . t)))
      (let ((m (run-all "publish")))
        (dolist (k '(walk-merge publish-runs repair publish-batch))
          (egr--check (format "cap3-pub-%s" k) 'ok (cdr (assq k m))))
        (dolist (k '(deliver replay replay-items))
          (egr--check (format "cap3-pub-denied-%s" k) 'error
                      (cdr (assq k m)))))
      ;; deliver-only whitelist.
      (setq crdt-vm-capabilities '((deliver . t)))
      (let ((m (run-all "deliver")))
        (dolist (k '(walk-merge publish-runs repair publish-batch))
          (egr--check (format "cap3-del-denied-%s" k) 'error
                      (cdr (assq k m))))
        (dolist (k '(deliver replay replay-items))
          (egr--check (format "cap3-del-%s" k) 'ok (cdr (assq k m))))))
    (setq crdt-vm-capabilities nil)
    (princ (format "CRDT|cap3|bad=%d\n" egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
