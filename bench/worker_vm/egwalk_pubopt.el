;;; egwalk_pubopt.el --- optimistic publish (expected-root check)  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 93.  `buffer-publish-edits' with an
;; expected root: a publish based on a stale root is
;; rejected before anything changes (root and owner both
;; intact); publishing against the current root succeeds
;; and chains; omitting EXPECTED keeps section 92 behavior.
;; Two simulated workers race on one buffer; the loser
;; retries against the winner's root.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pub3--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun pub3--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "pubopt-main"))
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
                 "mid_func_name" "final_func_name" text1)))
    ;; W1 publishes first (no expected arg: section 92 path).
    (buffer-publish-edits buf (pub3--rename-hunks live-text
                                                  "old_func_name"
                                                  "mid_func_name")
                          'worker-1)
    (let ((r1 (buffer-published-snapshot buf)))
      (egr--check "opt-publish1" text1 (buffer-snapshot-text r1))
      ;; W2 publishes against the root it read (r1): OK.
      (buffer-publish-edits buf (pub3--rename-hunks text1
                                                    "mid_func_name"
                                                    "final_func_name")
                            'worker-2 r1)
      (let ((r2 (buffer-published-snapshot buf)))
        (egr--check "opt-publish2" text2 (buffer-snapshot-text r2))
        (egr--check "opt-owner2" 'worker-2 (buffer-owner-vm buf))
        ;; Stale writer still holding r1: rejected, nothing moves.
        (egr--check "opt-stale-rejected" 'error
                    (pub3--try
                     (lambda ()
                       (buffer-publish-edits
                        buf (pub3--rename-hunks text1 "mid_func_name"
                                                "stale_func_name")
                        'worker-3 r1))))
        (egr--check "opt-stale-root-intact" text2
                    (buffer-snapshot-text
                     (buffer-published-snapshot buf)))
        (egr--check "opt-stale-owner-intact" 'worker-2
                    (buffer-owner-vm buf))
        ;; Retry against the current root: succeeds, chains.
        (buffer-publish-edits buf (pub3--rename-hunks text2
                                                      "final_func_name"
                                                      "done_func_name")
                              'worker-3 r2)
        (egr--check "opt-retry-text"
                    (replace-regexp-in-string
                     "final_func_name" "done_func_name" text2)
                    (buffer-snapshot-text
                     (buffer-published-snapshot buf)))
        (egr--check "opt-retry-owner" 'worker-3 (buffer-owner-vm buf))))
    (princ (format "CRDT|pubopt|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
