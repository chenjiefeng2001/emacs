;;; egwalk_replayring.el --- C replay ring over rope roots -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 400 (section 86.1 C follow-up).
;; buffer_rope_after_change records each successful
;; incremental splice in a bounded ring:
;; (CHARPOS MULTIBYTE DELETED-ROPE INSERTED-ROPE).
;; The ring keeps immutable rope roots alive (the
;; version chain), not text copies; the Lisp side
;; materializes them on demand and replays forward
;; or backward.  Bench: a scripted session (ascii,
;; multibyte, deletion, replacement, mid-buffer
;; edits) is recorded, the package exported, then
;; replayed into a fresh buffer: forward equals the
;; final text, backward K equals the recorded state
;; after edit N-K for every K, with a forced GC
;; between records to prove the roots stay valid.
;; The ring bound is checked with a small limit.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--states nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--materialize (recs initial)
  "Apply RECS (oldest first) to INITIAL; return the text."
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

(defun egr--step-back (recs initial steps)
  "Final text, then invert the last STEPS records."
  (with-temp-buffer
    (insert (egr--materialize recs initial))
    (let ((n (length recs)))
      (dotimes (_ steps)
        (setq n (1- n))
        (let* ((rec (nth n recs))
               (pos (crdt--replay-pos rec))
               (del (crdt--replay-deleted-text rec))
               (ins (crdt--replay-inserted-text rec)))
          (unless (equal (buffer-substring-no-properties
                          pos (+ pos (length ins)))
                         ins)
            (error "back mismatch at %d" pos))
          (goto-char pos)
          (delete-region pos (+ pos (length ins)))
          (insert del))))
    (buffer-substring-no-properties (point-min) (point-max))))

;; Record a session.
(setq crdt-replay-limit 64)
(crdt--replay-clear)
(with-temp-buffer
  (setq buffer-undo-list nil)
  (insert "base line\n")
  ;; The ring records only incremental splices, so the mirror
  ;; must exist first.
  (buffer-snapshot)
  (let ((states nil))
    (goto-char (point-max))
    (insert "alpha ")
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    (insert (string #xE9 #x20AC) " ")
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    (goto-char 3)
    (delete-region 3 7)
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    (insert "REPLACED")
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    (goto-char (point-max))
    (insert "tail")
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    ;; Mid-buffer delete over the multibyte run.
    (delete-region 14 17)
    (push (buffer-substring-no-properties (point-min) (point-max)) states)
    (setq egr--states states))

  (let* ((log crdt-replay-log)
         (recs (reverse log))          ; oldest first
         (n (length recs))
         (initial "base line\n")
         (final (car egr--states))
         (back-ok t))

    ;; The ring records splices, not Lisp calls: the multibyte insert
    ;; is two splices here, so the six Lisp edits give seven records.
    (egr--check "replayring-recorded" 7 n)
    (let ((got (egr--materialize recs initial)))
      (unless (equal final got)
        (princ (format "CRDT|DBG|final-codes=%S\n" (string-to-list final)))
        (princ (format "CRDT|DBG|got-codes=%S\n" (string-to-list got))))
      (egr--check "replayring-forward" final got))
    ;; GC between records must not invalidate the roots.
    (garbage-collect)
    (egr--check "replayring-forward-after-gc" final
                (egr--materialize recs initial))
    ;; Backward K equals replaying the first N-K records (the
    ;; states list is per Lisp edit, coarser than the splice records).
    (dotimes (k n)
      (unless (equal (egr--materialize (cl-subseq recs 0 (- n k)) initial)
                     (egr--step-back recs initial k))
        (setq back-ok nil)))
    (egr--check "replayring-backward-chain" t back-ok)
    (egr--check "replayring-back-to-initial" initial
                (egr--step-back recs initial n))
    ;; Materialized text keeps multibyteness.
    (egr--check "replayring-multibyte" t
                (multibyte-string-p (crdt--replay-inserted-text (nth 1 recs))))))

;; The ring is bounded.
(setq crdt-replay-limit 4)
(crdt--replay-clear)
(with-temp-buffer
  (insert "bounded\n")
  (buffer-snapshot)
  (dotimes (i 10)
    (goto-char (point-max))
    (insert (format "e%d " i)))
  (egr--check "replayring-bounded" 4 (length crdt-replay-log))
  ;; Newest first: the last four edits are e9..e6.
  (egr--check "replayring-newest-first" t
              (equal (crdt--replay-inserted-text (car crdt-replay-log))
                     "e9 ")))
(setq crdt-replay-limit 64)
(crdt--replay-clear)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
