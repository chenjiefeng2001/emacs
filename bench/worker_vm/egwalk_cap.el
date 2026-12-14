;;; egwalk_cap.el --- per-VM capability masks in C  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 94.  `crdt-vm-capabilities' is a
;; per-VM global (DEFVAR_LISP): nil = unrestricted; a
;; non-nil alist whitelists capabilities with non-nil
;; values.  Gates: `buffer-publish-edits' needs `publish',
;; `crdt--pdeliver' needs `deliver'.  Checks: default
;; unrestricted; whitelist subsets deny the other gate
;; with the published root intact; an isolated thread VM
;; inherits the alist at creation but owns its slot
;; thereafter (its nil reset does not leak to main).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cap--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun cap--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "cap-main"))
       (texts nil) (pairs nil) (ops nil))
  (dotimes (i egr--lines)
    (let ((tx (if (zerop (mod i 10))
                  (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
                (format "/* filler line %d */\n" i))))
      (push tx texts)
      (push (vector (cons "base" i) tx) pairs)))
  (setq texts (nreverse texts) pairs (nreverse pairs))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx texts) (insert tx))
    (setq buffer-undo-list nil))
  (let* ((live-text (apply #'concat texts))
         (snap (buffer-snapshot buf))
         (hunks1 (cap--rename-hunks live-text "old_func_name"
                                    "mid_func_name"))
         (text1 (replace-regexp-in-string
                 "old_func_name" "mid_func_name" live-text))
         (op1 (vector "A" 0 (list (cons "A" 0)) 'ins 0 "x\n")))
    (egr--check "cap-default-nil" nil crdt-vm-capabilities)
    ;; Unrestricted: publish works (section 92 behavior).
    (buffer-publish-edits buf hunks1 'main)
    (egr--check "cap-default-publish" text1
                (buffer-snapshot-text (buffer-published-snapshot buf)))
    ;; Whitelist publish only: pdeliver denied.
    (setq crdt-vm-capabilities '((publish . t)))
    (egr--check "cap-deliver-denied" 'error
                (cap--try (lambda () (crdt--pdeliver snap pairs
                                                     (list op1) (list op1)
                                                     200))))
    ;; Whitelist without publish: publish denied, root intact.
    (setq crdt-vm-capabilities '((deliver . t)))
    (egr--check "cap-publish-denied" 'error
                (cap--try (lambda ()
                            (buffer-publish-edits buf hunks1 'main))))
    (egr--check "cap-denied-root-intact" text1
                (buffer-snapshot-text (buffer-published-snapshot buf)))
    ;; Entry present but nil value also denies.
    (setq crdt-vm-capabilities '((publish)))
    (egr--check "cap-nil-entry-denied" 'error
                (cap--try (lambda ()
                            (buffer-publish-edits buf hunks1 'main))))
    ;; Isolated thread VM: inherits the restricted alist at
    ;; creation (now also frozen as the section 132 mask), resets
    ;; its own slot to nil, but the mask still denies publish;
    ;; main VM stays restricted afterwards.
    (setq crdt-vm-capabilities '((other . t)))
    (let* ((hunks2 (cap--rename-hunks text1 "mid_func_name"
                                      "final_func_name"))
           (text2 (replace-regexp-in-string
                   "mid_func_name" "final_func_name" text1))
           (result nil)
           (th (make-thread
                (lambda ()
                  (setq crdt-vm-capabilities nil)
                  (setq result
                        (cap--try (lambda ()
                                    (buffer-publish-edits
                                     buf hunks2 'worker-iso
                                     (buffer-published-snapshot buf))))))
                nil nil t))
           (ret (thread-join th)))
      (ignore ret)
      (egr--check "cap-thread-mask-denied" 'error result)
      (egr--check "cap-root-intact-after-mask" text1
                  (buffer-snapshot-text (buffer-published-snapshot buf)))
      (egr--check "cap-main-still-restricted" '((other . t))
                  crdt-vm-capabilities)
      (egr--check "cap-main-still-denied" 'error
                  (cap--try (lambda ()
                              (buffer-publish-edits buf hunks1 'main)))))
    (setq crdt-vm-capabilities nil)
    (princ (format "CRDT|cap|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
