;;; egwalk_owner.el --- C-level owner/published-root fields  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 89.  Exercises the struct buffer
;; owner_vm_/published_snap_ fields (buffer.h, marked in
;; mark_buffer like syntax_props_): defaults are nil,
;; set/get round-trip, a published branch root survives
;; GC (the field is traced), reclaim restores the base
;; root, and invalid published values are rejected.
;; Fields only -- no scheduling enforcement; writers are
;; still serialized by the global lock.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun own--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun own--apply-hunks (snap hunks)
  (let ((s snap) (delta 0))
    (dolist (h hunks s)
      (setq s (buffer-snapshot-replace s (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
      (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))))

(let* ((buf (get-buffer-create "owner-main"))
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
  (let* ((base-text (apply #'concat texts))
         (base-snap (buffer-snapshot buf)))
    (egr--check "owner-default-nil" nil (buffer-owner-vm buf))
    (egr--check "published-default-nil" nil (buffer-published-snapshot buf))
    (egr--check "set-owner-main" 'main (set-buffer-owner-vm buf 'main))
    (egr--check "get-owner-main" 'main (buffer-owner-vm buf))
    ;; Worker acquires: record owner, fork branch, edit, publish.
    (set-buffer-owner-vm buf 'worker-2)
    (let* ((branch (buffer-snapshot-fork base-snap))
           (edited (own--apply-hunks
                    branch (own--rename-hunks base-text "old_func_name"
                                              "new_func_name")))
           (expected (replace-regexp-in-string
                      "old_func_name" "new_func_name" base-text)))
      (set-buffer-published-snapshot buf edited)
      (garbage-collect)
      (garbage-collect)
      (egr--check "owner-after-gc" 'worker-2 (buffer-owner-vm buf))
      (egr--check "published-survives-gc" expected
                  (buffer-snapshot-text (buffer-published-snapshot buf)))
      ;; Invalid published value rejected, root unchanged.
      (egr--check "published-invalid" 'error
                  (condition-case nil
                      (progn (set-buffer-published-snapshot buf "nope")
                             'no-error)
                    (error 'error)))
      (egr--check "published-unchanged-after-invalid" expected
                  (buffer-snapshot-text (buffer-published-snapshot buf)))
      ;; Reclaim: main owner again, base root restored.
      (set-buffer-owner-vm buf 'main)
      (set-buffer-published-snapshot buf base-snap
                                     (buffer-published-snapshot buf))
      (egr--check "reclaim-owner" 'main (buffer-owner-vm buf))
      (egr--check "reclaim-root" base-text
                  (buffer-snapshot-text (buffer-published-snapshot buf)))
      ;; Kill a buffer holding a published root; GC must not choke.
      (let ((tmp (get-buffer-create "owner-ephemeral")))
        (with-current-buffer tmp
          (erase-buffer) (insert "ephemeral\n"))
        (set-buffer-owner-vm tmp 'worker-9)
        (set-buffer-published-snapshot tmp (buffer-snapshot tmp))
        (kill-buffer tmp)
        (garbage-collect)
        (egr--check "after-kill-gc-root" base-text
                    (buffer-snapshot-text (buffer-published-snapshot buf))))))
  ;; Section 129: owner setter is publish-gated.
  (setq crdt-vm-capabilities '((deliver . t)))
  (egr--check "owner-setter-denied" 'error
              (condition-case nil
                  (progn (set-buffer-owner-vm buf 'thief) 'no-error)
                (error 'error)))
  (egr--check "owner-setter-denied-intact" 'main (buffer-owner-vm buf))
  (setq crdt-vm-capabilities '((publish . t)))
  (egr--check "owner-setter-allowed" 'main
              (set-buffer-owner-vm buf 'main))
  (setq crdt-vm-capabilities nil)
  (princ (format "CRDT|owner|lines=%d|bad=%d\n" egr--lines egr--bad))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
