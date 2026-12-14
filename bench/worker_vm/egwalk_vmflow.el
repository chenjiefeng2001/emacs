;;; egwalk_vmflow.el --- cross-VM publish flow end to end  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 105.  The sections 89-97 stack
;; composed across VMs: main publishes a first root, then
;; restricts itself (capabilities ((deliver . t))); an
;; isolated worker thread VM inherits the restricted
;; alist, resets its own slot to nil, and performs two
;; chained expected-root publishes; main remains denied,
;; and reads the worker's final text back through the
;; section 91 published-root snapshot path.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun vmf--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun vmf--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "vmflow-main"))
       (texts nil))
  (dotimes (i egr--lines)
    (push (if (zerop (mod i 10))
              (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
            (format "/* filler line %d */\n" i))
          texts))
  (setq texts (nreverse texts))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx texts) (insert tx))
    (setq buffer-undo-list nil))
  (let* ((live-text (apply #'concat texts))
         (text1 (replace-regexp-in-string
                 "old_func_name" "mid_func_name" live-text))
         (text2 (replace-regexp-in-string
                 "mid_func_name" "final_func_name" text1))
         (text3 (replace-regexp-in-string
                 "final_func_name" "done_func_name" text2)))
    ;; Main (unrestricted) publishes the first root.
    (buffer-publish-edits buf (vmf--rename-hunks live-text
                                                 "old_func_name"
                                                 "mid_func_name")
                          'main)
    (let ((r1 (buffer-published-snapshot buf)))
      (egr--check "vmflow-main-publish1" text1
                  (buffer-snapshot-text r1))
      ;; Main restricts itself: publish capability revoked.
      (setq crdt-vm-capabilities '((deliver . t)))
      (egr--check "vmflow-main-denied" 'error
                  (vmf--try (lambda ()
                              (buffer-publish-edits
                               buf (vmf--rename-hunks text1
                                                      "mid_func_name"
                                                      "final_func_name")
                               'main r1))))
      ;; Isolated worker VM: inherits restricted alist, resets
      ;; its own slot, but the section 132 creation mask still
      ;; denies its publishes (root and owner unchanged).
      (let* ((result nil)
             (th (make-thread
                  (lambda ()
                    (setq crdt-vm-capabilities nil)
                    (setq result (vmf--try (lambda ()
                    (buffer-publish-edits
                     buf (vmf--rename-hunks text1 "mid_func_name"
                                            "final_func_name")
                     'worker-a (buffer-published-snapshot buf))
                    (buffer-publish-edits
                     buf (vmf--rename-hunks text2 "final_func_name"
                                            "done_func_name")
                     'worker-a (buffer-published-snapshot buf))
                    (buffer-snapshot-text (buffer-published-snapshot buf))))))
                  nil nil t)))
        (thread-join th)
        (egr--check "vmflow-worker-mask-denied" 'error result)
        ;; Cross-VM visibility through the section 91 path.
        (egr--check "vmflow-main-reads-root" text1
                    (buffer-snapshot-text (buffer-snapshot buf)))
        (egr--check "vmflow-owner" 'main (buffer-owner-vm buf))
        (egr--check "vmflow-main-caps-intact" '((deliver . t))
                    crdt-vm-capabilities)
        (egr--check "vmflow-main-still-denied" 'error
                    (vmf--try (lambda ()
                                (buffer-publish-edits
                                 buf (vmf--rename-hunks text3
                                                        "done_func_name"
                                                        "last_func_name")
                                 'main
                                 (buffer-published-snapshot buf)))))))
    (setq crdt-vm-capabilities nil)
    (princ (format "CRDT|vmflow|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
