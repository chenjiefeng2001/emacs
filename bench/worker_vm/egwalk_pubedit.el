;;; egwalk_pubedit.el --- validated publish helper (C)  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 92.  `buffer-publish-edits' applies a
;; validated ascending hunk list to the buffer's published
;; root (or live snapshot) and swaps the root in one call.
;; Checks: first publish from live base, chained publish
;; from the recorded root, live buffer text untouched
;; throughout, bad hunks (bounds/order/shape) rejected with
;; the root unchanged, owner recorded, GC survival.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pub2--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun pub2--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "publish-main"))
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
                 "old_func_name" "new_func_name" live-text))
         (text2 (replace-regexp-in-string
                 "new_func_name" "final_func_name" text1))
         (len1 (length text1)))
    ;; First publish: base is the live snapshot (no root yet).
    (buffer-publish-edits buf (pub2--rename-hunks live-text
                                                  "old_func_name"
                                                  "new_func_name")
                          'worker-2)
    (egr--check "publish1-snapshot" text1
                (buffer-snapshot-text (buffer-snapshot buf)))
    (egr--check "publish1-owner" 'worker-2 (buffer-owner-vm buf))
    (egr--check "publish1-live-untouched" live-text
                (with-current-buffer buf (buffer-string)))
    ;; Chained publish: base is the recorded root (section 97:
    ;; expected argument now required once a root exists).
    (buffer-publish-edits buf (pub2--rename-hunks text1
                                                  "new_func_name"
                                                  "final_func_name")
                          'worker-3 (buffer-published-snapshot buf))
    (egr--check "publish2-snapshot" text2
                (buffer-snapshot-text (buffer-snapshot buf)))
    (egr--check "publish2-owner" 'worker-3 (buffer-owner-vm buf))
    ;; Omitting expected with a recorded root: rejected, intact.
    (egr--check "publish-expected-required" 'error
                (pub2--try
                 (lambda ()
                   (buffer-publish-edits
                    buf (pub2--rename-hunks text2 "final_func_name"
                                            "x_func_name")
                    'worker-9))))
    (egr--check "publish-required-intact" text2
                (buffer-snapshot-text (buffer-published-snapshot buf)))
    ;; Expected non-nil with no root recorded: rejected as stale.
    (let ((buf2 (get-buffer-create "publish-fresh")))
      (with-current-buffer buf2 (erase-buffer) (insert "x\n"))
      (egr--check "publish-expected-needs-root" 'error
                  (pub2--try
                   (lambda ()
                     (buffer-publish-edits
                      buf2 nil 'main (buffer-published-snapshot buf)))))
      (kill-buffer buf2))
    ;; Bad hunks: rejected, root unchanged.
    (dolist (bad (list (list (vector 0 (1+ (length text2)) "x"))
                       (list (vector 5 3 "x"))
                       (list (vector 0 5 "a") (vector 3 9 "b"))
                       (list (vector 0 5 42))
                       '(not-a-vector)))
      (egr--check "publish-bad-rejected" 'error
                  (pub2--try (lambda ()
                               (buffer-publish-edits
                                buf bad nil
                                (buffer-published-snapshot buf)))))
      (egr--check "publish-bad-unchanged" text2
                  (buffer-snapshot-text (buffer-published-snapshot buf))))
    (garbage-collect)
    (egr--check "publish-survives-gc" text2
                (buffer-snapshot-text (buffer-snapshot buf)))
    (princ (format "CRDT|publish|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
