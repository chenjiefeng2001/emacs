;;; egwalk_pubroot.el --- published root in the snapshot path  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 91.  `buffer-snapshot' returns a
;; fork of the recorded published root when one is set
;; (section 89 field), and the live-text snapshot otherwise
;; (unchanged default behavior).  Checks: published text
;; wins over divergent live text; returned object is a
;; distinct fork; clearing the root restores live behavior;
;; an indirect buffer (own nil field) falls back to live.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pub--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun pub--apply-hunks (snap hunks)
  (let ((s snap) (delta 0))
    (dolist (h hunks s)
      (setq s (buffer-snapshot-replace s (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
      (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))))

(let* ((buf (get-buffer-create "pubroot-main"))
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
         (base-snap (buffer-snapshot buf))
         (edited-text (replace-regexp-in-string
                       "old_func_name" "new_func_name" live-text))
         (branch (pub--apply-hunks
                  (buffer-snapshot-fork base-snap)
                  (pub--rename-hunks live-text "old_func_name"
                                     "new_func_name"))))
    ;; No root recorded: live behavior (snapshot of live text).
    (egr--check "pubroot-default-live" live-text
                (buffer-snapshot-text (buffer-snapshot buf)))
    ;; Record published root (worker branch): snapshot now
    ;; returns the branch text, as a distinct fork object.
    (set-buffer-owner-vm buf 'worker-2)
    (set-buffer-published-snapshot buf branch)
    (let ((got (buffer-snapshot buf)))
      (egr--check "pubroot-wins-over-live" edited-text
                  (buffer-snapshot-text got))
      (egr--check "pubroot-is-fork" nil
                  (eq got (buffer-published-snapshot buf)))
      (egr--check "pubroot-valid-p" t (buffer-snapshot-valid-p got)))
    ;; Indirect buffer: own field is nil -> live fallback even
    ;; though the base buffer has a published root.
    (let ((ind (make-indirect-buffer buf "pubroot-indirect" t)))
      (egr--check "pubroot-indirect-fallback" live-text
                  (buffer-snapshot-text (buffer-snapshot ind)))
      (kill-buffer ind))
    ;; Clear the root: live behavior restored.
    (set-buffer-published-snapshot buf nil)
    (egr--check "pubroot-cleared-live" live-text
                (buffer-snapshot-text (buffer-snapshot buf)))
    (princ (format "CRDT|pubroot|lines=%d|bad=%d\n" egr--lines egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
