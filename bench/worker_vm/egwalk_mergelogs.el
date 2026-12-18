;;; egwalk_mergelogs.el --- offline merge of VM logs -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 426 (Wave 4.1, per-VM rings).
;; Note on "per-VM": in this build `crdt-replay-log' and
;; `crdt-event-log' are DEFVAR_LISP globals, which the
;; VM-globals mechanism already stores per emacs_vm_ctx,
;; so each VM has its own ring today (with the main VM's
;; being the shared archive seen from Lisp).  What was
;; missing is the offline merger the plan calls for, so
;; this section prototypes it:
;;
;;   merge-vm-replay-logs LOGS...
;;     concatenates any number of rings/event logs and
;;     returns one list in ascending causal order
;;     (sequence numbers are globally unique, sections
;;     410/420), deduplicated by sequence number so a
;;     log passed twice (e.g. a worker ring archived into
;;     the main one) does not duplicate records.
;;
;; Bench: two buffers edited from two worker threads plus
;; channel traffic, then the replay ring and event log are
;; merged: every record present exactly once, strictly
;; increasing sequence, and the merged splice subset
;; replays each buffer's final text exactly.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun merge-vm-replay-logs (&rest logs)
  "Merge LOGS into one ascending causal order, deduplicated by sequence."
  (let ((all nil))
    (dolist (log logs)
      (dolist (rec log)
        (push rec all)))
    (let ((sorted (sort all (lambda (a b) (< (car a) (car b)))))
          (res nil)
          (last nil))
      (dolist (rec sorted)
        (unless (equal (car rec) last)
          (push rec res)
          (setq last (car rec))))
      (nreverse res))))

(defun egr--materialize (recs initial)
  (with-temp-buffer
    (insert initial)
    (dolist (rec recs)
      (let* ((pos (crdt--replay-pos rec))
             (del (crdt--replay-deleted-text rec))
             (ins (crdt--replay-inserted-text rec)))
        (unless (equal (buffer-substring-no-properties
                        pos (+ pos (length del)))
                       del)
          (error "replay mismatch at %d" pos))
        (goto-char pos)
        (delete-region pos (+ pos (length del)))
        (insert ins)))
    (buffer-substring-no-properties (point-min) (point-max))))

(setq crdt-replay-limit 256
      crdt-event-limit 256)
(crdt--replay-clear)
(crdt--event-clear)

(let* ((a (get-buffer-create " mrg-a"))
       (b (get-buffer-create " mrg-b"))
       (initial-a "base A\n")
       (initial-b "base B\n"))
  (dolist (pair (list (cons a initial-a) (cons b initial-b)))
    (with-current-buffer (car pair)
      (erase-buffer)
      (insert (cdr pair))
      (buffer-snapshot)))

  (let* ((ta (make-thread
              (lambda ()
                (with-current-buffer a
                  (dotimes (i 5)
                    (goto-char (point-max))
                    (insert (format "a%d " i)))))))
         (tb (make-thread
              (lambda ()
                (with-current-buffer b
                  (dotimes (i 5)
                    (goto-char (point-max))
                    (insert (format "b%d " i)))))))
         (ch (make-channel)))
    (thread-join ta)
    (thread-join tb)
    (channel-send ch 'ping)
    (egr--check "mergelogs-chan" 'ping (channel-receive ch)))

  (let* ((final-a (with-current-buffer a
                    (buffer-substring-no-properties (point-min) (point-max))))
         (final-b (with-current-buffer b
                    (buffer-substring-no-properties (point-min) (point-max))))
         (merged (merge-vm-replay-logs crdt-replay-log crdt-event-log))
         (seqs (mapcar #'car merged))
         (splices (cl-remove-if-not
                   (lambda (r) (integerp (nth 2 r)))
                   merged)))

    (egr--check "mergelogs-count" (+ (length crdt-replay-log)
                                     (length crdt-event-log))
                (length merged))
    (egr--check "mergelogs-increasing" t (cl-every #'< seqs (cdr seqs)))

    ;; Merging the same logs twice is deduplicated.
    (egr--check "mergelogs-dedupe" (length merged)
                (length (merge-vm-replay-logs crdt-replay-log
                                              crdt-event-log
                                              crdt-replay-log)))

    ;; Group splices by buffer and replay each.
    (dolist (case (list (list a initial-a final-a)
                        (list b initial-b final-b)))
      (let ((recs (cl-remove-if-not
                   (lambda (r) (eq (crdt--replay-buffer r) (nth 0 case)))
                   splices)))
        (egr--check (format "mergelogs-replay-%s" (buffer-name (nth 0 case)))
                    (nth 2 case)
                    (egr--materialize recs (nth 1 case))))))

  (kill-buffer a)
  (kill-buffer b))

(crdt--replay-clear)
(crdt--event-clear)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
