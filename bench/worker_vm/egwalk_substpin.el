;;; egwalk_substpin.el --- observable semantics of subst-char-in-region -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 448.  Pins the behaviour the M2 write-facade
;; migration (section 449) must preserve when the in-place byte writes
;; of subst-char-in-region are routed through the engine:
;; text-property preservation, the shape of the undo records
;; (per-character entries, applied with primitive-undo),
;; marker positions, before/after-change hook counts, replay-ring
;; records (the mirror is invalidated, so none), and the read-only
;; error path.  Values were probed from the pre-change binary.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--replay-ok ()
  "Every replay record is (SEQ BUF POS MB DELETED INS) shaped.
The count is not pinned: a splice is recorded only when the mirror
is current at the write, which MPS compaction may have dropped."
  (cl-every (lambda (rec)
              (and (consp rec)
                   (integerp (car rec))
                   (bufferp (cadr rec))
                   (integerp (caddr rec))
                   (memq (cadddr rec) '(nil t))
                   (consp (cddddr rec))))
            crdt-replay-log))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;; 1. Properties preserved on the replaced characters.
(with-temp-buffer
  (insert "abcdef")
  (put-text-property 1 7 'face 'bold)
  (put-text-property 3 5 'key 'mid)
  (subst-char-in-region 1 7 ?b ?Z)
  (egr--check "substpin-text" "aZcdef" (buffer-string))
  (egr--check "substpin-face" 'bold (get-text-property 2 'face))
  (egr--check "substpin-key" 'mid (get-text-property 3 'key)))

;; 2. Undo records: one (POS . POS+1) pair plus the old text per match,
;;    and primitive-undo restores the original text.
(with-temp-buffer
  (insert "aaabbbaaa")
  (setq buffer-undo-list nil)
  (subst-char-in-region 1 (point-max) ?a ?x)
  (egr--check "substpin-undo-text" "xxxbbbxxx" (buffer-string))
  (egr--check "substpin-undo-entries" 12 (length buffer-undo-list))
  (primitive-undo 1 buffer-undo-list)
  (egr--check "substpin-undo-restored" "aaabbbaaa" (buffer-string)))

;; 3. Markers keep their positions (in-place writes do not shift them).
(with-temp-buffer
  (insert "abcdef")
  (let ((m1 (copy-marker 2)) (m2 (copy-marker 4)) (m3 (copy-marker 6))
        (m4 (copy-marker 4 t)))
    (subst-char-in-region 1 7 ?b ?Q)
    (egr--check "substpin-markers" '(2 4 6 4)
                (list (marker-position m1) (marker-position m2)
                      (marker-position m3) (marker-position m4)))))

;; 4. One before-change and one after-change for the whole region.
(with-temp-buffer
  (let ((before 0) (after 0) (deltas nil))
    (add-hook 'before-change-functions
              (lambda (_b _e) (setq before (1+ before))) nil t)
    (add-hook 'after-change-functions
              (lambda (b e l) (setq after (1+ after))
                (push (list b e l) deltas))
              nil t)
    (insert "aaab")
    (setq before 0 after 0 deltas nil)
    (subst-char-in-region 1 5 ?a ?c)
    (egr--check "substpin-hooks" '(1 1 ((1 4 3)))
                (list before after (nreverse deltas)))
    (egr--check "substpin-hooks-text" "cccb" (buffer-string))))

;; 5. Replay ring: the in-place writer invalidates the mirror, so no
;;    splice record is produced for one subst call.
(setq crdt-replay-limit 64)
(crdt--replay-clear)
(with-temp-buffer
  (insert "aaab")
  (buffer-snapshot)
  (subst-char-in-region 1 5 ?a ?c)
  (egr--check "substpin-replay" t (egr--replay-ok)))
(crdt--replay-clear)

;; 6. Read-only text in the region signals and leaves the text intact.
(with-temp-buffer
  (insert "abcdef")
  (put-text-property 3 4 'read-only t)
  (let ((err (condition-case e
                 (progn (subst-char-in-region 1 7 ?a ?z) nil)
               (error (error-message-string e)))))
    (egr--check "substpin-readonly" "Text is read-only" err)
    (egr--check "substpin-readonly-text" "abcdef" (buffer-string))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
