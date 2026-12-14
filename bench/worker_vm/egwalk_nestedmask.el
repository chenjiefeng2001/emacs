;;; egwalk_nestedmask.el --- nested isolated mask transitivity -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 162.  The creation-time mask
;; (section 132) must be transitive: a worker that
;; rewrites its own caps variable (ineffective against
;; its own mask) must not pass the rewritten grants to
;; a nested isolated VM it creates.  vm_create_isolated
;; freezes the INTERSECTION of the creator's variable
;; and mask as the child's mask.  Scenario: main grants
;; publish only; W1 (isolated) is deliver-denied,
;; setqs its caps to nil, spawns W2; W2 must still be
;; deliver-denied by mask, but publish (the granted
;; capability) still works with the expected root.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun nm--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "nestedmask-main"))
       (snap nil))
  (with-current-buffer buf
    (erase-buffer)
    (insert "hello world\n"))
  (setq snap (buffer-snapshot buf))
  (buffer-publish-edits buf '([5 10 "there"]) 'main)
  (setq crdt-vm-capabilities '((publish . t)))
  (let* ((result nil)
         (th1 (make-thread
               (lambda ()
                 (let ((direct (nm--try
                                (lambda () (crdt--deliver snap nil nil 200)))))
                   (setq crdt-vm-capabilities nil)
                   (let* ((res2 nil)
                          (th2 (make-thread
                                (lambda ()
                                  (setq res2
                                        (list
                                         (nm--try (lambda ()
                                                    (crdt--deliver snap nil nil 200)))
                                         (nm--try (lambda ()
                                                    (buffer-publish-edits
                                                     buf '([0 5 "HELLO"]) 'w2
                                                     (buffer-published-snapshot buf)))))))
                                nil nil t)))
                     (thread-join th2)
                     (setq result (cons direct res2)))))
               nil nil t)))
    (thread-join th1)
    (egr--check "nm-w1-direct-denied" 'error (nth 0 result))
    (egr--check "nm-w2-deliver-denied" 'error (nth 1 result))
    (egr--check "nm-w2-publish-allowed" 'ok (nth 2 result))
    (egr--check "nm-root-after-w2" "HELLOthered\n"
                (buffer-snapshot-text (buffer-published-snapshot buf)))
    (egr--check "nm-main-caps-intact" '((publish . t))
                crdt-vm-capabilities))
  (setq crdt-vm-capabilities nil)
  (princ (format "CRDT|nestedmask|bad=%d\n" egr--bad))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
