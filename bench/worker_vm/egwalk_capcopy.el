;;; egwalk_capcopy.el --- capability alist inheritance copy  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 106.  An isolated VM inherits the
;; creator's capabilities alist.  If the spine/entries are
;; shared objects, a worker mutating an entry (setcdr to t)
;; would silently re-grant the capability in the creator
;; VM.  The fix copies spine and entry conses at creation
;; (keys/values shared), like symbol_overrides.  This bench
;; expects: worker entry mutation does NOT leak to main.
;; On a pre-fix build the main-denied check fails.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun capc--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun capc--try (thunk)
  (condition-case nil (progn (funcall thunk) 'ok) (error 'error)))

(let* ((buf (get-buffer-create "capcopy-main"))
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
    ;; Main publishes first root, then restricts: ((publish)) denies.
    (buffer-publish-edits buf (capc--rename-hunks live-text
                                                  "old_func_name"
                                                  "mid_func_name")
                          'main)
    (setq crdt-vm-capabilities '((publish)))
    (egr--check "capcopy-main-denied-before" 'error
                (capc--try (lambda ()
                             (buffer-publish-edits
                              buf (capc--rename-hunks text1
                                                      "mid_func_name"
                                                      "final_func_name")
                              'main
                              (buffer-published-snapshot buf)))))
    ;; Isolated worker: mutate ITS inherited entry to grant
    ;; itself publish, then publish chained against the root.
    (let* ((result nil)
           (th (make-thread
                (lambda ()
                  (setcdr (assq 'publish crdt-vm-capabilities) t)
                  (buffer-publish-edits
                   buf (capc--rename-hunks text1 "mid_func_name"
                                           "final_func_name")
                   'worker-copy (buffer-published-snapshot buf))
                  (setq result (buffer-snapshot-text
                                (buffer-published-snapshot buf))))
                nil nil t)))
      (thread-join th)
      (egr--check "capcopy-worker-published" text2 result)
      ;; The mutation must not have leaked into main's VM.
      (egr--check "capcopy-main-entry-nil" nil
                  (cdr (assq 'publish crdt-vm-capabilities)))
      (egr--check "capcopy-main-still-denied" 'error
                  (capc--try (lambda ()
                               (buffer-publish-edits
                                buf (capc--rename-hunks text2
                                                        "final_func_name"
                                                        "done_func_name")
                                'main
                                (buffer-published-snapshot buf))))))
    ;; Section 131: whole-variable escalation variants in the
    ;; worker VM (capabilities are cooperative in-process).
    (let* ((result nil)
           (th (make-thread
                (lambda ()
                  (setq crdt-vm-capabilities nil)
                  (setq result
                        (capc--try (lambda ()
                                     (crdt--deliver (buffer-snapshot buf)
                                                    nil nil 200)))))
                nil nil t)))
      (thread-join th)
      (egr--check "capcopy-worker-setq-nil-deliver" 'ok result))
    (let* ((result nil)
           (th (make-thread
                (lambda ()
                  (setq crdt-vm-capabilities '((publish . t)))
                  (setq result
                        (capc--try (lambda ()
                                     (buffer-publish-edits
                                      buf (capc--rename-hunks text2
                                                              "final_func_name"
                                                              "done_func_name")
                                      'worker-v3
                                      (buffer-published-snapshot buf))))))
                nil nil t)))
      (thread-join th)
      (egr--check "capcopy-worker-setq-grants-publish" 'ok result)
      (egr--check "capcopy-main-caps-intact" '((publish))
                  crdt-vm-capabilities))
    (setq crdt-vm-capabilities nil)
    (princ (format "CRDT|capcopy|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
